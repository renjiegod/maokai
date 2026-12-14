import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../home_widget/continue_watching.dart';
import 'browse_controls.dart';
import 'home_libraries.dart';
import 'library_admin.dart';
import 'library_preferences.dart';
import 'library_views.dart';
import 'media_widgets.dart';
import 'navigation.dart';
import 'theme.dart';
import 'widgets.dart';

/// Library types whose newest titles get a row on the home page.
const _videoLibraries = {'movies', 'tvshows', 'mixed', 'homevideos', null};

/// The home page. Every row loads on its own, so one failing request shows
/// an inline retry instead of blanking the page.
class HomeView extends StatefulWidget {
  const HomeView({
    super.key,
    required this.scope,
    required this.revision,
    required this.onPlay,
    required this.onLibrary,
  });

  final BrowseScope scope;
  final int revision;
  final MediaSelection onPlay;
  final MediaSelection onLibrary;

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  CancelToken? _request;
  late Future<List<EmbyItem>> _resume;
  late Future<List<EmbyItem>> _nextUp;
  late Future<List<EmbyItem>> _latest;
  late Future<List<EmbyItem>> _views;
  late Future<List<EmbyItem>> _mix;
  final _libraryLatest = <String, Future<List<EmbyItem>>>{};
  late Future<bool> _unreachable;

  /// Which libraries the home page shows, and in what order.
  late Future<HomeLibraries> _arrangement;
  bool _hiding = false;
  late final _homeLibraries = _scope.controller.preferences.homeLibraryChanges;

  /// 管理 keeps one focus node while the rows around it are rebuilt.
  final _manageFocus = FocusNode(debugLabel: '管理');

  BrowseScope get _scope => widget.scope;
  EmbyApi get _api => _scope.api;
  EmbyAccount get _account => _scope.account;

  @override
  void initState() {
    super.initState();
    _load();
    _homeLibraries.addListener(_rearrange);
  }

