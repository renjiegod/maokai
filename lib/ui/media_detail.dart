import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../playback/player_page.dart';
import 'app_controller.dart';
import 'cloud_view.dart';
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
      ),
    ),
  );
}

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
  final EmbyItem item;
  final bool television;
  final VoidCallback onChanged;

  @override
  State<MediaDetailPage> createState() => _MediaDetailPageState();
}

class _MediaDetailPageState extends State<MediaDetailPage> {
  late Future<EmbyItem> _details;
  Future<({List<EmbyItem> seasons, List<EmbyItem> episodes})>? _series;
  bool? _favorite;
  bool? _played;
  bool _updating = false;
  bool _launching = false;
  String? _version;
  String? _seasonId;
  int _localResumeTicks = 0;
  CancelToken? _request;

  EmbyApi get _api => widget.controller.api;
  EmbyAccount get _account {
    final active = widget.controller.account;
    return active != null && active.key == widget.account.key
        ? active
        : widget.account;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final item = widget.item;
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    _details = _loadDetails(item.id, request);
    if (item.type == 'Series') {
      _series = _loadSeries(item.id, request);
      _series?.ignore();
    }
  }

  @override
  void dispose() {
    _request?.cancel();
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

  Future<({List<EmbyItem> seasons, List<EmbyItem> episodes})> _loadSeries(
    String seriesId,
    CancelToken request,
  ) async {
    final rows = await Future.wait([
      _api.seasons(_account, seriesId, cancelToken: request),
      _api.episodes(_account, seriesId, cancelToken: request),
    ]);
    return (seasons: rows[0], episodes: rows[1]);
  }

  Future<void> _play(
    EmbyItem item, {
    List<EmbyItem> queue = const [],
    bool resume = true,
  }) async {
    if (_launching) return;
    setState(() => _launching = true);
    try {
      final seriesId = item.seriesId;
      if (queue.isEmpty && seriesId != null) {
        try {
          queue = await _api.episodes(_account, seriesId);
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
      if (mounted) setState(() => _launching = false);
    }
  }

  Future<void> _setFavorite(EmbyItem item) async {
    if (_updating) return;
    final value = !(_favorite ?? item.userData.isFavorite);
    setState(() => _updating = true);
    try {
      await _api.setFavorite(_account, item.id, value);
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

  Future<void> _setPlayed(EmbyItem item) async {
    if (_updating) return;
    final value = !(_played ?? item.userData.played);
    setState(() => _updating = true);
    try {
      await _api.setPlayed(_account, item.id, value);
      if (!mounted) return;
      setState(() {
        _played = value;
        _load();
      });
      widget.onChanged();
      if (value) {
        await widget.controller.store.saveResumePoint(_account, item.id, 0);
      }
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '更新已播放状态');
      if (mounted) showFailure(context, failure);
    } finally {
      if (mounted) setState(() => _updating = false);
    }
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
    final video = source.streams
        .where((stream) => stream.type == 'Video')
        .firstOrNull;
    return [
      source.name ?? source.container?.toUpperCase() ?? '媒体版本',
      if (video?.height != null) '${video!.height}p',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, widget.television);
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: Text(widget.item.type == 'Series' ? '剧集详情' : '影片详情'),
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
            return ListView(
              padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 38),
              children: [
                _feature(context, item),
                if (item.type == 'Series') ...[
                  const SizedBox(height: 28),
                  _episodes(context),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _feature(BuildContext context, EmbyItem item) {
    final caption = mediaCaption(item);
    final runtime = item.runtimeTicks;
    final rating = item.communityRating;
    final meta = [
      if (caption.isNotEmpty) caption,
      if (runtime != null && runtime >= 600000000) '${runtime ~/ 600000000} 分钟',
      if (rating != null && rating > 0) '评分 ${rating.toStringAsFixed(1)}',
    ].join('  ·  ');
    final sources = item.mediaSources
        .where((source) => source.id.isNotEmpty)
        .toList();
    final source =
        sources.where((source) => source.id == _version).firstOrNull ??
        sources.firstOrNull;
    final favorite = _favorite ?? item.userData.isFavorite;
    final played = _played ?? item.userData.played;
    final canResume =
        !played && (item.userData.positionTicks > 0 || _localResumeTicks > 0);
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide = bounds.maxWidth >= 670;
        final feature = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!wide) ...[
              AspectRatio(
                aspectRatio: 21 / 9,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(15),
                  child: EmbyArtwork(
                    api: _api,
                    account: _account,
                    item: item,
                    type:
                        item.backdropImageTag != null ||
                            item.parentBackdropImageTag != null
                        ? 'Backdrop'
                        : 'Primary',
                    width: 1000,
                    alignment: Alignment.topCenter,
                  ),
                ),
              ),
              const SizedBox(height: 15),
            ],
            if (meta.isNotEmpty) ...[
              Text(meta, style: const TextStyle(color: MaokaiColors.accent)),
              const SizedBox(height: 8),
            ],
            Text(
              item.name,
              style: Theme.of(context).textTheme.displaySmall
                  ?.copyWith(fontSize: wide ? 46 : 34),
            ),
            if (item.overview?.isNotEmpty == true) ...[
              const SizedBox(height: 13),
              Text(
                item.overview!,
                style: TextStyle(
                  fontSize: wide ? 16 : 14,
                  height: 1.6,
                  color: MaokaiColors.muted,
                ),
              ),
            ],
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (item.isPlayable)
                  FilledButton.icon(
                    autofocus: widget.television,
                    onPressed: _launching
                        ? null
                        : () => _play(item, resume: !played),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(canResume ? '继续播放' : '播放'),
                  ),
                if (item.isPlayable && canResume)
                  OutlinedButton.icon(
                    onPressed: _launching
                        ? null
                        : () => _play(item, resume: false),
                    icon: const Icon(Icons.restart_alt_rounded),
                    label: const Text('从头播放'),
                  ),
                if (item.isPlayable && !widget.television)
                  CastButton(account: _account, item: item),
                OutlinedButton.icon(
                  onPressed: _updating ? null : () => _setFavorite(item),
                  icon: Icon(
                    favorite
                        ? Icons.bookmark_rounded
                        : Icons.bookmark_outline_rounded,
                  ),
                  label: Text(favorite ? '已收藏' : '收藏'),
                ),
                if (item.isPlayable)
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
              ],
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
        if (!wide) return feature;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: bounds.maxWidth.clamp(160, 230).toDouble(),
              child: AspectRatio(
                aspectRatio: 2 / 3,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(15),
                  child: EmbyArtwork(
                    api: _api,
                    account: _account,
                    item: item,
                    width: 470,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 27),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: feature,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _episodes(BuildContext context) => FutureBuilder(
    future: _series,
    builder: (context, snapshot) {
      final data = snapshot.data;
      if (data == null) {
        return snapshot.hasError
            ? RetryMessage(error: snapshot.error, retry: () => setState(_load))
            : const Center(child: CircularProgressIndicator());
      }
      final seasons = data.seasons;
      final selected = _seasonId ?? seasons.firstOrNull?.id;
      final selectedSeason = seasons
          .where((season) => season.id == selected)
          .firstOrNull;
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
      return FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('剧集', style: Theme.of(context).textTheme.titleLarge),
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
              const PageMessage(
                icon: Icons.movie_outlined,
                title: '这一季没有可播放的剧集',
              ),
            for (final (index, item) in episodes.indexed)
              Padding(
                key: ValueKey(item.id),
                padding: const EdgeInsets.only(bottom: 8),
                child: FocusCard(
                  television: widget.television,
                  autofocus: index == 0 && widget.television,
                  onTap: _launching
                      ? null
                      : () => _play(
                          item,
                          queue: data.episodes,
                          resume: !item.userData.played,
                        ),
                  child: _EpisodeRow(api: _api, account: _account, item: item),
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    required this.api,
    required this.account,
    required this.item,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;

  @override
  Widget build(BuildContext context) {
    final number = item.episodeNumber;
    final runtime = item.runtimeTicks;
    final position = item.userData.positionTicks;
    return Container(
      color: MaokaiColors.panel,
      padding: const EdgeInsets.all(9),
      child: Row(
        children: [
          SizedBox(
            width: 103,
            height: 62,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: EmbyArtwork(api: api, account: account, item: item),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  number == null ? item.name : '$number. ${item.name}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (runtime != null &&
                    runtime > 0 &&
                    position > 0 &&
                    !item.userData.played) ...[
                  const SizedBox(height: 9),
                  LinearProgressIndicator(
                    value: (position / runtime).clamp(0.0, 1.0).toDouble(),
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ] else if (item.overview?.isNotEmpty == true) ...[
                  const SizedBox(height: 4),
                  Text(
                    item.overview!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: MaokaiColors.muted),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            item.userData.played
                ? Icons.check_rounded
                : Icons.play_circle_outline_rounded,
            color: MaokaiColors.accent,
            semanticLabel: item.userData.played ? '已观看' : '播放',
          ),
          const SizedBox(width: 5),
        ],
      ),
    );
  }
}
