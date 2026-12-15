import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../cloud/cloud_controller.dart';
import '../cloud/remote.dart';
import '../cloud/remote_catalog.dart';
import '../dlna/dlna_player_page.dart';
import '../dlna/receiver_settings.dart';
import '../dlna/renderer_service.dart';
import '../playback/playback_remote.dart';
import '../emby/emby.dart';
import '../home_widget/continue_watching.dart';
import '../nearby/proxy_sharing.dart';
import '../network/global_proxy.dart';
import '../security/app_lock.dart';
import '../updates/update_controller.dart';
import 'app_controller.dart';
import 'app_lock_view.dart';
import 'cloud_view.dart';
import 'dlna_view.dart';
import 'favorites_view.dart';
import 'home_view.dart';
import 'library_views.dart';
import 'media_detail.dart';
import 'navigation.dart';
import 'search_view.dart';
import 'server_form.dart';
import 'settings_view.dart';
import 'theme.dart';
import 'update_view.dart';
import 'widgets.dart';
import 'watch_history_page.dart';

class MaokaiApp extends ConsumerStatefulWidget {
  const MaokaiApp({super.key, this.television = appFlavor == 'tv'});

  final bool television;

  @override
  ConsumerState<MaokaiApp> createState() => _MaokaiAppState();
}

class _MaokaiAppState extends ConsumerState<MaokaiApp> {
  AppLifecycleListener? _lifecycle;
  Timer? _updateTimer;
  VoidCallback? _restoreHighlights;
  final _navigator = GlobalKey<NavigatorState>();

  bool get _desktop => Platform.isMacOS || Platform.isWindows;

  @override
  void initState() {
    super.initState();
    if (widget.television) _restoreHighlights = useTelevisionFocusHighlights();
    // Created before the navigator, so the lock sees back presses first.
    final lock = ref.read(appLockProvider);
    final app = ref.read(appControllerProvider);
    startHomeWidget(app, lock);
    // Signs in to maokai-server and keeps the remote-control link open.
    final cloud = ref.read(cloudControllerProvider);
    globalProxy.startMonitoring(
      () =>
          app.account?.route.baseUri.resolve('System/Info/Public') ??
          cloud.api.endpoint('healthz'),
    );
    if (_desktop) unawaited(NearbyProxySharing.instance.start());
    DlnaRendererService.instance.launcher = _playDlna;
    unawaited(
      DlnaReceiverSettings.instance.load(television: widget.television),
    );
    final updates = ref.read(updateControllerProvider);
    void check() => unawaited(updates.check(automatic: true));
    _lifecycle = AppLifecycleListener(
      onResume: () {
        unawaited(globalProxy.checkNow());
        if (updates.configured) check();
      },
    );
    if (!updates.configured) return;
    check();
    _updateTimer = Timer.periodic(const Duration(minutes: 15), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        check();
      }
    });
  }

  @override
  void dispose() {
    if (DlnaRendererService.instance.launcher == _playDlna) {
      DlnaRendererService.instance.launcher = null;
    }
    _updateTimer?.cancel();
    _lifecycle?.dispose();
    globalProxy.stopMonitoring();
    if (_desktop) unawaited(NearbyProxySharing.instance.stop());
    _restoreHighlights?.call();
    super.dispose();
  }

  /// Opens what a DLNA controller cast to this device.
  Future<void> _playDlna(DlnaMedia media) async {
    final navigator = _navigator.currentState;
    if (navigator == null) return;
    // Only one player at a time: close an Emby title that is playing here.
    final playing = RemotePlayback.instance.active;
    if (playing is PlaybackRemote) await playing.stop();
    navigator.popUntil((route) => route.isFirst);
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => DlnaPlayerPage(
            openCast: ref.read(cloudControllerProvider).openCast,
            controller: ref.read(appControllerProvider),
            media: media,
            television: widget.television,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final lock = ref.watch(appLockProvider);
    final television = widget.television;
    return MaterialApp(
      navigatorKey: _navigator,
      // Above the navigator, so the lock covers every page and the player.
      builder: (context, child) =>
          AppLockGate(controller: lock, television: television, child: child!),
      title: 'Maokai',
      debugShowCheckedModeBanner: false,
      theme: maokaiTheme(television: television),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select):
            const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.gameButtonA):
            const ActivateIntent(),
      },
      home: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          if (controller.loading) {
            return const Scaffold(
              body: Center(
                child: CircularProgressIndicator(semanticsLabel: '读取账号'),
              ),
            );
          }
          if (controller.startupError != null) {
            return Scaffold(
              body: RetryMessage(
                error: controller.startupError,
                retry: controller.load,
              ),
            );
          }
          final account = controller.account;
          if (account == null) {
            return ServerFormPage(
              controller: controller,
              television: television,
              initial: true,
            );
          }
          return _LibraryShell(
            key: ValueKey(account.key),
            controller: controller,
            account: account,
            television: television,
            cloud: ref.read(cloudControllerProvider),
            lock: lock,
          );
        },
      ),
    );
  }
}

