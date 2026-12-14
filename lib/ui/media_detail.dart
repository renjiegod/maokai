import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../metadata/ratings.dart';
import '../network/global_proxy.dart';
import '../playback/direct_media.dart';
import '../playback/external_player.dart';
import '../playback/playback_plan.dart';
import '../playback/player_page.dart';
import 'app_controller.dart';
import 'cloud_view.dart';
import 'detail_widgets.dart';
import 'downloads_view.dart';
import 'episode_pages.dart';
import 'external_ratings_view.dart';
import 'library_admin.dart';
import 'media_info.dart';
import 'media_widgets.dart';
import 'navigation.dart';
import 'playlists_view.dart';
import 'stills_view.dart';
import 'theme.dart';
import 'widgets.dart';

Future<void> openPlayer(
  BuildContext context, {
  required AppController controller,
  required EmbyAccount account,
  required EmbyItem item,
  List<EmbyItem> queue = const [],
  bool resume = true,
  String? mediaSourceId,
  Duration? startPosition,
  DirectPlayback? direct,
}) async {
  final settings = controller.playback;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => PlayerPage(
        controller: controller,
        account: account,
        item: item,
        queue: queue,
        autoplay: settings.autoplay,
        originalOnly: settings.originalOnly,
        bitrate: settings.bitrate,
        resume: resume,
        mediaSourceId: mediaSourceId,
        startPosition: startPosition,
        direct: direct,
      ),
    ),
  );
}

typedef _SeriesData = ({List<EmbyItem> seasons, List<EmbyItem> episodes});

/// The episode a series page offers to play and how to describe it.
typedef SeriesTarget = ({EmbyItem episode, bool resume, String label});

/// Movie, episode, series, season and collection details.
class MediaDetailPage extends StatefulWidget {
  const MediaDetailPage({
    super.key,
    required this.controller,
    required this.account,
    required this.item,
    required this.television,
    required this.onChanged,
  });

  final AppController controller;
  final EmbyAccount account;

  /// A season opens as its series with that season selected.
  final EmbyItem item;
  final bool television;
  final VoidCallback onChanged;

  @override
  State<MediaDetailPage> createState() => _MediaDetailPageState();
}

class _MediaDetailPageState extends State<MediaDetailPage> {
  late Future<EmbyItem> _details;
  Future<_SeriesData>? _series;
  Future<({EmbyItem? episode})>? _nextUp;
  Future<List<EmbyItem>>? _similar;
  Future<List<EmbyItem>>? _children;
  bool? _favorite;
  bool? _played;
  bool _updating = false;
  bool _launching = false;
  final _external = ExternalPlayer();
  String? _version;
  String? _seasonId;
  int _localResumeTicks = 0;
  CancelToken? _request;
  CancelToken? _extras;
  final _doubanLookups = <String, Future<DoubanSubject?>>{};
  final _imdbLookups = <String, Future<ImdbRating?>>{};

  /// What finished lookups gave. A section rebuilt after scrolling back
  /// shows it from its first frame: growing a frame later would shift the
  /// list's estimate of where the header is.
  final _settled = <Future<Object?>, Object?>{};

  EmbyApi get _api => widget.controller.api;
  EmbyAccount get _account {
    final active = widget.controller.account;
    return active != null && active.key == widget.account.key
        ? active
        : widget.account;
  }

  BrowseScope get _scope => BrowseScope(
    controller: widget.controller,
    account: _account,
    television: widget.television,
    onChanged: widget.onChanged,
  );

  /// The series this page shows: the item itself, or a season's series.
  String? get _seriesId => switch (widget.item.type) {
    'Series' => widget.item.id,
    'Season' => widget.item.seriesId ?? widget.item.parentId,
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    _scope.activity.favoritesChanged.addListener(_refreshFavorite);
    if (widget.item.type == 'Season') _seasonId = widget.item.id;
    _load();
    _loadExtras();
  }

  /// Loads what playback or marking can change: the item, its episodes and
  /// the next episode to watch.
  void _load() {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    final seriesId = _seriesId;
    _details = _loadDetails(seriesId ?? widget.item.id, request);
    if (seriesId != null) {
      _series = _loadSeries(seriesId, request)..ignore();
      _nextUp = _loadNextUp(seriesId, request);
    }
  }

  /// Loads the shelves that do not change while the page is open.
  void _loadExtras() {
    _extras?.cancel();
    final request = CancelToken();
    _extras = request;
    final item = widget.item;
    final similarId = switch (item.type) {
      'Movie' || 'Series' || 'Video' || 'BoxSet' => item.id,
      'Season' => _seriesId,
      _ => null,
    };
    if (similarId != null) {
      _similar = _api
          .similar(_account, similarId, cancelToken: request)
          .catchError((Object _) => const <EmbyItem>[]);
    }
    if (item.type == 'BoxSet') {
      _children =
          _api
              .browse(
                _account,
                EmbyQuery(
                  parentId: item.id,
                  includeTypes: const [],
                  recursive: false,
                  sortBy: const ['ProductionYear', 'PremiereDate', 'SortName'],
                ),
                limit: 200,
                cancelToken: request,
              )
              .then((page) => page.items)
            ..ignore();
    }
  }

  void _refreshFavorite() {
    setState(() {
      _favorite = null;
      _load();
    });
  }

  @override
  void dispose() {
    _scope.activity.favoritesChanged.removeListener(_refreshFavorite);
    _request?.cancel();
    _extras?.cancel();
    unawaited(_external.close());
    super.dispose();
  }

