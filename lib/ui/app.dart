import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../cloud/cloud_controller.dart';
import '../cloud/remote.dart';
import '../dlna/dlna_player_page.dart';
import '../dlna/receiver_settings.dart';
import '../dlna/renderer_service.dart';
import '../playback/playback_remote.dart';
import '../emby/emby.dart';
import '../updates/update_controller.dart';
import 'app_controller.dart';
import 'cloud_view.dart';
import 'dlna_view.dart';
import 'library_views.dart';
import 'media_detail.dart';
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
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    // Signs in to maokai-server and keeps the remote-control link open.
    ref.read(cloudControllerProvider);
    DlnaRendererService.instance.launcher = _playDlna;
    unawaited(
      DlnaReceiverSettings.instance.load(television: widget.television),
    );
    final updates = ref.read(updateControllerProvider);
    if (!updates.configured) return;
    void check() => unawaited(updates.check(automatic: true));
    check();
    _lifecycle = AppLifecycleListener(onResume: check);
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
          builder: (_) =>
              DlnaPlayerPage(media: media, television: widget.television),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final television = widget.television;
    return MaterialApp(
      navigatorKey: _navigator,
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
  });

  final AppController controller;
  final EmbyAccount account;
  final bool television;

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
  }

  @override
  void dispose() {
    if (RemotePlayback.instance.launcher == _playFromRemote) {
      RemotePlayback.instance.launcher = null;
    }
    super.dispose();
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

  Future<void> _openMedia(EmbyItem item) => _showDetails(context, item);

  Future<void> _showDetails(
    BuildContext navigatorContext,
    EmbyItem item, {
    VoidCallback? onChanged,
  }) async {
    await Navigator.of(navigatorContext).push<void>(
      MaterialPageRoute(
        builder: (_) => MediaDetailPage(
          controller: _controller,
          account: _account,
          item: item,
          television: _television,
          onChanged: () {
            _refreshActivity();
            onChanged?.call();
          },
        ),
      ),
    );
  }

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

  Future<void> _openLibrary(EmbyItem library) async {
    final api = _controller.api;
    var revision = 0;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => StatefulBuilder(
          builder: (context, setLibraryState) => Scaffold(
            appBar: AppBar(
              title: Text(library.name),
              actions: [
                IconButton(
                  tooltip: '刷新媒体库',
                  onPressed: () => setLibraryState(() => revision++),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            body: SafeArea(
              top: false,
              child: CatalogView(
                api: api,
                account: _account,
                television: _television,
                revision: revision,
                autofocus: _television,
                load: (offset, cancelToken) => api.items(
                  _account,
                  parentId: library.id,
                  includeTypes: switch (library.collectionType) {
                    'movies' => const ['Movie'],
                    'tvshows' => const ['Series'],
                    _ => const ['Movie', 'Series'],
                  },
                  startIndex: offset,
                  cancelToken: cancelToken,
                ),
                onOpen: (item) => _showDetails(
                  context,
                  item,
                  onChanged: () {
                    if (context.mounted) setLibraryState(() => revision++);
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _page(int index) => switch (index) {
    0 => HomeView(
      api: _controller.api,
      account: _account,
      television: _television,
      revision: _revision,
      onMedia: _openMedia,
      onPlay: _play,
      onLibrary: _openLibrary,
    ),
    1 => LibrariesView(
      api: _controller.api,
      account: _account,
      television: _television,
      onLibrary: _openLibrary,
    ),
    2 => SearchView(
      api: _controller.api,
      account: _account,
      television: _television,
      revision: _revision,
      onMedia: _openMedia,
    ),
    3 => CatalogView(
      title: '收藏',
      emptyTitle: '收藏列表为空',
      api: _controller.api,
      account: _account,
      television: _television,
      revision: _revision,
      autofocus: _television,
      load: (offset, cancelToken) => _controller.api.items(
        _account,
        isFavorite: true,
        startIndex: offset,
        cancelToken: cancelToken,
      ),
      onOpen: _openMedia,
    ),
    _ => SettingsView(
      controller: _controller,
      account: _account,
      television: _television,
      active: _section == index,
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
                    return FocusCard(
                      television: _television,
                      autofocus: _television && index == 0,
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
                            Text(
                              _account.route.proxy == null ? '直连' : 'HTTP 代理',
                              style: const TextStyle(
                                fontSize: 11,
                                color: MaokaiColors.muted,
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