  @override
  void didUpdateWidget(covariant HomeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) _load();
  }

  @override
  void dispose() {
    _homeLibraries.removeListener(_rearrange);
    _request?.cancel();
    _manageFocus.dispose();
    super.dispose();
  }

  /// Opens 首页媒体库, then shows the remote back on 管理. Hiding a
  /// library there reloads the rows above the button; while they load the
  /// page is shorter and scrolls up, which leaves the focused button out of
  /// sight once they are back.
  Future<void> _manage() async {
    await openHomeLibraries(
      context,
      controller: _scope.controller,
      account: _account,
      television: _scope.television,
    );
    if (!mounted || !_scope.television) return;
    // Waits for the rows: first the libraries, then the 最近添加 rows they
    // bring. The rows show their own failures.
    Future<void> settled(Iterable<Future<Object?>> rows) =>
        Future.wait(rows).then<void>((_) {}, onError: (_) {});
    await settled([_views, _latest]);
    await WidgetsBinding.instance.endOfFrame;
    await settled(_libraryLatest.values);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    if (!_manageFocus.hasPrimaryFocus) _manageFocus.requestFocus();
    final button = _manageFocus.context;
    if (button != null && button.mounted) {
      await Scrollable.ensureVisible(
        button,
        duration: const Duration(milliseconds: 140),
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    }
  }

  CancelToken get _token => _request ??= CancelToken();

  /// Shows the libraries as arranged on the 首页媒体库 page.
  void _rearrange() => setState(() {
    _arrangement = _loadArrangement();
    _views = _loadViews();
    _latest = _loadLatest();
  });

  // Without saved choices the home page shows every library, like before.
  Future<HomeLibraries> _loadArrangement() => _scope.controller.preferences
      .homeLibraries(_account)
      .catchError((Object _) => const HomeLibraries());

  /// The libraries the home page shows, in the arranged order.
  Future<List<EmbyItem>> _loadViews() => _quiet(
    _api.views(_account, cancelToken: _token).then((views) async {
      final arrangement = await _arrangement;
      _hiding = arrangement.hidden.isNotEmpty;
      return arrangement.visible(views);
    }),
  );

  /// The server's newest titles; with libraries hidden from the home page,
  /// the newest of the others.
  Future<List<EmbyItem>> _newest() async {
    final token = _token;
    final arrangement = await _arrangement;
    if (arrangement.hidden.isEmpty) {
      return _api.latest(_account, limit: 24, cancelToken: token);
    }
    final views = await _views;
    final rows = await Future.wait([
      for (final library in views)
        if (_videoLibraries.contains(library.collectionType))
          _latestIn(library).catchError((Object _) => <EmbyItem>[]),
    ]);
    return newestFirst(rows);
  }

  static Future<T> _quiet<T>(Future<T> future) => future..ignore();

  void _load() {
    _request?.cancel();
    _request = CancelToken();
    _arrangement = _loadArrangement();
    _resume = _loadResume();
    _nextUp = _loadNextUp();
    _latest = _loadLatest();
    _views = _loadViews();
    _mix = _loadMix();
    _libraryLatest.clear();
    // The whole page shows one error only when nothing could load, which
    // usually means the server or route is unreachable.
    _unreachable = Future.wait([
      for (final rows in [_resume, _latest, _views])
        rows.then((_) => false, onError: (Object _) => true),
    ]).then((failed) => failed.every((value) => value));
  }

  Future<List<EmbyItem>> _loadResume() => _quiet(
    _api
        .resume(_account, cancelToken: _token)
        .then((items) => items.where((item) => item.isPlayable).toList())
        // Keeps the Android home-screen widget in step with this row.
        .then(
          (items) =>
              ContinueWatchingWidget.instance.share(_api, _account, items),
        ),
  );

  Future<List<EmbyItem>> _loadNextUp() =>
      _quiet(_api.nextUp(_account, limit: 16, cancelToken: _token));

  Future<List<EmbyItem>> _loadLatest() => _quiet(
    _newest().then(
      (items) => items
          .where((item) => item.type == 'Movie' || item.type == 'Series')
          .toList(),
    ),
  );

  Future<List<EmbyItem>> _loadMix() => _quiet(
    _api
        .browse(
          _account,
          const EmbyQuery(sortBy: ['Random'], filters: {'IsUnplayed'}),
          limit: 12,
          cancelToken: _token,
        )
        .then((page) => page.items),
  );

  Future<List<EmbyItem>> _latestIn(EmbyItem library) =>
      _libraryLatest.putIfAbsent(
        library.id,
        () => _quiet(
          _api
              .latest(
                _account,
                parentId: library.id,
                limit: 16,
                cancelToken: _token,
              )
              .then(
                (items) =>
                    items.where((item) => item.type != 'Season').toList(),
              ),
        ),
      );

  void _refresh() => setState(_load);

  Future<void> _resumeMenu(EmbyItem item) async {
    final action = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(item.seriesName ?? item.name),
        children: [
          DialogOption(
            autofocus: _scope.television,
            onPressed: () => Navigator.pop(context, 'play'),
            child: const _MenuRow(Icons.play_arrow_rounded, '继续播放'),
          ),
          DialogOption(
            onPressed: () => Navigator.pop(context, 'open'),
            child: const _MenuRow(Icons.info_outline_rounded, '查看详情'),
          ),
          DialogOption(
            onPressed: () => Navigator.pop(context, 'played'),
            child: const _MenuRow(Icons.check_circle_outline_rounded, '标为已看'),
          ),
          DialogOption(
            onPressed: () => Navigator.pop(context, 'hide'),
            child: const _MenuRow(Icons.visibility_off_outlined, '从继续观看中移除'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'play':
        await widget.onPlay(item);
      case 'open':
        await openItem(context, _scope, item);
      case 'played' || 'hide':
        try {
          if (action == 'played') {
            await _api.setPlayed(_account, item.id, true);
          } else {
            await _api.hideFromResume(_account, item.id);
          }
          if (!mounted) return;
          setState(() {
            _resume = _loadResume();
            if (action == 'played') _nextUp = _loadNextUp();
          });
          showMessage(context, action == 'played' ? '已标为已看' : '已从继续观看中移除');
        } catch (error, stack) {
          final failure = recordFailure(
            error,
            stack,
            operation: action == 'played' ? '标为已看' : '从继续观看中移除',
          );
          if (mounted) showFailure(context, failure);
        }
    }
  }

  /// S1E3 · 剩余 23 分钟, so a resume card says how much is left.
  static String? _remaining(EmbyItem item) {
    final runtime = item.runtimeTicks ?? 0;
    final left = runtime - item.userData.positionTicks;
    final number = item.type == 'Episode' ? episodeLabel(item) : '';
    if (runtime <= 0 || left <= 0) return number.isEmpty ? null : number;
    final minutes = (left / 600000000).ceil();
    final time = minutes < 60
        ? '剩余 $minutes 分钟'
        : minutes % 60 == 0
        ? '剩余 ${minutes ~/ 60} 小时'
        : '剩余 ${minutes ~/ 60} 小时 ${minutes % 60} 分';
    return number.isEmpty ? time : '$number · $time';
  }

  Widget _row<T>({
    required Future<T> future,
    required String title,
    required VoidCallback retry,
    required Widget? Function(T data) builder,
  }) => FutureBuilder<T>(
    future: future,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 26),
          child: _InlineFailure(
            title: title,
            error: snapshot.error,
            retry: retry,
          ),
        );
      }
      final data = snapshot.data;
      final child = data == null ? null : builder(data);
      if (child == null) return const SizedBox.shrink();
      return Padding(padding: const EdgeInsets.only(bottom: 26), child: child);
    },
  );

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, _scope.television);
    final refresh = IconButton(
      onPressed: _refresh,
      icon: const Icon(Icons.refresh_rounded),
      tooltip: '刷新首页',
    );
    return FutureBuilder<bool>(
      future: _unreachable,
      builder: (context, unreachable) {
        if (unreachable.data == true) {
          return FutureBuilder<List<EmbyItem>>(
            future: _views,
            builder: (context, views) => views.hasError
                ? RetryMessage(error: views.error, retry: _refresh)
                : const Center(child: CircularProgressIndicator()),
          );
        }
        return RefreshIndicator(
          onRefresh: () {
            setState(_load);
            return Future.wait([_resume, _latest, _views])
                .then<void>((_) {}, onError: (Object _) {});
          },
          child: ListView(
            key: const PageStorageKey('home-scroll'),
            // A TV lays out every row of the page, which has few of them.
            // Rows built only near the screen are measured by estimate, so
            // after rows above change, the page jumped and a remote's focus
            // on 管理 could end up on a row with no place on the page.
            scrollCacheExtent: _scope.television
                ? const ScrollCacheExtent.pixels(100000)
                : null,
            padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 34),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              PageHeading(
                title: '首页',
                subtitle: _account.serverName,
                action: _scope.television
                    ? FocusTraversalGroup(
                        policy: LineTraversalPolicy(startOfLine: true),
                        child: ControlRow(
                          leftTarget:
                              TvRailScope.maybeOf(context)?.activeNavFocus,
                          child: refresh,
                        ),
                      )
                    : refresh,
              ),
              const SizedBox(height: 22),
              FutureBuilder<List<List<EmbyItem>>>(
                future: Future.wait([
                  _resume.catchError((Object _) => <EmbyItem>[]),
                  _latest.catchError((Object _) => <EmbyItem>[]),
                ]),
                builder: (context, snapshot) {
                  final rows = snapshot.data;
                  if (rows == null) {
                    return const SizedBox(
                      height: 280,
                      child: Center(
                        child: CircularProgressIndicator(
                          semanticsLabel: '载入首页',
                        ),
                      ),
                    );
                  }
                  final seen = <String>{};
                  final featured = [
                    ...rows[0].take(3),
                    ...rows[1],
                  ].where((item) => seen.add(item.id)).take(4).toList();
                  if (featured.isEmpty) return const SizedBox.shrink();
                  final resumeIds = rows[0].map((item) => item.id).toSet();
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 26),
                    child: _HeroCarousel(
                      scope: _scope,
                      items: featured,
                      resumeIds: resumeIds,
                      onOpen: (item) => openItem(context, _scope, item),
                      onPlay: widget.onPlay,
                    ),
                  );
                },
              ),
              _row<List<EmbyItem>>(
                future: _resume,
                title: '继续观看',
                retry: () => setState(() {
                  _resume = _loadResume();
                }),
                builder: (items) => items.isEmpty
                    ? null
                    : PosterShelf(
                        key: const ValueKey('resume'),
                        title: '继续观看',
                        items: items,
                        api: _api,
                        account: _account,
                        television: _scope.television,
                        landscape: true,
                        captionOf: _remaining,
                        onOpen: (item) => widget.onPlay(item),
                        onMenu: _resumeMenu,
                      ),
              ),
              _row<List<EmbyItem>>(
                future: _nextUp,
                title: '接着看',
                retry: () => setState(() {
                  _nextUp = _loadNextUp();
                }),
                builder: (items) => items.isEmpty
                    ? null
                    : PosterShelf(
                        key: const ValueKey('next-up'),
                        title: '接着看',
                        subtitle: '剧集的下一集',
                        items: items,
                        api: _api,
                        account: _account,
                        television: _scope.television,
                        landscape: true,
                        onOpen: (item) => widget.onPlay(item),
                        onMenu: (item) => openItem(context, _scope, item),
                      ),
              ),
              _row<List<EmbyItem>>(
                future: _views,
                title: '最近添加',
                retry: () => setState(() {
                  _views = _loadViews();
                }),
                builder: (views) => _latestRows(views),
              ),
              _row<List<EmbyItem>>(
                future: _mix,
                title: '随便看看',
                retry: () => setState(() {
                  _mix = _loadMix();
                }),
                builder: (items) => items.isEmpty
                    ? null
                    : PosterShelf(
                        key: const ValueKey('mix'),
                        title: '随便看看',
                        subtitle: '还没看过的片子',
                        items: items,
                        api: _api,
                        account: _account,
                        television: _scope.television,
                        trailing: TextButton.icon(
                          onPressed: () => setState(() {
                            _mix = _loadMix();
                          }),
                          icon: const Icon(Icons.shuffle_rounded, size: 18),
                          label: const Text('换一批'),
                        ),
                        onOpen: (item) => openItem(context, _scope, item),
                      ),
              ),
              FutureBuilder<List<EmbyItem>>(
                future: _views,
                builder: (context, snapshot) {
                  final views = snapshot.data ?? const <EmbyItem>[];
                  if (views.isEmpty && !_hiding) return const SizedBox.shrink();
                  final administrators = _scope.controller.administrators;
                  return ListenableBuilder(
                    listenable: administrators,
                    builder: (context, _) => HomeLibraryStrip(
                      scope: _scope,
                      libraries: views,
                      onOpen: widget.onLibrary,
                      onManage: _manage,
                      manageFocus: _manageFocus,
                      onMenu: administrators.allows(_account)
                          ? (library) =>
                                showLibraryAdminMenu(context, _scope, library)
                          : null,
                    ),
                  );
                },
              ),
              FutureBuilder<List<List<EmbyItem>>>(
                future: Future.wait([
                  _resume.catchError((Object _) => <EmbyItem>[]),
                  _latest.catchError((Object _) => <EmbyItem>[]),
                  _views.catchError((Object _) => <EmbyItem>[]),
                ]),
                builder: (context, snapshot) {
                  final rows = snapshot.data;
                  if (rows == null || rows.any((row) => row.isNotEmpty)) {
                    return const SizedBox.shrink();
                  }
                  return const PageMessage(
                    icon: Icons.video_library_outlined,
                    title: '媒体库还没有影片',
                    description: '可以在 Emby 服务端添加电影或剧集，再回来刷新。',
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  /// One 最近添加 row per video library, or a single row for the whole
  /// server when it has at most one.
  Widget? _latestRows(List<EmbyItem> views) {
    final libraries = views
        .where((view) => _videoLibraries.contains(view.collectionType))
        .toList();
    if (libraries.length < 2) {
      final library = libraries.firstOrNull;
      return _row<List<EmbyItem>>(
        future: _latest,
        title: '最近添加',
        retry: () => setState(() {
          _latest = _loadLatest();
        }),
        builder: (items) => items.isEmpty
            ? null
            : PosterShelf(
                key: const ValueKey('latest'),
                title: '最近添加',
                items: items,
                api: _api,
                account: _account,
                television: _scope.television,
                onMore: library == null ? null : () => _openLatest(library),
                onOpen: (item) => openItem(context, _scope, item),
              ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final library in libraries)
          _row<List<EmbyItem>>(
            future: _latestIn(library),
            title: '${library.name} · 最近添加',
            retry: () => setState(() {
              _libraryLatest.remove(library.id);
            }),
            builder: (items) => items.isEmpty
                ? null
                : PosterShelf(
                    key: ValueKey('latest-${library.id}'),
                    title: library.name,
                    subtitle: '最近添加',
                    items: items,
                    api: _api,
                    account: _account,
                    television: _scope.television,
                    onMore: () => _openLatest(library),
                    onOpen: (item) => openItem(context, _scope, item),
                  ),
          ),
      ],
    );
  }

  Future<void> _openLatest(EmbyItem library) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) =>
          LibraryPage(scope: _scope, library: library, initialSort: addedSort),
    ),
  );
}