class _LibraryShell extends StatefulWidget {
  const _LibraryShell({
    super.key,
    required this.controller,
    required this.account,
    required this.television,
    required this.cloud,
    required this.lock,
  });

  final AppController controller;
  final EmbyAccount account;
  final bool television;
  final CloudController cloud;
  final AppLockController lock;

  @override
  State<_LibraryShell> createState() => _LibraryShellState();
}

class _LibraryShellState extends State<_LibraryShell> {
  static const _sections = [
    (label: '首页', icon: Icons.home_outlined, selected: Icons.home_rounded),
    (
      label: '媒体库',
      icon: Icons.video_library_outlined,
      selected: Icons.video_library_rounded,
    ),
    (label: '搜索', icon: Icons.search_outlined, selected: Icons.search_rounded),
    (
      label: '收藏',
      icon: Icons.bookmark_outline_rounded,
      selected: Icons.bookmark_rounded,
    ),
    (
      label: '设置',
      icon: Icons.settings_outlined,
      selected: Icons.settings_rounded,
    ),
  ];

  final _opened = <int>{0};
  final _storage = PageStorageBucket();
  late final _navNodes = [
    for (final section in _sections)
      FocusNode(debugLabel: '${section.label}导航'),
  ];
  final _railFocus = FocusScopeNode(debugLabel: '侧边导航栏');
  final _contentFocus = FocusScopeNode(debugLabel: '主内容区');
  RemoteCatalogHost? _catalog;
  int _section = 0;
  int _revision = 0;
  bool _launching = false;

  AppController get _controller => widget.controller;
  EmbyAccount get _account => widget.account;
  bool get _television => widget.television;

  @override
  void initState() {
    super.initState();
    RemotePlayback.instance.launcher = _playFromRemote;
    if (_television) {
      _catalog = RemoteCatalogHost(
        api: _controller.api,
        activeAccount: () {
          final active = _controller.account;
          return mounted && active?.key == _account.key ? active : null;
        },
        isLocked: () => widget.lock.loading || widget.lock.locked,
        open: _openFromRemoteCatalog,
      );
      widget.cloud.catalogHost = _catalog;
    }
    // Continues unfinished downloads and sends progress watched offline.
    unawaited(_controller.downloads.start());
    HomeWidgetLinks.instance.addListener(_openWidgetLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openWidgetLink());
  }

  @override
  void dispose() {
    if (RemotePlayback.instance.launcher == _playFromRemote) {
      RemotePlayback.instance.launcher = null;
    }
    if (_catalog != null && identical(widget.cloud.catalogHost, _catalog)) {
      widget.cloud.catalogHost = null;
    }
    HomeWidgetLinks.instance.removeListener(_openWidgetLink);
    for (final node in _navNodes) {
      node.dispose();
    }
    _railFocus.dispose();
    _contentFocus.dispose();
    super.dispose();
  }

  void _focusActiveNav() {
    if (!mounted) return;
    _navNodes[_section].requestFocus();
  }