  Future<EmbyItem> _loadDetails(String id, CancelToken request) async {
    final item = await _api.detail(_account, id, cancelToken: request);
    try {
      final position = item.isPlayable && !item.userData.played
          ? await widget.controller.store.resumePoint(_account, id)
          : null;
      if (!request.isCancelled) _localResumeTicks = position ?? 0;
    } catch (error, stack) {
      throw recordFailure(error, stack, operation: '读取续播进度');
    }
    return item;
  }

  Future<_SeriesData> _loadSeries(String seriesId, CancelToken request) async {
    final rows = await Future.wait([
      _api.seasons(_account, seriesId, cancelToken: request),
      _api.episodes(_account, seriesId, cancelToken: request),
    ]);
    return (
      seasons: rows[0].where((season) => !season.isVirtual).toList(),
      episodes: rows[1].where((episode) => !episode.isVirtual).toList(),
    );
  }

  Future<({EmbyItem? episode})> _loadNextUp(
    String seriesId,
    CancelToken request,
  ) async {
    try {
      final items = await _api.nextUp(
        _account,
        seriesId: seriesId,
        limit: 1,
        cancelToken: request,
      );
      return (episode: items.firstOrNull);
    } catch (_) {
      // The first unwatched episode stands in for the next one.
      return (episode: null);
    }
  }

  /// IMDb's rating of the film, series or episode on the page.
  Future<ImdbRating?>? _imdbFor(EmbyItem item) {
    final id = item.providerIds['imdb'];
    if (!widget.controller.externalRatings || id == null) return null;
    return _imdbLookups[id] ??= _settle(widget.controller.ratings.imdb(id));
  }

  Future<T?> _settle<T>(Future<T?> lookup) {
    lookup.then(
      (value) => _settled[lookup] = value,
      onError: (Object _) => null,
    );
    return lookup;
  }

  T? _settledValue<T>(Future<T?>? lookup) =>
      lookup == null ? null : _settled[lookup] as T?;

  /// Douban's subject for the film, or for the season the page shows: Douban
  /// rates each season of a series on its own.
  Future<DoubanSubject?>? _doubanFor(EmbyItem item) {
    if (!widget.controller.externalRatings) return null;
    final ratings = widget.controller.ratings;
    switch (item.type) {
      case 'Movie':
        return _doubanLookups['movie'] ??= _settle(
          ratings.douban(doubanQueryFor(item)),
        );
      case 'Series':
        final picked = _seasonId;
        return _doubanLookups['season:$picked'] ??= _settle(
          _seriesDouban(item, picked),
        );
      case 'Episode':
        return _doubanLookups['episode'] ??= _settle(_episodeDouban(item));
    }
    return null;
  }

  Future<DoubanSubject?> _seriesDouban(EmbyItem series, String? picked) async {
    int? season;
    try {
      final data = await _series;
      final next = picked == null ? (await _nextUp)?.episode : null;
      if (data != null) {
        season = _selectedSeason(data, next, picked)?.seasonNumber;
      }
    } catch (_) {
      // Without its seasons the series is rated by its first season.
    }
    return widget.controller.ratings.douban(
      doubanQueryFor(series, season: season),
    );
  }

  Future<DoubanSubject?> _episodeDouban(EmbyItem episode) async {
    final seriesId = episode.seriesId;
    if (seriesId == null) return null;
    final EmbyItem series;
    try {
      series = await _api.detail(_account, seriesId, cancelToken: _extras);
    } catch (_) {
      return null;
    }
    return widget.controller.ratings.douban(
      doubanQueryFor(series, season: episode.seasonNumber),
    );
  }

  /// The season the episode list shows: the one picked, else the next
  /// episode's, else the first regular season.
  EmbyItem? _selectedSeason(
    _SeriesData data,
    EmbyItem? nextUp, [
    String? picked,
  ]) {
    final seasons = data.seasons;
    final selected =
        picked ??
        _seasonId ??
        seasons
            .where((season) => season.id == nextUp?.seasonId)
            .firstOrNull
            ?.id ??
        seasons
            .where((season) => (season.seasonNumber ?? 1) > 0)
            .firstOrNull
            ?.id ??
        seasons.firstOrNull?.id;
    return seasons.where((season) => season.id == selected).firstOrNull;
  }

  // Bypass both built-in engines, even if opening the title crashes the TV.
  Future<void> _playExternal(EmbyItem item, {String? sourceId}) async {
    if (_launching) return;
    _launching = true;
    final account = _account;
    try {
      if (sourceId == null && item.mediaSources.isEmpty) {
        item = await _api.detail(account, item.id);
      }
      if (!mounted) return;
      sourceId ??= item.mediaSources.firstOrNull?.id;
      if (sourceId == null || sourceId.isEmpty) {
        showMessage(context, '没有可供外置播放器打开的媒体版本。');
        return;
      }
      final target = await _external.choose(context);
      if (target == null || !mounted) return;
      final ticks = item.userData.positionTicks;
      final opened = await _external.launch(
        target: target,
        api: _api,
        account: account,
        route: globalProxy.routeFor(account.route),
        itemId: item.id,
        sourceId: sourceId,
        position: item.userData.played
            ? Duration.zero
            : fromTicks(
                ticks > 0 || item.id != widget.item.id
                    ? ticks
                    : _localResumeTicks,
              ),
        stillCurrent: () => mounted && _account.key == account.key,
      );
      if (mounted && !opened) {
        showMessage(context, '无法启动所选播放器。');
      }
    } catch (_) {
      if (mounted) showMessage(context, '无法启动外置播放，请检查播放器和媒体线路。');
    } finally {
      _launching = false;
    }
  }

