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
  final _settingsFocus = FocusNode(debugLabel: '设置导航');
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
    _settingsFocus.dispose();
    super.dispose();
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

  Widget _page(int index) => switch (index) {
    0 => HomeView(
      scope: _scope,
      revision: _revision,
      onPlay: _play,
      onLibrary: _openLibrary,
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
      navigationFocus: _television ? _settingsFocus : null,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final wide = _television || MediaQuery.sizeOf(context).width >= 900;
    final pages = PageStorage(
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
    return Scaffold(
      body: SafeArea(
        bottom: wide,
        child: Row(
          children: [
            if (wide) _navigation(),
            if (wide) const VerticalDivider(width: 1, thickness: 1),
            Expanded(
              child: Column(
                children: [
                  if (!wide) const UpdateEntry(noticeOnly: true),
                  Expanded(child: pages),
                ],
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: wide || _television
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
  }

  Widget _navigation() => SizedBox(
    width: _television ? 169 : 207,
    child: ColoredBox(
      color: MaokaiColors.panel,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          _television ? 14 : 19,
          23,
          _television ? 14 : 19,
          20,
        ),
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
                  separatorBuilder: (_, _) => const SizedBox(height: 5),
                  itemBuilder: (context, index) {
                    final section = _sections[index];
                    final selected = index == _section;
                    final destination = FocusCard(
                      television: _television,
                      autofocus: _television && index == 0,
                      focusNode: _television && index == _sections.length - 1
                          ? _settingsFocus
                          : null,
                      onTap: () => _select(index),
                      radius: 11,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 46),
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        color: selected
                            ? MaokaiColors.raised
                            : Colors.transparent,
                        child: Row(
                          children: [
                            Icon(
                              selected ? section.selected : section.icon,
                              color: selected
                                  ? MaokaiColors.accent
                                  : MaokaiColors.muted,
                              size: 22,
                            ),
                            const SizedBox(width: 11),
                            Text(
                              section.label,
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
                          ],
                        ),
                      ),
                    );
                    return _television && index == 0
                        ? Shortcuts(
                            shortcuts: const {
                              SingleActivator(LogicalKeyboardKey.arrowUp):
                                  DoNothingAndStopPropagationIntent(),
                            },
                            child: destination,
                          )
                        : destination;
                  },
                ),
              ),
              if (!_television) const DlnaCastShortcut(),
              if (!_television) const RemoteShortcut(),
              const UpdateEntry(noticeOnly: true),
              const Divider(),
              const SizedBox(height: 8),
              FocusCard(
                television: _television,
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
            ],
          ),
        ),
      ),
    ),
  );
}