  void _focusContent({bool preferPrevious = true}) {
    if (!mounted) return;
    if (preferPrevious) {
      final focused = _contentFocus.focusedChild;
      if (focused != null && focused.canRequestFocus) {
        focused.requestFocus();
        return;
      }
    }
    final current = FocusManager.instance.primaryFocus;
    if (current != null &&
        current.focusInDirection(TraversalDirection.right) &&
        _contentFocus.hasFocus) {
      return;
    }
    _contentFocus.requestFocus();
    if (!_contentFocus.nextFocus()) {
      final first = _contentFocus.traversalDescendants.firstOrNull;
      first?.requestFocus();
    }
  }

  void _handleTvBack() {
    if (!_television) return;
    if (!_railFocus.hasFocus) {
      _focusActiveNav();
      return;
    }
    if (_section != 0) {
      _select(0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _navNodes[0].requestFocus();
      });
      return;
    }
    unawaited(SystemNavigator.pop());
  }

  /// Opens a title tapped on the Android home-screen widget.
  void _openWidgetLink() {
    if (mounted) HomeWidgetLinks.instance.open(context, _scope);
  }

  /// Opens a title that another device of the Maokai account sent here.
  Future<void> _playFromRemote({
    required String serverId,
    required String itemId,
    Duration? position,
  }) async {
    final account = _account.serverId == serverId
        ? _account
        : _controller.accounts
              .where((entry) => entry.serverId == serverId)
              .firstOrNull;
    if (account == null) {
      throw const RemoteFailure('这台设备没有登录该 Emby 服务器。');
    }
    final EmbyItem item;
    try {
      item = await _controller.api.detail(account, itemId);
    } on EmbyException catch (error) {
      throw RemoteFailure('无法读取影片信息：${error.message}');
    }
    if (!item.isPlayable) throw const RemoteFailure('这个条目不能直接播放。');
    await _launchRemotePlayer(account, item, position: position);
  }

  Future<void> _openFromRemoteCatalog(
    EmbyAccount account,
    EmbyItem item, {
    required bool play,
    required VoidCallback checkReady,
  }) async {
    if (play) {
      await _launchRemotePlayer(account, item, checkReady: checkReady);
      return;
    }
    if (!mounted) throw const RemoteFailure('电视暂时无法打开详情。');
    checkReady();
    Navigator.of(context).popUntil((route) => route.isFirst);
    unawaited(openItem(context, _scope.withAccount(account), item));
  }

  Future<void> _launchRemotePlayer(
    EmbyAccount account,
    EmbyItem item, {
    Duration? position,
    VoidCallback? checkReady,
  }) async {
    var queue = const <EmbyItem>[];
    final seriesId = item.seriesId;
    if (seriesId != null) {
      try {
        queue = await _controller.api.episodes(account, seriesId);
      } on EmbyException {
        // Playback can continue when the next episodes are unavailable.
      }
    }
    if (!mounted) throw const RemoteFailure('这台设备暂时无法播放。');
    checkReady?.call();
    Navigator.of(context).popUntil((route) => route.isFirst);
    unawaited(
      openPlayer(
        context,
        controller: _controller,
        account: account,
        item: item,
        queue: queue,
        resume: position == null,
        startPosition: position,
      ).then((_) => _refreshActivity()),
    );
  }

  void _select(int index) {
    if (index == _section) return;
    setState(() {
      _opened.add(index);
      _section = index;
    });
  }

  void _refreshActivity() {
    if (mounted) setState(() => _revision++);
  }

  BrowseScope get _scope => BrowseScope(
    controller: _controller,
    account: _account,
    television: _television,
    onChanged: _refreshActivity,
  );

  Future<void> _play(EmbyItem item) async {
    if (_launching) return;
    _launching = true;
    final section = _section;
    try {
      var queue = const <EmbyItem>[];
      final seriesId = item.seriesId;
      if (seriesId != null) {
        try {
          queue = await _controller.api.episodes(_account, seriesId);
        } on EmbyException {
          // Playback can continue when the next episodes are unavailable.
        }
      }
      if (!mounted ||
          _section != section ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      await openPlayer(
        context,
        controller: _controller,
        account: _account,
        item: item,
        queue: queue,
        resume: !item.userData.played,
      );
      _refreshActivity();
    } finally {
      _launching = false;
    }
  }

  Future<void> _openLibrary(EmbyItem library) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => LibraryPage(scope: _scope, library: library),
    ),
  );

  bool get _desktopHeader =>
      !_television && MediaQuery.sizeOf(context).width >= 900;

  Widget _page(int index) => switch (index) {
    0 => HomeView(
      scope: _scope,
      revision: _revision,
      onPlay: _play,
      onLibrary: _openLibrary,
      desktopHeader: _desktopHeader,
    ),
    1 => LibrariesView(
      api: _controller.api,
      account: _account,
      television: _television,
      onLibrary: _openLibrary,
      scope: _scope,
    ),
    2 => SearchView(scope: _scope, revision: _revision),
    3 => FavoritesView(scope: _scope, revision: _revision),
    _ => SettingsView(
      controller: _controller,
      account: _account,
      television: _television,
      active: _section == index,
      navigationFocus: _television ? _navNodes[4] : null,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final wide = _television || _desktopHeader;
    Widget pages = PageStorage(
      bucket: _storage,
      child: IndexedStack(
        index: _section,
        children: [
          for (var index = 0; index < _sections.length; index++)
            ExcludeFocus(
              excluding: index != _section,
              child: TickerMode(
                enabled: index == _section,
                child: _opened.contains(index)
                    ? KeyedSubtree(
                        key: index == _sections.length - 1
                            ? null
                            : ValueKey(_controller.connectionVersion),
                        child: _page(index),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
        ],
      ),
    );
    if (_television) {
      pages = TvRailScope(
        activeNavFocus: _navNodes[_section],
        focusActiveNav: _focusActiveNav,
        child: FocusScope(node: _contentFocus, child: pages),
      );
    }
    if (_desktopHeader) {
      pages = Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: EdgeInsets.only(top: _section == 0 ? 0 : 76),
            child: pages,
          ),
          Positioned(left: 0, right: 0, top: 0, child: _desktopNavigation()),
        ],
      );
    }
    final scaffold = Scaffold(
      body: SafeArea(
        bottom: wide,
        child: Row(
          children: [
            if (_television) _navigation(),
            if (_television) const VerticalDivider(width: 1, thickness: 1),
            Expanded(
              child: Column(
                children: [
                  if (!_television) const UpdateEntry(noticeOnly: true),
                  Expanded(child: pages),
                ],
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: _television
          ? null
          : const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DlnaCastShortcut(floating: true),
                RemoteShortcut(floating: true),
              ],
            ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              backgroundColor: MaokaiColors.panel,
              selectedIndex: _section,
              onDestinationSelected: _select,
              labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
              destinations: [
                for (final section in _sections)
                  NavigationDestination(
                    icon: Icon(section.icon),
                    selectedIcon: Icon(section.selected),
                    label: section.label,
                  ),
              ],
            ),
    );
    if (!_television) return scaffold;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleTvBack();
      },
      child: scaffold,
    );
  }

  Widget _desktopNavigation() {
    final gutter = pageGutter(context, false);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 8),
      child: Row(
        children: [
          Expanded(
            child: FittedBox(
              alignment: Alignment.centerLeft,
              fit: BoxFit.scaleDown,
              child: BrowseBar(
                children: [
                  const Padding(
                    padding: EdgeInsets.only(left: 6, right: 8),
                    child: Icon(
                      Icons.play_circle_fill_rounded,
                      color: MaokaiColors.accent,
                      size: 26,
                    ),
                  ),
                  for (final (i, section) in _sections.indexed)
                    TextButton.icon(
                      onPressed: () => _select(i),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(80, 42),
                        foregroundColor: _section == i
                            ? MaokaiColors.accent
                            : MaokaiColors.foreground,
                        backgroundColor: _section == i
                            ? const Color(0x26B4FCE2)
                            : null,
                      ),
                      icon: Icon(section.icon, size: 18),
                      label: Text(section.label),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 16),
          BrowseBar(
            children: [
              TextButton.icon(
                icon: const Icon(Icons.history_rounded, size: 20),
                label: const Text('观看历史'),
                onPressed: () => openWatchHistory(context, _scope),
              ),
              if (_section == 0)
                IconButton(
                  tooltip: '刷新首页',
                  onPressed: _refreshActivity,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
              const SizedBox(height: 20, child: VerticalDivider(width: 14)),
              ListenableBuilder(
                listenable: globalProxy,
                builder: (context, _) {
                  final route = globalProxy.active != null
                      ? '全局代理'
                      : _account.route.proxy == null
                      ? '直连'
                      : 'HTTP 代理';
                  return Tooltip(
                    message:
                        '${_account.userName} · ${_account.serverName} · $route',
                    child: TextButton(
                      onPressed: () => _select(4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircleAvatar(
                            radius: 13,
                            backgroundColor: MaokaiColors.raised,
                            child: Text(
                              _account.userName.characters.firstOrNull
                                      ?.toUpperCase() ??
                                  'E',
                            ),
                          ),
                          const SizedBox(width: 8),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 110),
                            child: Text(
                              _account.serverName,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                              style: const TextStyle(
                                color: MaokaiColors.foreground,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _navigation() => SizedBox(
    width: 182,
    child: ColoredBox(
      color: MaokaiColors.panel,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 23, 14, 20),
        child: FocusScope(
          node: _railFocus,
          child: FocusTraversalGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: MaokaiMark(),
                ),
                const SizedBox(height: 29),
                Expanded(
                  child: ListView.separated(
                    padding: EdgeInsets.zero,
                    itemCount: _sections.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final section = _sections[index];
                      final selected = index == _section;
                      Widget destination = FocusCard(
                        television: _television,
                        autofocus: _television && index == 0,
                        scaleOnFocus: false,
                        focusNode: _navNodes[index],
                        onTap: () => _select(index),
                        radius: 11,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 46),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: selected
                                ? MaokaiColors.raised
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Row(
                            children: [
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                width: 3.5,
                                height: selected ? 20 : 0,
                                margin: const EdgeInsets.only(right: 8),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? MaokaiColors.accent
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                              Icon(
                                selected ? section.selected : section.icon,
                                color: selected
                                    ? MaokaiColors.accent
                                    : MaokaiColors.muted,
                                size: 22,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  section.label,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: selected
                                        ? MaokaiColors.foreground
                                        : MaokaiColors.muted,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                      if (_television) {
                        destination = Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onKeyEvent: (_, event) {
                            if (event is KeyUpEvent) {
                              return KeyEventResult.ignored;
                            }
                            if (event.logicalKey ==
                                LogicalKeyboardKey.arrowRight) {
                              if (index != _section) {
                                _select(index);
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  if (mounted) {
                                    _focusContent(preferPrevious: false);
                                  }
                                });
                              } else {
                                _focusContent();
                              }
                              return KeyEventResult.handled;
                            }
                            if (index == 0 &&
                                event.logicalKey ==
                                    LogicalKeyboardKey.arrowUp) {
                              return KeyEventResult.handled;
                            }
                            return KeyEventResult.ignored;
                          },
                          child: destination,
                        );
                      }
                      return destination;
                    },
                  ),
                ),

                const UpdateEntry(noticeOnly: true),
                const Divider(),
                const SizedBox(height: 8),
                Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: (_, event) {
                    if (!_television || event is KeyUpEvent) {
                      return KeyEventResult.ignored;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                      _focusContent();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: FocusCard(
                    television: _television,
                    scaleOnFocus: false,
                    onTap: () => _select(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 7,
                      ),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 16,
                            backgroundColor: MaokaiColors.raised,
                            child: Text(
                              _account.userName.characters.firstOrNull
                                      ?.toUpperCase() ??
                                  'E',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _account.userName,
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                ),
                                ListenableBuilder(
                                  listenable: globalProxy,
                                  builder: (context, _) => Text(
                                    globalProxy.active != null
                                        ? '全局代理'
                                        : _account.route.proxy == null
                                        ? '直连'
                                        : 'HTTP 代理',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: MaokaiColors.muted,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