  Future<void> _play(
    EmbyItem item, {
    List<EmbyItem> queue = const [],
    bool resume = true,
    String? episodeRowSeason,
  }) async {
    if (_launching) return;
    _launching = true;
    // The next-up season may change while playing; leave the focused
    // episode on screen when the remote returns to the detail page.
    if (widget.television) _seasonId ??= episodeRowSeason;
    try {
      final seriesId = item.seriesId;
      if (queue.isEmpty && seriesId != null) {
        try {
          queue = (await _api.episodes(
            _account,
            seriesId,
          )).where((episode) => !episode.isVirtual).toList();
        } on EmbyException {
          // A title can still play if the server cannot supply its queue.
        }
      }
      if (!mounted) return;
      await openPlayer(
        context,
        controller: widget.controller,
        account: _account,
        item: item,
        queue: queue,
        resume: resume,
        mediaSourceId: item.id == widget.item.id ? _version : null,
      );
      if (!mounted) return;
      setState(() {
        _played = null;
        _load();
      });
      widget.onChanged();
    } finally {
      _launching = false;
    }
  }

  /// Plays the next episode of the series, resolving it first when the
  /// episode list is still loading.
  Future<void> _playSeries() async {
    if (_launching) return;
    final series = _series;
    if (series == null) return;
    _launching = true;
    _SeriesData data;
    try {
      data = await series;
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '读取剧集列表');
      if (mounted) {
        _launching = false;
        showFailure(context, failure);
      }
      return;
    }
    final next = await _nextUp;
    if (!mounted) return;
    _launching = false;
    final target = seriesTarget(data.episodes, next?.episode);
    if (target == null) {
      showMessage(context, '这部剧还没有可播放的剧集');
      return;
    }
    await _play(target.episode, queue: data.episodes, resume: target.resume);
  }

  Future<void> _setFavorite(EmbyItem item) async {
    if (_updating) return;
    final value = !(_favorite ?? item.userData.isFavorite);
    setState(() => _updating = true);
    try {
      await _scope.activity.edit(
        () => _api.setFavorite(_account, item.id, value),
        itemId: item.id,
        favorite: value,
      );
      if (mounted) {
        setState(() => _favorite = value);
        widget.onChanged();
      }
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '更新收藏');
      if (mounted) showFailure(context, failure);
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Future<void> _setPlayed(EmbyItem item, {bool? value}) async {
    if (_updating) return;
    final played =
        value ??
        !(item.id == _detailsId
            ? _played ?? item.userData.played
            : item.userData.played);
    setState(() => _updating = true);
    try {
      await _api.setPlayed(_account, item.id, played);
      if (!mounted) return;
      setState(() {
        if (item.id == _detailsId) _played = played;
        _load();
      });
      widget.onChanged();
      if (played && item.isPlayable) {
        await widget.controller.store.saveResumePoint(_account, item.id, 0);
      }
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '更新已播放状态');
      if (mounted) showFailure(context, failure);
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  String get _detailsId => _seriesId ?? widget.item.id;

  Future<void> _open(EmbyItem item, {bool reload = false}) async {
    await openItem(context, _scope, item);
    if (reload && mounted) setState(_load);
  }

  Future<void> _openSeries(EmbyItem episode) {
    final seriesId = episode.seriesId;
    if (seriesId == null) return Future.value();
    return _open(
      EmbyItem(
        id: seriesId,
        name: episode.seriesName ?? '剧集',
        type: 'Series',
        primaryImageTag: episode.seriesPrimaryImageTag,
      ),
      reload: true,
    );
  }

  Future<void> _chooseVersion(List<EmbyMediaSource> sources) async {
    final selected = await showDialog<EmbyMediaSource>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('选择媒体版本'),
        content: SizedBox(
          width: 410,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final (index, source) in sources.indexed)
                ListTile(
                  autofocus: widget.television && index == 0,
                  selected: source.id == (_version ?? sources.first.id),
                  leading: Icon(
                    source.id == (_version ?? sources.first.id)
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                  ),
                  title: Text(_sourceName(source)),
                  onTap: () => Navigator.of(context).pop(source),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (mounted && selected != null) setState(() => _version = selected.id);
  }

  String _sourceName(EmbyMediaSource source) {
    final video = source.video;
    return [
      source.name ?? source.container?.toUpperCase() ?? '媒体版本',
      ?resolutionLabel(video),
      ?dynamicRangeLabel(video),
      ?sizeLabel(source.size),
    ].join(' · ');
  }

  Future<void> _episodeActions(
    EmbyItem episode,
    _SeriesData data,
    String? season,
  ) async {
    final played = episode.userData.played;
    final resumable = !played && episode.userData.positionTicks > 0;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(episodeLabel(episode, withName: true)),
        children: [
          for (final (index, option) in [
            (
              id: 'play',
              icon: Icons.play_arrow_rounded,
              label: resumable ? '继续播放' : '播放',
            ),
            if (resumable)
              (id: 'restart', icon: Icons.restart_alt_rounded, label: '从头播放'),
            (
              id: 'played',
              icon: played
                  ? Icons.remove_done_rounded
                  : Icons.check_circle_outline_rounded,
              label: played ? '标为未看' : '标为已看',
            ),
            if (Platform.isAndroid)
              (id: 'external', icon: Icons.open_in_new, label: '外置播放器打开原画…'),
            (id: 'details', icon: Icons.info_outline_rounded, label: '查看详情'),
          ].indexed)
            ListTile(
              autofocus: widget.television && index == 0,
              leading: Icon(option.icon),
              title: Text(option.label),
              onTap: () => Navigator.pop(context, option.id),
            ),
        ],
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'play':
        await _play(
          episode,
          queue: data.episodes,
          resume: !played,
          episodeRowSeason: season,
        );
      case 'restart':
        await _play(
          episode,
          queue: data.episodes,
          resume: false,
          episodeRowSeason: season,
        );
      case 'played':
        await _setPlayed(episode, value: !played);
      case 'external':
        await _playExternal(episode);
      case 'details':
        await _open(episode, reload: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = widget.item.type;
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: Text(switch (type) {
          'Series' || 'Season' => '剧集详情',
          'Episode' => '单集详情',
          'BoxSet' => '合集详情',
          _ => '影片详情',
        }),
      ),
      body: SafeArea(
        top: false,
        child: FutureBuilder<EmbyItem>(
          future: _details,
          builder: (context, snapshot) {
            final item = snapshot.data;
            if (item == null) {
              return snapshot.hasError
                  ? RetryMessage(
                      error: snapshot.error,
                      retry: () => setState(_load),
                    )
                  : const Center(child: CircularProgressIndicator());
            }
            return LayoutBuilder(
              builder: (context, bounds) => _content(context, item, bounds),
            );
          },
        ),
      ),
    );
  }

  Widget _content(BuildContext context, EmbyItem item, BoxConstraints bounds) {
    final gutter = pageGutter(context, widget.television);
    final sources = item.mediaSources
        .where((source) => source.id.isNotEmpty)
        .toList();
    final source =
        sources.where((source) => source.id == _version).firstOrNull ??
        sources.firstOrNull;
    final credits = mergeCredits(item.people).take(40).toList();
    final stills = const {'Movie', 'Series', 'Episode'}.contains(item.type)
        ? itemStills(item)
        : const <EmbyStill>[];
    final douban = _doubanFor(item);
    final imdb = _imdbFor(item);
    final sections = <Widget>[
      if (_seriesId != null) _episodes(context),
      if (item.type == 'BoxSet') _collection(context),
      if (credits.isNotEmpty)
        PersonShelf(
          title: '演职员',
          people: credits,
          api: _api,
          account: _account,
          television: widget.television,
          onOpen: _open,
        ),
      if (stills.isNotEmpty)
        StillsShelf(
          api: _api,
          account: _account,
          stills: stills,
          television: widget.television,
        ),
    ];
    return ListView(
      padding: const EdgeInsets.only(bottom: 38),
      children: [
        _RevealOnFocus(
          enabled: widget.television,
          child: _header(
            context,
            item,
            bounds.maxWidth,
            sources,
            source,
            douban: douban,
            imdb: imdb,
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final section in sections) ...[
                const SizedBox(height: 28),
                section,
              ],
              _facts(item, douban),
              if (item.isPlayable && source != null) ...[
                const SizedBox(height: 28),
                MediaInfoCard(
                  source: source,
                  television: widget.television,
                  showPath: !widget.television,
                ),
              ],
              _similarShelf(item),
            ],
          ),
        ),
      ],
    );
  }

  /// 详细资料, refined with Douban's facts once they arrive.
  Widget _facts(EmbyItem item, Future<DoubanSubject?>? douban) => _lazy(
    () => FutureBuilder<DoubanSubject?>(
      future: douban,
      initialData: _settledValue(douban),
      builder: (context, snapshot) {
        final subject = snapshot.data;
        if (detailFacts(item, douban: subject).isEmpty &&
            detailLinks(item, douban: subject).isEmpty &&
            item.tags.isEmpty) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: 28),
          child: DetailFactsCard(
            item: item,
            douban: subject,
            television: widget.television,
            onTag: (tag) => openQuery(
              context,
              _scope,
              title: tag.name,
              query: EmbyQuery(tagIds: [tag.id]),
            ),
          ),
        );
      },
    ),
  );

  /// Douban's and IMDb's ratings, shown once either arrives.
  Widget _ratingBadges(
    EmbyItem item,
    Future<DoubanSubject?>? douban,
    Future<ImdbRating?>? imdb,
  ) {
    if (douban == null && imdb == null) return const SizedBox.shrink();
    return _lazy(
      () => FutureBuilder<DoubanSubject?>(
        future: douban,
        initialData: _settledValue(douban),
        builder: (context, subject) => FutureBuilder<ImdbRating?>(
          future: imdb,
          initialData: _settledValue(imdb),
          builder: (context, rating) => AnimatedSize(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.topLeft,
            child: ExternalRatingBadges(
              television: widget.television,
              douban: subject.data,
              imdb: rating.data,
              showSeason: item.type != 'Movie',
              showDoubanHonors: item.type != 'Episode',
            ),
          ),
        ),
      ),
    );
  }

  /// Builds [section] when its element is built rather than when the page
  /// is: the list rebuilds sections that scroll back into view from the
  /// page's last build, which may predate the lookups settling.
  Widget _lazy(Widget Function() section) => Builder(builder: (_) => section());

  Widget _header(
    BuildContext context,
    EmbyItem item,
    double width,
    List<EmbyMediaSource> sources,
    EmbyMediaSource? source, {
    Future<DoubanSubject?>? douban,
    Future<ImdbRating?>? imdb,
  }) {
    final wide = widget.television || width >= 760;
    final gutter = pageGutter(context, widget.television);
    final backdropType = EmbyApi.hasImage(item, 'Backdrop')
        ? 'Backdrop'
        : EmbyApi.hasImage(item, 'Thumb')
        ? 'Thumb'
        : null;
    final episode = item.type == 'Episode';
    final info = _info(
      context,
      item,
      wide,
      sources,
      source,
      douban: douban,
      imdb: imdb,
    );
    final poster = ClipRRect(
      borderRadius: BorderRadius.circular(15),
      child: AspectRatio(
        aspectRatio: episode ? 16 / 9 : 2 / 3,
        child: EmbyArtwork(
          api: _api,
          account: _account,
          item: item,
          width: episode ? 640 : 480,
        ),
      ),
    );
    if (wide) {
      final posterWidth = episode
          ? (width * 0.3).clamp(240.0, 360.0)
          : (width * 0.2).clamp(170.0, 240.0);
      return Stack(
        children: [
          if (backdropType != null)
            Positioned.fill(
              left: width * 0.28,
              child: EmbyArtwork(
                api: _api,
                account: _account,
                item: item,
                type: backdropType,
                width: 1280,
                alignment: Alignment.topCenter,
                placeholder: const SizedBox.shrink(),
              ),
            ),
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    MaokaiColors.canvas,
                    MaokaiColors.canvas,
                    Color(0xD90C1318),
                    Color(0x260C1318),
                  ],
                  stops: [0, 0.3, 0.55, 1],
                ),
              ),
            ),
          ),
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x000C1318), MaokaiColors.canvas],
                  stops: [0.62, 1],
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: posterWidth, child: poster),
                const SizedBox(width: 28),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: info,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (backdropType != null || episode)
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                EmbyArtwork(
                  api: _api,
                  account: _account,
                  item: item,
                  type: backdropType ?? 'Primary',
                  width: 1000,
                  alignment: Alignment.topCenter,
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x000C1318), MaokaiColors.canvas],
                      stops: [0.55, 1],
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 14),
            child: Center(child: SizedBox(width: 150, child: poster)),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 4),
          child: info,
        ),
      ],
    );
  }

  Widget _info(
    BuildContext context,
    EmbyItem item,
    bool wide,
    List<EmbyMediaSource> sources,
    EmbyMediaSource? source, {
    Future<DoubanSubject?>? douban,
    Future<ImdbRating?>? imdb,
  }) {
    final favorite = _favorite ?? item.userData.isFavorite;
    final played = _played ?? item.userData.played;
    final canResume =
        !played && (item.userData.positionTicks > 0 || _localResumeTicks > 0);
    final episode = item.type == 'Episode';
    final eyebrow = episode
        ? [
            if (item.seriesName?.isNotEmpty == true) item.seriesName!,
            episodeLabel(item),
          ].where((part) => part.isNotEmpty).join(' · ')
        : '';
    final links = [
      for (final genre in item.genreItems.take(6))
        LinkChip(
          label: genre.name,
          television: widget.television,
          onTap: () => openQuery(
            context,
            _scope,
            title: genre.name,
            query: EmbyQuery(genreIds: [genre.id]),
          ),
        ),
      if (item.genreItems.isEmpty)
        for (final genre in item.genres.take(6))
          LinkChip(label: genre, television: widget.television),
      for (final studio in item.studios.take(3))
        LinkChip(
          label: studio.name,
          television: widget.television,
          onTap: studio.id.isEmpty
              ? null
              : () => openQuery(
                  context,
                  _scope,
                  title: studio.name,
                  query: EmbyQuery(studioIds: [studio.id]),
                ),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (eyebrow.isNotEmpty) ...[
          Text(
            eyebrow,
            style: const TextStyle(
              color: MaokaiColors.accent,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 6),
        ],
        _title(context, item, wide),
        const SizedBox(height: 10),
        Wrap(
          spacing: 14,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: _meta(item, source, canResume),
        ),
        _ratingBadges(item, douban, imdb),
        if (item.tagline?.isNotEmpty == true) ...[
          const SizedBox(height: 12),
          Text(
            item.tagline!,
            style: const TextStyle(
              fontStyle: FontStyle.italic,
              color: MaokaiColors.foreground,
              fontSize: 15,
            ),
          ),
        ],
        if (item.overview?.isNotEmpty == true) ...[
          const SizedBox(height: 10),
          ExpandableText(
            item.overview!,
            maxLines: wide ? 4 : 5,
            style: TextStyle(
              fontSize: wide ? 15.5 : 14,
              height: 1.6,
              color: MaokaiColors.muted,
            ),
          ),
        ] else if (douban != null && item.type != 'Episode')
          // A season's summary on Douban would misdescribe one episode.
          _lazy(
            () => FutureBuilder<DoubanSubject?>(
              future: douban,
              initialData: _settledValue(douban),
              builder: (context, snapshot) {
                final intro = snapshot.data?.intro;
                if (intro == null || intro.isEmpty) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: ExpandableText(
                    intro,
                    maxLines: wide ? 4 : 5,
                    style: TextStyle(
                      fontSize: wide ? 15.5 : 14,
                      height: 1.6,
                      color: MaokaiColors.muted,
                    ),
                  ),
                );
              },
            ),
          ),
        if (links.isNotEmpty) ...[
          const SizedBox(height: 12),
          FocusTraversalGroup(
            child: Wrap(spacing: 7, runSpacing: 7, children: links),
          ),
        ],
        const SizedBox(height: 18),
        FocusTraversalGroup(
          // The actions wrap on a TV; left and right go through them in
          // reading order, so the second line is reachable too.
          child: ControlRow(
            acrossLines: true,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (item.isPlayable) ...[
                  // The play buttons stay enabled while the player opens,
                  // so a remote keeps its place on them; _play ignores
                  // presses meanwhile.
                  FilledButton.icon(
                    autofocus: widget.television,
                    onPressed: () => _play(item, resume: !played),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(canResume ? '继续播放' : '播放'),
                  ),
                  if (canResume)
                    OutlinedButton.icon(
                      onPressed: () => _play(item, resume: false),
                      icon: const Icon(Icons.restart_alt_rounded),
                      label: const Text('从头播放'),
                    ),
                  if (Platform.isAndroid)
                    OutlinedButton.icon(
                      onPressed: () =>
                          _playExternal(item, sourceId: source?.id),
                      icon: const Icon(Icons.open_in_new),
                      label: const Text('外置播放器打开原画…'),
                    ),
                  if (!widget.television)
                    CastButton(account: _account, item: item),
                  if (item.type == 'Movie' || item.type == 'Episode')
                    DownloadButton(
                      controller: widget.controller,
                      account: _account,
                      item: item,
                      mediaSourceId: source?.id,
                      television: widget.television,
                    ),
                ] else if (_seriesId != null)
                  _seriesPlayButton(),
                if (episode && item.seriesId != null)
                  OutlinedButton.icon(
                    onPressed: () => _openSeries(item),
                    icon: const Icon(Icons.tv_rounded),
                    label: const Text('前往剧集'),
                  ),
                OutlinedButton.icon(
                  onPressed: _updating ? null : () => _setFavorite(item),
                  icon: Icon(
                    favorite
                        ? Icons.bookmark_rounded
                        : Icons.bookmark_outline_rounded,
                  ),
                  label: Text(favorite ? '已收藏' : '收藏'),
                ),
                if (item.isPlayable || item.type == 'Series')
                  OutlinedButton.icon(
                    onPressed: _updating ? null : () => _setPlayed(item),
                    icon: Icon(
                      played
                          ? Icons.check_circle_rounded
                          : Icons.check_circle_outline_rounded,
                    ),
                    label: Text(played ? '已观看' : '标为已看'),
                  ),
                if (sources.length > 1)
                  OutlinedButton.icon(
                    onPressed: () => _chooseVersion(sources),
                    icon: const Icon(Icons.layers_outlined),
                    label: const Text('选择版本'),
                  ),
                ...detailListActions(_scope, item),
                MetadataRefreshButton(
                  controller: widget.controller,
                  account: _account,
                  item: item,
                  television: widget.television,
                ),
              ],
            ),
          ),
        ),
        if (sources.length > 1 && source != null) ...[
          const SizedBox(height: 10),
          Text(
            _sourceName(source),
            style: const TextStyle(color: MaokaiColors.muted),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ],
    );
  }

  Widget _title(BuildContext context, EmbyItem item, bool wide) {
    final text = Text(
      item.name,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.displaySmall
          ?.copyWith(fontSize: wide ? 44 : 32, height: 1.12),
    );
    if (item.type == 'Episode' || !EmbyApi.hasImage(item, 'Logo')) return text;
    return Semantics(
      header: true,
      label: item.name,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: wide ? 104 : 76,
          maxWidth: wide ? 440 : 300,
        ),
        child: EmbyArtwork(
          api: _api,
          account: _account,
          item: item,
          type: 'Logo',
          width: 800,
          fit: BoxFit.contain,
          alignment: Alignment.centerLeft,
          placeholder: Align(alignment: Alignment.centerLeft, child: text),
        ),
      ),
    );
  }

  List<Widget> _meta(EmbyItem item, EmbyMediaSource? source, bool canResume) {
    final runtime = item.runtimeTicks ?? 0;
    final rating = item.communityRating;
    final critic = item.criticRating;
    final remaining = canResume
        ? runtime -
              (item.userData.positionTicks > 0
                  ? item.userData.positionTicks
                  : _localResumeTicks)
        : runtime;
    final year = item.productionYear ?? item.premiereDate?.toUtc().year;
    final endYear = item.endDate?.toUtc().year;
    final video = source?.video;
    final resolution = item.isPlayable ? resolutionLabel(video) : null;
    final dimensions = item.isPlayable ? resolutionDimensions(video) : null;
    return [
      if (item.type == 'Episode' && item.premiereDate != null)
        MetaPill(label: dateLabel(item.premiereDate!))
      else if (year != null)
        MetaPill(
          label:
              item.type == 'Series' &&
                  item.status == 'Ended' &&
                  endYear != null &&
                  endYear != year
              ? '$year–$endYear'
              : '$year',
        ),
      if (item.officialRating?.isNotEmpty == true)
        MetaPill(label: item.officialRating!, outlined: true),
      if (rating != null && rating > 0)
        MetaPill(
          icon: Icons.star_rounded,
          label: rating.toStringAsFixed(1),
          semanticLabel: '评分 ${rating.toStringAsFixed(1)}',
        ),
      if (critic != null && critic > 0)
        MetaPill(
          icon: Icons.thumb_up_alt_outlined,
          label: '${critic.round()}%',
          semanticLabel: '影评人好评率 ${critic.round()}%',
        ),
      if (item.isPlayable && runtime >= 600000000) ...[
        MetaPill(label: runtimeLabel(runtime)),
        if (remaining > 0)
          MetaPill(
            label: endTimeLabel(Duration(microseconds: remaining ~/ 10)),
          ),
      ],
      if (resolution != null)
        MetaPill(
          label: resolution,
          outlined: true,
          semanticLabel: '分辨率 $resolution',
        ),
      if (dimensions != null)
        MetaPill(label: dimensions, semanticLabel: '像素分辨率 $dimensions'),
      if (item.type == 'Series') ...[
        if (item.status == 'Continuing')
          const MetaPill(label: '连载中')
        else if (item.status == 'Ended')
          const MetaPill(label: '已完结'),
        if (item.childCount case final int seasons when seasons > 0)
          MetaPill(label: '$seasons 季'),
        if (item.recursiveItemCount case final int count when count > 0)
          MetaPill(label: '$count 集'),
      ],
      if (item.type == 'BoxSet')
        if (item.childCount case final int count when count > 0)
          MetaPill(label: '$count 部'),
      if (item.hasChineseSubtitles)
        const MediaBadge(label: '中字', semanticLabel: '有中文字幕'),
    ];
  }

  Widget _seriesPlayButton() => FutureBuilder<_SeriesData>(
    future: _series,
    builder: (context, series) => FutureBuilder<({EmbyItem? episode})>(
      future: _nextUp,
      builder: (context, next) {
        final data = series.data;
        final target = data == null || next.data == null
            ? null
            : seriesTarget(data.episodes, next.data!.episode);
        return FilledButton.icon(
          autofocus: widget.television,
          onPressed: _playSeries,
          icon: const Icon(Icons.play_arrow_rounded),
          label: Text(target?.label ?? '播放'),
        );
      },
    ),
  );

  Widget _episodes(BuildContext context) => FutureBuilder<_SeriesData>(
    future: _series,
    builder: (context, snapshot) {
      final data = snapshot.data;
      if (data == null) {
        return snapshot.hasError
            ? RetryMessage(
                error: snapshot.error,
                retry: () => setState(_load),
                autofocus: false,
              )
            : const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: CircularProgressIndicator()),
              );
      }
      return FutureBuilder<({EmbyItem? episode})>(
        future: _nextUp,
        builder: (context, next) =>
            _episodeList(context, data, next.data?.episode),
      );
    },
  );

  Widget _episodeList(
    BuildContext context,
    _SeriesData data,
    EmbyItem? nextUp,
  ) {
    final seasons = data.seasons;
    final selectedSeason = _selectedSeason(data, nextUp);
    final selected = selectedSeason?.id;
    final episodes = selectedSeason == null
        ? data.episodes
        : data.episodes
              .where(
                (item) =>
                    item.seasonId == selectedSeason.id ||
                    (item.seasonId == null &&
                        item.seasonNumber == selectedSeason.seasonNumber),
              )
              .toList();
    final target = seriesTarget(episodes, nextUp)?.episode;
    final wide = MediaQuery.sizeOf(context).width >= 760 || widget.television;
    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShelfHeader(
            title: '剧集',
            subtitle: [
              if (seasons.length > 1) '${seasons.length} 季',
              '共 ${data.episodes.length} 集',
            ].join(' · '),
            trailing: SeasonDownloadButton(
              controller: widget.controller,
              account: _account,
              episodes: episodes,
            ),
          ),
          const SizedBox(height: 12),
          if (seasons.length > 1) ...[
            Wrap(
              spacing: 9,
              runSpacing: 7,
              children: [
                for (final season in seasons)
                  ChoiceChip(
                    label: Text(season.name),
                    selected: season.id == selected,
                    onSelected: (_) => setState(() => _seasonId = season.id),
                  ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          if (episodes.isEmpty)
            const PageMessage(icon: Icons.movie_outlined, title: '这一季没有可播放的剧集')
          else
            EpisodePages(
              key: ValueKey(selected),
              items: episodes,
              target: episodes.indexWhere((item) => item.id == target?.id),
              onBrowse: () => _seasonId = selected,
              builder: (context, start, end) => Column(
                children: [
                  for (final item in episodes.getRange(start, end))
                    Padding(
                      key: ValueKey(item.id),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: GestureDetector(
                              onLongPress: () =>
                                  _episodeActions(item, data, selected),
                              child: FocusCard(
                                television: widget.television,
                                label: episodeLabel(item, withName: true),
                                // _play guards a second launch without dropping the
                                // remote's focus from this row.
                                onTap: () => _play(
                                  item,
                                  queue: data.episodes,
                                  resume: !item.userData.played,
                                  episodeRowSeason: selected,
                                ),
                                child: _EpisodeRow(
                                  api: _api,
                                  account: _account,
                                  item: item,
                                  wide: wide,
                                  next: item.id == nextUp?.id,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: '更多操作',
                            onPressed: () =>
                                _episodeActions(item, data, selected),
                            icon: const Icon(Icons.more_vert_rounded),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _collection(BuildContext context) => FutureBuilder<List<EmbyItem>>(
    future: _children,
    builder: (context, snapshot) {
      final items = snapshot.data;
      if (items == null) {
        return snapshot.hasError
            ? RetryMessage(
                error: snapshot.error,
                retry: () => setState(_loadExtras),
                autofocus: false,
              )
            : const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: CircularProgressIndicator()),
              );
      }
      if (items.isEmpty) {
        return const PageMessage(
          icon: Icons.collections_bookmark_outlined,
          title: '这个合集还是空的',
        );
      }
      return FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ShelfHeader(title: '合集内容', subtitle: '${items.length} 部'),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, bounds) {
                final target = widget.television ? 158 : 151;
                final columns = (bounds.maxWidth / target).floor().clamp(2, 8);
                final width = (bounds.maxWidth - (columns - 1) * 12) / columns;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final child in items)
                      SizedBox(
                        key: ValueKey(child.id),
                        width: width,
                        child: MediaCard(
                          api: _api,
                          account: _account,
                          item: child,
                          television: widget.television,
                          onTap: () => _open(child, reload: true),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      );
    },
  );

  Widget _similarShelf(EmbyItem item) => FutureBuilder<List<EmbyItem>>(
    future: _similar,
    builder: (context, snapshot) {
      final items = (snapshot.data ?? const <EmbyItem>[])
          .where((entry) => entry.id != item.id)
          .toList();
      if (items.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 28),
        child: PosterShelf(
          title: '相似推荐',
          items: items,
          api: _api,
          account: _account,
          television: widget.television,
          onOpen: _open,
        ),
      );
    },
  );
}

/// On TV, brings the whole header back into view when the remote returns to
/// its buttons, so the title and ratings above them are not left cut off.
/// A header taller than the screen keeps the usual scrolling.
class _RevealOnFocus extends StatelessWidget {
  const _RevealOnFocus({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (!focused) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          final header = context.findRenderObject();
          final viewport = Scrollable.maybeOf(context)?.position;
          if (header is! RenderBox ||
              viewport == null ||
              !viewport.hasViewportDimension ||
              header.size.height > viewport.viewportDimension) {
            return;
          }
          // The header is the page's first item. Scrolling to the top avoids
          // ensureVisible, whose offset can be off by the height the header
          // gained when the ratings arrived while it was scrolled away.
          unawaited(
            viewport.animateTo(
              viewport.minScrollExtent,
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
            ),
          );
        });
      },
      child: child,
    );
  }
}

/// What a series page offers to play: Emby's next episode, else an episode
/// in progress, else the first unwatched one, else the first episode.
SeriesTarget? seriesTarget(List<EmbyItem> episodes, EmbyItem? nextUp) {
  String describe(String verb, EmbyItem episode) =>
      [verb, episodeLabel(episode)].where((part) => part.isNotEmpty).join(' ');
  final started = episodes.any(
    (episode) => episode.userData.played || episode.userData.positionTicks > 0,
  );
  if (nextUp != null) {
    final resume = nextUp.userData.positionTicks > 0;
    return (
      episode: nextUp,
      resume: resume,
      label: describe(started || resume ? '继续观看' : '播放', nextUp),
    );
  }
  if (episodes.isEmpty) return null;
  final inProgress = episodes
      .where(
        (episode) =>
            !episode.userData.played && episode.userData.positionTicks > 0,
      )
      .firstOrNull;
  if (inProgress != null) {
    return (
      episode: inProgress,
      resume: true,
      label: describe('继续观看', inProgress),
    );
  }
  final regular = episodes.where((episode) => (episode.seasonNumber ?? 1) > 0);
  final unwatched = regular
      .where((episode) => !episode.userData.played)
      .firstOrNull;
  if (unwatched != null) {
    return (
      episode: unwatched,
      resume: false,
      label: describe(started ? '继续观看' : '播放', unwatched),
    );
  }
  final first = regular.firstOrNull ?? episodes.first;
  return (episode: first, resume: false, label: describe('重新观看', first));
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    required this.api,
    required this.account,
    required this.item,
    required this.wide,
    this.next = false,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final bool wide;

  /// Marks the episode Emby suggests watching next.
  final bool next;

  @override
  Widget build(BuildContext context) {
    final runtime = item.runtimeTicks ?? 0;
    final position = item.userData.positionTicks;
    final played = item.userData.played;
    final resolution = resolutionLabel(item.mediaSources.firstOrNull?.video);
    final meta = [
      if (item.premiereDate != null) dateLabel(item.premiereDate!),
      if (runtime >= 600000000) runtimeLabel(runtime),
      ?resolution,
      if (played)
        '已观看'
      else if (position > 0 && runtime > 0)
        '已看 ${(position * 100 / runtime).clamp(1, 99).round()}%',
    ].join(' · ');
    return Container(
      color: next ? MaokaiColors.raised : MaokaiColors.panel,
      padding: const EdgeInsets.all(9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: wide ? 172 : 128,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    EmbyArtwork(
                      api: api,
                      account: account,
                      item: item,
                      type: item.primaryImageTag != null
                          ? 'Primary'
                          : artworkType(item),
                      width: 420,
                    ),
                    if (item.hasChineseSubtitles)
                      const Positioned(
                        top: 5,
                        left: 5,
                        child: MediaBadge(label: '中字'),
                      ),
                    if (played)
                      const Positioned(
                        top: 5,
                        right: 5,
                        child: CircleAvatar(
                          backgroundColor: MaokaiColors.ink,
                          foregroundColor: MaokaiColors.accent,
                          radius: 11,
                          child: Icon(
                            Icons.check,
                            size: 15,
                            semanticLabel: '已观看',
                          ),
                        ),
                      ),
                    if (!played && runtime > 0 && position > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: (position / runtime).clamp(0.0, 1.0),
                          minHeight: 3,
                          color: MaokaiColors.accent,
                          backgroundColor: MaokaiColors.canvas.withValues(
                            alpha: 0.7,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        episodeLabel(item, withName: true),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (next)
                      const Padding(
                        padding: EdgeInsets.only(left: 6),
                        child: MediaBadge(label: '下一集', strong: true),
                      ),
                  ],
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    meta,
                    style: const TextStyle(
                      color: MaokaiColors.muted,
                      fontSize: 12.5,
                    ),
                  ),
                ],
                if (item.overview?.isNotEmpty == true) ...[
                  const SizedBox(height: 4),
                  Text(
                    item.overview!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: MaokaiColors.muted,
                      height: 1.4,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