class _MenuRow extends StatelessWidget {
  const _MenuRow(this.icon, this.label);

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 20, color: MaokaiColors.accent),
      const SizedBox(width: 12),
      Flexible(child: Text(label)),
    ],
  );
}

/// A one-line failure for a single home row, with 重试.
class _InlineFailure extends StatelessWidget {
  const _InlineFailure({
    required this.title,
    required this.error,
    required this.retry,
  });

  final String title;
  final Object? error;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    final failure = failureDiagnostic(error);
    final message =
        failure?.message ??
        switch (error) {
          EmbyException(:final message) => message,
          _ => '操作未完成，请稍后重试。',
        };
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: MaokaiColors.panel,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: MaokaiColors.border),
      ),
      child: Row(
        children: [
          const Icon(Icons.cloud_off_outlined, color: MaokaiColors.muted),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$title 载入失败',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: MaokaiColors.muted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (failure != null) FailureDetailsButton(failure: failure),
          TextButton.icon(
            onPressed: retry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

/// Up to four featured titles that advance on their own unless the user is
/// looking at or interacting with them.
class _HeroCarousel extends StatefulWidget {
  const _HeroCarousel({
    required this.scope,
    required this.items,
    required this.resumeIds,
    required this.onOpen,
    required this.onPlay,
  });

  final BrowseScope scope;
  final List<EmbyItem> items;
  final Set<String> resumeIds;
  final MediaSelection onOpen;
  final MediaSelection onPlay;

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  static const _interval = Duration(seconds: 7);

  final _pages = PageController();
  Timer? _timer;
  int _index = 0;
  bool _focused = false;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_index >= widget.items.length) _index = 0;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pages.dispose();
    super.dispose();
  }

  void _schedule() {
    _timer?.cancel();
    if (widget.items.length < 2) return;
    _timer = Timer.periodic(_interval, (_) {
      if (!mounted || _focused || _hovered || !_pages.hasClients) return;
      if (TickerMode.valuesOf(context).enabled == false) return;
      _go((_index + 1) % widget.items.length);
    });
  }

  void _go(int index) {
    if (!_pages.hasClients) return;
    unawaited(
      _pages.animateToPage(
        index,
        duration: const Duration(milliseconds: 520),
        curve: Curves.easeInOutCubic,
      ),
    );
  }

  void _step(int delta) {
    final count = widget.items.length;
    if (count < 2) return;
    _go((_index + delta + count) % count);
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final television = widget.scope.television;
    final rail = television ? TvRailScope.maybeOf(context) : null;
    return FocusTraversalGroup(
      policy: television ? LineTraversalPolicy() : null,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) => _focused = focused,
        onKeyEvent: (_, event) {
          if (event is KeyUpEvent || items.length < 2) {
            return KeyEventResult.ignored;
          }
          if (event.logicalKey == LogicalKeyboardKey.channelUp ||
              event.logicalKey == LogicalKeyboardKey.mediaTrackNext) {
            _step(1);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.channelDown ||
              event.logicalKey == LogicalKeyboardKey.mediaTrackPrevious) {
            _step(-1);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: MouseRegion(
          onEnter: (_) {
            if (!_hovered) setState(() => _hovered = true);
          },
          onExit: (_) {
            if (_hovered) setState(() => _hovered = false);
          },
          child: Column(
            children: [
              LayoutBuilder(
                builder: (context, bounds) {
                  final wide = bounds.maxWidth >= 650;
                  final height = wide ? 336.0 : 320.0;
                  return SizedBox(
                    height: height,
                    child: Stack(
                      children: [
                        PageView.builder(
                          controller: _pages,
                          itemCount: items.length,
                          onPageChanged: (index) =>
                              setState(() => _index = index),
                          itemBuilder: (context, index) {
                            final item = items[index];
                            return _MediaHero(
                              api: widget.scope.api,
                              account: widget.scope.account,
                              item: item,
                              television: television,
                              autofocus: television && index == 0,
                              resume: widget.resumeIds.contains(item.id),
                              onOpen: () => widget.onOpen(item),
                              onPlay: () => widget.onPlay(item),
                            );
                          },
                        ),
                        if (!television && wide && items.length > 1) ...[
                          Positioned(
                            left: 12,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: AnimatedOpacity(
                                opacity: _hovered ? 1 : 0,
                                duration: const Duration(milliseconds: 160),
                                child: IgnorePointer(
                                  ignoring: !_hovered,
                                  child: _HeroArrowButton(
                                    icon: Icons.chevron_left_rounded,
                                    tooltip: '上一张',
                                    onPressed: () => _step(-1),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            right: 12,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: AnimatedOpacity(
                                opacity: _hovered ? 1 : 0,
                                duration: const Duration(milliseconds: 160),
                                child: IgnorePointer(
                                  ignoring: !_hovered,
                                  child: _HeroArrowButton(
                                    icon: Icons.chevron_right_rounded,
                                    tooltip: '下一张',
                                    onPressed: () => _step(1),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
              if (items.length > 1) ...[
                const SizedBox(height: 10),
                if (television)
                  ControlRow(
                    leftTarget: rail?.activeNavFocus,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: '上一张',
                          onPressed: () => _step(-1),
                          icon: const Icon(Icons.chevron_left_rounded),
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 6),
                        for (var index = 0; index < items.length; index++)
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            margin: const EdgeInsets.symmetric(horizontal: 4),
                            width: index == _index ? 22 : 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: index == _index
                                  ? MaokaiColors.accent
                                  : MaokaiColors.border,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        const SizedBox(width: 6),
                        IconButton(
                          tooltip: '下一张',
                          onPressed: () => _step(1),
                          icon: const Icon(Icons.chevron_right_rounded),
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  )
                else
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var index = 0; index < items.length; index++)
                        GestureDetector(
                          onTap: () => _go(index),
                          behavior: HitTestBehavior.opaque,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 3,
                              vertical: 4,
                            ),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              width: index == _index ? 22 : 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: index == _index
                                    ? MaokaiColors.accent
                                    : MaokaiColors.border,
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _HeroArrowButton extends StatelessWidget {
  const _HeroArrowButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: MaokaiColors.canvas.withValues(alpha: 0.72),
      shape: CircleBorder(
        side: BorderSide(color: MaokaiColors.border.withValues(alpha: 0.8)),
      ),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Icon(icon, color: MaokaiColors.foreground, size: 26),
        ),
      ),
    ),
  );
}

class _MediaHero extends StatelessWidget {
  const _MediaHero({
    required this.api,
    required this.account,
    required this.item,
    required this.television,
    required this.autofocus,
    required this.resume,
    required this.onOpen,
    required this.onPlay,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final bool television;
  final bool autofocus;
  final bool resume;
  final VoidCallback onOpen;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final wide = bounds.maxWidth >= 650;
      final caption = item.type == 'Episode'
          ? [item.seriesName, episodeLabel(item)].nonNulls.join(' · ')
          : mediaCaption(item);
      final hasArt = EmbyApi.hasImage(item, 'Backdrop');
      final logo = EmbyApi.hasImage(item, 'Logo');
      final showPlayback = item.isPlayable;
      final runtime = item.runtimeTicks ?? 0;
      final progress = runtime > 0 && !item.userData.played
          ? (item.userData.positionTicks / runtime).clamp(0.0, 1.0).toDouble()
          : 0.0;
      final rating = item.communityRating;
      final rail = television ? TvRailScope.maybeOf(context) : null;
      final actionButtons = Wrap(
        spacing: 10,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            onPressed: showPlayback ? onPlay : onOpen,
            icon: Icon(
              showPlayback ? Icons.play_arrow_rounded : Icons.list_alt_rounded,
            ),
            autofocus: autofocus,
            label: Text(showPlayback ? (resume ? '继续播放' : '播放') : '查看详情'),
          ),
          if (showPlayback)
            OutlinedButton(onPressed: onOpen, child: const Text('影片详情')),
        ],
      );
      return DecoratedBox(
        decoration: BoxDecoration(
          color: MaokaiColors.panel,
          border: Border.all(
            color: MaokaiColors.border.withValues(alpha: 0.75),
          ),
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.28),
              blurRadius: 20,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(19),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                left: wide ? bounds.maxWidth * 0.2 : 0,
                child: EmbyArtwork(
                  api: api,
                  account: account,
                  item: item,
                  width: 1100,
                  type: hasArt ? 'Backdrop' : 'Primary',
                  alignment: Alignment.topCenter,
                  placeholder: const ColoredBox(color: MaokaiColors.panel),
                ),
              ),
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: wide
                          ? Alignment.centerLeft
                          : Alignment.bottomCenter,
                      end: wide ? Alignment.centerRight : Alignment.topCenter,
                      colors: const [
                        MaokaiColors.panel,
                        Color(0xF0141E25),
                        Color(0x70141E25),
                        Color(0x18141E25),
                      ],
                      stops: wide
                          ? const [0.0, 0.34, 0.62, 1.0]
                          : const [0.0, 0.38, 0.72, 1.0],
                    ),
                  ),
                ),
              ),
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 110,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [Color(0xB80C1318), Colors.transparent],
                      ),
                    ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.bottomLeft,
                child: Container(
                  width: wide ? bounds.maxWidth * 0.62 : bounds.maxWidth,
                  padding: EdgeInsets.fromLTRB(wide ? 32 : 18, 22, 22, 26),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (resume ||
                          caption.isNotEmpty ||
                          (rating != null && rating > 0)) ...[
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (resume)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: MaokaiColors.accent.withValues(
                                    alpha: 0.16,
                                  ),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: MaokaiColors.accent.withValues(
                                      alpha: 0.5,
                                    ),
                                  ),
                                ),
                                child: const Text(
                                  '正在观看',
                                  style: TextStyle(
                                    color: MaokaiColors.accent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            if (caption.isNotEmpty)
                              Text(
                                caption,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: MaokaiColors.accent,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            if (rating != null && rating > 0)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.star_rounded,
                                    size: 15,
                                    color: Color(0xFFF6C453),
                                  ),
                                  const SizedBox(width: 2),
                                  Text(
                                    rating.toStringAsFixed(1),
                                    style: const TextStyle(
                                      color: MaokaiColors.foreground,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (logo)
                        SizedBox(
                          height: wide ? 78 : 62,
                          width: wide ? 340 : 240,
                          child: Semantics(
                            label: item.seriesName ?? item.name,
                            child: EmbyArtwork(
                              api: api,
                              account: account,
                              item: item,
                              type: 'Logo',
                              width: 640,
                              fit: BoxFit.contain,
                              alignment: Alignment.bottomLeft,
                              placeholder: _HeroTitle(item: item, wide: wide),
                            ),
                          ),
                        )
                      else
                        _HeroTitle(item: item, wide: wide),
                      if (item.overview?.isNotEmpty == true) ...[
                        const SizedBox(height: 10),
                        Text(
                          item.overview!,
                          maxLines: wide ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: MaokaiColors.muted,
                            height: 1.45,
                          ),
                        ),
                      ],
                      const SizedBox(height: 18),
                      television
                          ? ControlRow(
                              leftTarget: rail?.activeNavFocus,
                              child: actionButtons,
                            )
                          : actionButtons,
                    ],
                  ),
                ),
              ),
              if (resume && progress > 0 && progress < 1)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: LinearProgressIndicator(
                    value: progress,
                    color: MaokaiColors.accent,
                    backgroundColor: MaokaiColors.canvas.withValues(
                      alpha: 0.65,
                    ),
                    minHeight: 3.5,
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _HeroTitle extends StatelessWidget {
  const _HeroTitle({required this.item, required this.wide});

  final EmbyItem item;
  final bool wide;

  @override
  Widget build(BuildContext context) => Text(
    item.type == 'Episode' ? item.seriesName ?? item.name : item.name,
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: Theme.of(context).textTheme.displaySmall
        ?.copyWith(fontSize: wide ? 41 : 32, height: 1.13),
  );
}
