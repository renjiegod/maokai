import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'browse_controls.dart';
import 'client_preferences.dart';
import 'downloads_view.dart';
import 'home_libraries.dart';
import 'library_admin.dart';
import 'library_display.dart';
import 'library_preferences.dart';
import 'media_widgets.dart';
import 'navigation.dart';
import 'nearby_videos_view.dart';
import 'network_storage_view.dart';
import 'play_queue.dart';
import 'playlists_view.dart';
import 'theme.dart';
import 'widgets.dart';

typedef MediaSelection = Future<void> Function(EmbyItem item);

IconData _libraryIcon(String? collectionType) => switch (collectionType) {
  'movies' => Icons.movie_outlined,
  'tvshows' => Icons.tv_rounded,
  'boxsets' => Icons.collections_bookmark_outlined,
  'music' => Icons.music_note_rounded,
  'musicvideos' => Icons.music_video_outlined,
  'homevideos' => Icons.video_collection_outlined,
  'photos' => Icons.photo_library_outlined,
  'books' || 'audiobooks' => Icons.menu_book_outlined,
  _ => Icons.video_library_outlined,
};

List<Color> _libraryGradient(String? collectionType) => switch (collectionType) {
  'movies' => const [Color(0xFF1B303A), Color(0xFF121C23)],
  'tvshows' => const [Color(0xFF1E2A3F), Color(0xFF131B25)],
  'boxsets' => const [Color(0xFF2D2834), Color(0xFF151C24)],
  'music' || 'musicvideos' => const [Color(0xFF2B2337), Color(0xFF141B23)],
  'homevideos' => const [Color(0xFF18312B), Color(0xFF121C22)],
  'photos' => const [Color(0xFF213136), Color(0xFF131D24)],
  _ => const [Color(0xFF1A2831), Color(0xFF131D24)],
};

class LibraryStrip extends StatelessWidget {
  const LibraryStrip({
    super.key,
    required this.libraries,
    required this.television,
    required this.onOpen,
    this.api,
    this.account,
    this.showHeading = true,
    this.autofocus = false,
    this.onMenu,
    this.hidden = const {},
  });

  final List<EmbyItem> libraries;
  final EmbyApi? api;
  final EmbyAccount? account;
  final bool television;
  final MediaSelection onOpen;
  final bool showHeading;
  final bool autofocus;

  /// Long-press, right-click or menu key on a library.
  final MediaSelection? onMenu;

  /// IDs of libraries hidden from the home page, marked as such.
  final Set<String> hidden;

  @override
  Widget build(BuildContext context) {
    final rail = television ? TvRailScope.maybeOf(context) : null;
    return FocusTraversalGroup(
      policy: television ? LineTraversalPolicy() : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showHeading) ...[
            ShelfHeader(title: '媒体库', television: television),
            const SizedBox(height: 10),
          ],
          LayoutBuilder(
            builder: (context, bounds) {
              final spacing = television ? 12.0 : 10.0;
              final maxWidth = bounds.maxWidth;
              final columns = maxWidth >= 1120
                  ? 5
                  : maxWidth >= 820
                  ? 4
                  : maxWidth >= 520
                  ? 3
                  : 2;
              final cardWidth = ((maxWidth - (columns - 1) * spacing) / columns)
                  .clamp(120.0, 320.0);
              final cardHeight = television ? 116.0 : 98.0;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final (index, library) in libraries.indexed)
                    _buildLibraryTile(
                      library: library,
                      width: cardWidth,
                      height: cardHeight,
                      autofocus: autofocus && index == 0,
                      leftEdge: index % columns == 0,
                      rail: rail,
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildLibraryTile({
    required EmbyItem library,
    required double width,
    required double height,
    required bool autofocus,
    required bool leftEdge,
    required TvRailScope? rail,
  }) {
    final icon = _libraryIcon(library.collectionType);
    final colors = _libraryGradient(library.collectionType);
    final hasPrimary = EmbyApi.hasImage(library, 'Primary');
    final hasBackdrop = EmbyApi.hasImage(library, 'Backdrop');
    final showArt = api != null && account != null && (hasPrimary || hasBackdrop);
    final isHidden = hidden.contains(library.id);
    Widget card = SizedBox(
      width: width,
      height: height,
      child: FocusCard(
        key: ValueKey(library.id),
        label: library.name,
        television: television,
        autofocus: autofocus,
        radius: 14,
        onTap: () => onOpen(library),
        onMenu: onMenu == null ? null : () => onMenu!(library),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors,
            ),
            border: Border.all(
              color: MaokaiColors.border.withValues(alpha: 0.55),
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(11),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (showArt)
                  EmbyArtwork(
                    api: api!,
                    account: account!,
                    item: library,
                    type: hasPrimary ? 'Primary' : 'Backdrop',
                    width: 480,
                    placeholder: const SizedBox.shrink(),
                  )
                else
                  Positioned(
                    right: -8,
                    top: -8,
                    child: Icon(
                      icon,
                      size: television ? 74 : 64,
                      color: MaokaiColors.accent.withValues(alpha: 0.12),
                    ),
                  ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: showArt
                            ? const [
                                Color(0x180C1318),
                                Color(0x660C1318),
                                Color(0xEB0C1318),
                              ]
                            : const [
                                Colors.transparent,
                                Color(0x550C1318),
                              ],
                        stops: showArt ? const [0.0, 0.45, 1.0] : const [0.2, 1.0],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 12,
                  right: 10,
                  bottom: 11,
                  child: Row(
                    children: [
                      Icon(
                        icon,
                        color: isHidden
                            ? MaokaiColors.muted
                            : MaokaiColors.accent,
                        size: television ? 21 : 19,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          library.name,
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: television ? 16 : 15,
                            fontWeight: FontWeight.w600,
                            color: isHidden
                                ? MaokaiColors.muted
                                : MaokaiColors.foreground,
                          ),
                        ),
                      ),
                      if (isHidden) ...[
                        const SizedBox(width: 6),
                        const Icon(
                          Icons.visibility_off_outlined,
                          color: MaokaiColors.muted,
                          size: 14,
                          semanticLabel: '首页已隐藏',
                        ),
                      ],
                      const SizedBox(width: 5),
                      const Icon(
                        Icons.arrow_forward_ios_rounded,
                        color: MaokaiColors.muted,
                        size: 11,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (television && leftEdge && rail != null) {
      card = Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) {
          if (event is KeyUpEvent) return KeyEventResult.ignored;
          if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
            rail.focusActiveNav();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: card,
      );
    }
    return card;
  }
}

class LibrariesView extends StatefulWidget {
  const LibrariesView({
    super.key,
    required this.api,
    required this.account,
    required this.television,
    required this.onLibrary,
    this.scope,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final MediaSelection onLibrary;

  /// Shows the 播放列表 entry, which needs the player.
  final BrowseScope? scope;

  @override
  State<LibrariesView> createState() => _LibrariesViewState();
}

class _LibrariesViewState extends State<LibrariesView> {
  late Future<List<EmbyItem>> _libraries;
  CancelToken? _request;
  Set<String> _hidden = const {};
  late final _homeLibraries =
      widget.scope?.controller.preferences.homeLibraryChanges;

  @override
  void initState() {
    super.initState();
    _load();
    _homeLibraries?.addListener(_reload);
  }

  void _load() {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    _libraries = _arrange(
      widget.api.views(widget.account, cancelToken: request),
    );
  }

  /// Libraries in the home page's order. Ones hidden there stay listed
  /// here, marked, so they can still be opened.
  Future<List<EmbyItem>> _arrange(Future<List<EmbyItem>> views) async {
    final libraries = await views;
    final preferences = widget.scope?.controller.preferences;
    if (preferences == null) return libraries;
    final arrangement = await preferences
        .homeLibraries(widget.account)
        .catchError((Object _) => const HomeLibraries());
    _hidden = arrangement.hidden;
    return arrangement.arrange(libraries);
  }

  void _reload() => setState(_load);

  @override
  void dispose() {
    _homeLibraries?.removeListener(_reload);
    _request?.cancel();
    super.dispose();
  }

  Widget _shortcutsSection(TvRailScope? rail) {
    final entries = <Widget>[
      DownloadsEntry(account: widget.account, television: widget.television),
      NetworkStorageEntry(
        account: widget.account,
        television: widget.television,
      ),
      if (widget.scope case final scope?) ...[
        NearbyVideosEntry(
          controller: scope.controller,
          television: widget.television,
        ),
        PlaylistsEntry(scope: scope),
      ],
    ];
    return FocusTraversalGroup(
      policy: widget.television ? LineTraversalPolicy() : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShelfHeader(title: '快捷入口', television: widget.television),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, bounds) {
              final spacing = widget.television ? 12.0 : 10.0;
              final maxWidth = bounds.maxWidth;
              final columns = maxWidth >= 1060 && entries.length >= 4
                  ? 4
                  : maxWidth >= 520
                  ? 2
                  : 1;
              final itemWidth = (maxWidth - (columns - 1) * spacing) / columns;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final (index, entry) in entries.indexed)
                    _wrapLeftEdge(
                      child: SizedBox(width: itemWidth, child: entry),
                      leftEdge: index % columns == 0,
                      rail: rail,
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _wrapLeftEdge({
    required Widget child,
    required bool leftEdge,
    required TvRailScope? rail,
  }) {
    if (!widget.television || !leftEdge || rail == null) return child;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (event is KeyUpEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          rail.focusActiveNav();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, widget.television);
    final rail = widget.television ? TvRailScope.maybeOf(context) : null;
    final scope = widget.scope;
    final headingActions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (scope != null)
          IconButton(
            tooltip: '管理首页媒体库',
            onPressed: () => unawaited(
              openHomeLibraries(
                context,
                controller: scope.controller,
                account: widget.account,
                television: widget.television,
              ),
            ),
            icon: const Icon(Icons.tune_rounded),
          ),
        IconButton(
          tooltip: '刷新媒体库',
          onPressed: _reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    );
    return ListView(
      key: const PageStorageKey('libraries-scroll'),
      padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 34),
      children: [
        PageHeading(
          title: '媒体库',
          subtitle: widget.account.serverName,
          action: widget.television
              ? FocusTraversalGroup(
                  policy: LineTraversalPolicy(startOfLine: true),
                  child: ControlRow(
                    leftTarget: rail?.activeNavFocus,
                    child: headingActions,
                  ),
                )
              : headingActions,
        ),
        const SizedBox(height: 22),
        // Downloads and network shares need no Emby library, so they stay
        // reachable when the libraries fail to load.
        _shortcutsSection(rail),
        const SizedBox(height: 26),
        ShelfHeader(
          title: '我的媒体库',
          subtitle: _hidden.isNotEmpty ? '含首页已隐藏的媒体库' : null,
          television: widget.television,
        ),
        const SizedBox(height: 10),
        FutureBuilder<List<EmbyItem>>(
          future: _libraries,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return RetryMessage(error: snapshot.error, retry: _reload);
            }
            if (!snapshot.hasData) {
              return const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final libraries = snapshot.data!;
            if (libraries.isEmpty) {
              return const PageMessage(
                icon: Icons.video_library_outlined,
                title: '没有可访问的媒体库',
                description: '在 Emby 中检查此账号的媒体库权限。',
              );
            }
            final administrators = scope?.controller.administrators;
            Widget strip() => LibraryStrip(
              libraries: libraries,
              api: widget.api,
              account: widget.account,
              television: widget.television,
              onOpen: widget.onLibrary,
              showHeading: false,
              autofocus: widget.television,
              hidden: _hidden,
              onMenu: scope != null &&
                      administrators != null &&
                      administrators.allows(widget.account)
                  ? (library) => showLibraryAdminMenu(context, scope, library)
                  : null,
            );
            if (administrators == null) return strip();
            return ListenableBuilder(
              listenable: administrators,
              builder: (context, _) => strip(),
            );
          },
        ),
      ],
    );
  }
}

class CatalogView extends StatefulWidget {
  const CatalogView({
    super.key,
    required this.api,
    required this.account,
    required this.television,
    required this.revision,
    required this.load,
    required this.onOpen,
    this.title,
    this.emptyTitle = '这里还没有电影或剧集',
    this.autofocus = false,
    this.header,
    this.onTotal,
    this.onMenu,
    this.queryKey,
    this.display,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final int revision;
  final Future<EmbyPage> Function(int offset, CancelToken cancelToken) load;

  /// Grid or list, card size and artwork. Null shows the standard posters.
  final LibraryDisplay? display;

  /// Shown above the grid, e.g. sort and filter controls.
  final Widget? header;

  /// Receives the server's item count after each load.
  final ValueChanged<int?>? onTotal;

  /// Secondary actions for one card.
  final void Function(EmbyItem item)? onMenu;

  /// A new value starts the list over from the top, e.g. after re-sorting.
  final Object? queryKey;
  final MediaSelection onOpen;
  final String? title;
  final String emptyTitle;
  final bool autofocus;

  @override
  State<CatalogView> createState() => _CatalogViewState();
}

class _CatalogViewState extends State<CatalogView> {
  static const _pageSize = 40;
  final _scroll = ScrollController();
  final _items = <EmbyItem>[];
  bool _busy = false;
  bool _hasMore = true;
  int _offset = 0;
  CancelToken? _request;
  Object? _error;
  bool _refreshFailed = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_considerNext);
    unawaited(_page());
  }

  @override
  void didUpdateWidget(covariant CatalogView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.queryKey != oldWidget.queryKey) {
      _request?.cancel();
      _items.clear();
      _offset = 0;
      _hasMore = true;
      _busy = false;
      _error = null;
      if (_scroll.hasClients) _scroll.jumpTo(0);
      unawaited(_page());
    } else if (widget.revision != oldWidget.revision) {
      _reload();
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _considerNext() {
    if (_error == null &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 300) {
      unawaited(_page());
    }
  }

  void _reload() {
    unawaited(_page(refresh: true));
  }

  Future<void> _retry() => _page(refresh: _refreshFailed);

  Future<void> _page({bool refresh = false}) async {
    if (!refresh && (_busy || !_hasMore)) return;
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    setState(() {
      _busy = true;
      _error = null;
    });
    var offset = refresh ? 0 : _offset;
    final target = refresh ? math.max(_offset, _pageSize) : _offset + _pageSize;
    final received = <EmbyItem>[];
    var hasMore = false;
    try {
      int? total;
      do {
        final page = await widget.load(offset, request);
        if (!mounted || request != _request) return;
        final result = page.items;
        received.addAll(result);
        offset += result.length;
        total = page.total;
        hasMore =
            result.length >= _pageSize && (total == null || offset < total);
      } while (hasMore && offset < target);
      widget.onTotal?.call(total);
      setState(() {
        if (refresh) _items.clear();
        final seen = _items.map((item) => item.id).toSet();
        _items.addAll(received.where((item) => seen.add(item.id)));
        _offset = offset;
        _hasMore = hasMore;
      });
    } catch (error, stack) {
      if (mounted && request == _request) {
        final failure = recordFailure(error, stack, operation: '载入媒体列表');
        setState(() {
          _error = failure;
          _refreshFailed = refresh;
        });
      }
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, widget.television);
    return LayoutBuilder(
      builder: (context, bounds) {
        final target = widget.television ? 158 : 151;
        final width = bounds.maxWidth - gutter * 2;
        final columns = (width / target).floor().clamp(width >= 252 ? 2 : 1, 8);
        final cardWidth = (width - (columns - 1) * 12) / columns;
        final layout = switch (widget.display) {
          final display? => CatalogLayout.of(
            context,
            display,
            width: width,
            television: widget.television,
          ),
          null => null,
        };
        return CustomScrollView(
          controller: _scroll,
          scrollCacheExtent: ScrollCacheExtent.pixels(
            widget.television ? 240 : 380,
          ),
          slivers: [
            if (widget.title != null)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 17),
                sliver: SliverToBoxAdapter(
                  child: PageHeading(
                    title: widget.title!,
                    action: IconButton(
                      tooltip: '刷新',
                      onPressed: _reload,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ),
                ),
              ),
            if (widget.header case final Widget header)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  gutter,
                  widget.title == null ? 14 : 0,
                  gutter,
                  12,
                ),
                sliver: SliverToBoxAdapter(child: header),
              ),
            if (_items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _busy
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                    ? RetryMessage(error: _error, retry: _retry)
                    : PageMessage(
                        icon: Icons.video_library_outlined,
                        title: widget.emptyTitle,
                      ),
              )
            else ...[
              SliverPadding(
                padding: EdgeInsets.fromLTRB(gutter, 1, gutter, 20),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: layout?.columns ?? columns,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: layout?.spacing ?? 12,
                    mainAxisExtent:
                        layout?.extent ??
                        mediaCardExtent(
                          context,
                          cardWidth,
                          television: widget.television,
                        ),
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final item = _items[index];
                      if (layout != null) {
                        return layout.card(
                          api: widget.api,
                          account: widget.account,
                          item: item,
                          autofocus: index == 0 && widget.autofocus,
                          onTap: () => widget.onOpen(item),
                          onMenu: widget.onMenu == null
                              ? null
                              : () => widget.onMenu!(item),
                        );
                      }
                      return MediaCard(
                        key: ValueKey(item.id),
                        api: widget.api,
                        account: widget.account,
                        item: item,
                        autofocus: index == 0 && widget.autofocus,
                        television: widget.television,
                        onTap: () => widget.onOpen(item),
                        onMenu: widget.onMenu == null
                            ? null
                            : () => widget.onMenu!(item),
                      );
                    },
                    childCount: _items.length,
                    findChildIndexCallback: (key) {
                      if (key is! ValueKey<String>) return null;
                      final index = _items.indexWhere(
                        (item) => item.id == key.value,
                      );
                      return index < 0 ? null : index;
                    },
                  ),
                ),
              ),
              if (_hasMore || _error != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 23),
                    child: Center(
                      child: _busy
                          ? const CircularProgressIndicator()
                          : _error != null
                          ? RetryMessage(
                              error: _error,
                              retry: _retry,
                              autofocus: false,
                            )
                          : OutlinedButton(
                              onPressed: _page,
                              child: const Text('加载更多'),
                            ),
                    ),
                  ),
                ),
            ],
          ],
        );
      },
    );
  }
}

/// A titled, sortable grid of the items matching a query, e.g. a genre or a
/// folder. Folders also offer 跳转到 for the folders above them.
class ItemBrowserPage extends StatefulWidget {
  const ItemBrowserPage({
    super.key,
    required this.scope,
    required this.title,
    required this.query,
  });

  final BrowseScope scope;
  final String title;
  final EmbyQuery query;

  @override
  State<ItemBrowserPage> createState() => _ItemBrowserPageState();
}

class _ItemBrowserPageState extends State<ItemBrowserPage> {
  int _revision = 0;

  bool get _folder => !widget.query.recursive && widget.query.parentId != null;

  BrowseScope get _scope => widget.scope.withChanged(() {
    if (mounted) setState(() => _revision++);
  });

  Future<void> _jump() async {
    final folderId = widget.query.parentId;
    if (folderId == null) return;
    final List<EmbyItem> path;
    try {
      path = await _scope.api.ancestors(_scope.account, folderId);
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '读取上级目录');
      if (mounted) showFailure(context, failure);
      return;
    }
    if (!mounted) return;
    final target = await showDialog<EmbyItem>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('跳转到'),
        children: [
          if (path.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text('已经是最上层目录。'),
            ),
          for (final (depth, folder) in path.indexed)
            DialogOption(
              autofocus: depth == 0,
              onPressed: () => Navigator.pop(context, folder),
              child: Padding(
                padding: EdgeInsets.only(left: depth * 14.0),
                child: Row(
                  children: [
                    Icon(
                      depth == 0
                          ? Icons.video_library_outlined
                          : Icons.folder_outlined,
                      size: 19,
                      color: MaokaiColors.accent,
                    ),
                    const SizedBox(width: 10),
                    Flexible(child: Text(folder.name)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (target != null && mounted) await openItem(context, _scope, target);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      actions: [
        if (_folder)
          IconButton(
            tooltip: '跳转到',
            onPressed: _jump,
            icon: const Icon(Icons.account_tree_outlined),
          ),
        IconButton(
          tooltip: '刷新',
          onPressed: () => setState(() => _revision++),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: QueryCatalog(
        api: _scope.api,
        account: _scope.account,
        television: _scope.television,
        query: widget.query,
        revision: _revision,
        sorts: _folder ? folderSorts : catalogSorts,
        filterable: !_folder,
        autofocus: _scope.television,
        emptyTitle: _folder ? '这个文件夹是空的' : '这里还没有电影或剧集',
        onOpen: (item) => openItem(context, _scope, item),
        onRandomPlay: (query) => playRandom(context, _scope, query),
      ),
    ),
  );
}

enum LibraryTab {
  all('全部'),
  resumable('继续播放'),
  favorites('收藏'),
  collections('合集'),
  genres('类型'),
  people('演员'),
  folders('文件夹');

  const LibraryTab(this.label);

  final String label;
}

/// One Emby library: its titles by category, genres, actors and folders,
/// with a remembered sort order and 随机抽卡.
class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.scope,
    required this.library,
    this.initialSort,
  });

  final BrowseScope scope;
  final EmbyItem library;

  /// Opens sorted this way instead of the remembered order, e.g. 加入时间
  /// from a 最近添加 row.
  final SortChoice? initialSort;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  int _revision = 0;
  LibraryTab? _tab;
  List<String> _sortBy = nameSort.fields;
  bool _descending = false;
  LibraryDisplay _display = const LibraryDisplay();
  late final Future<void> _restored = Future.wait([
    _restore(),
    _restoreDisplay(),
  ]);

  EmbyItem get _library => widget.library;

  BrowseScope get _scope => widget.scope.withChanged(() {
    if (mounted) setState(() => _revision++);
  });

  String? get _kind => _library.collectionType;

  bool get _video =>
      const {'movies', 'tvshows', 'boxsets', 'mixed', null}.contains(_kind);

  /// Whether 随机播放 can find videos here, e.g. not in music.
  bool get _hasVideos =>
      !const {'music', 'photos', 'books', 'audiobooks'}.contains(_kind);

  Future<void> _randomPlay(EmbyQuery query) =>
      playRandom(context, _scope, query);

  List<LibraryTab> get _tabs => switch (_kind) {
    'movies' => LibraryTab.values,
    'tvshows' =>
      LibraryTab.values.where((tab) => tab != LibraryTab.collections).toList(),
    'boxsets' => const [LibraryTab.all, LibraryTab.favorites],
    'mixed' || null => const [
      LibraryTab.all,
      LibraryTab.resumable,
      LibraryTab.favorites,
      LibraryTab.genres,
      LibraryTab.folders,
    ],
    _ => const [LibraryTab.folders],
  };

  LibraryTab get _selected {
    final tab = _tab;
    if (tab != null && _tabs.contains(tab)) return tab;
    return _video ? _tabs.first : LibraryTab.folders;
  }

  List<String> get _types => switch (_kind) {
    'movies' => const ['Movie'],
    'tvshows' => const ['Series'],
    'boxsets' => const ['BoxSet'],
    _ => const ['Movie', 'Series'],
  };

  Future<void> _restore() async {
    final initial = widget.initialSort;
    if (initial != null) {
      _sortBy = initial.fields;
      _descending = initial.descendingFirst;
    }
    try {
      final saved = await widget.scope.controller.preferences.libraryView(
        widget.scope.account,
        _library.id,
      );
      if (saved == null || !mounted) return;
      _tab = LibraryTab.values
          .where((tab) => tab.name == saved.tab)
          .firstOrNull;
      if (initial == null) {
        _sortBy = saved.sortBy.split(',');
        _descending = saved.descending;
      }
    } catch (error, stack) {
      // The library still opens with the default order.
      recordFailure(error, stack, operation: '读取媒体库排序');
    }
  }

  void _remember() {
    unawaited(
      widget.scope.controller.preferences
          .saveLibraryView(
            widget.scope.account,
            _library.id,
            LibraryView(
              sortBy: _sortBy.join(','),
              descending: _descending,
              tab: _selected.name,
            ),
          )
          .catchError((Object error, StackTrace stack) {
            recordFailure(error, stack, operation: '保存媒体库排序');
          }),
    );
  }

  Future<void> _restoreDisplay() async {
    try {
      _display = await widget.scope.controller.preferences.libraryDisplay(
        widget.scope.account,
        _library.id,
      );
    } catch (error, stack) {
      // The library still opens with the standard posters.
      recordFailure(error, stack, operation: '读取媒体库显示方式');
    }
  }

  void _setDisplay(LibraryDisplay display) {
    setState(() => _display = display);
    unawaited(
      widget.scope.controller.preferences
          .saveLibraryDisplay(widget.scope.account, _library.id, display)
          .catchError((Object error, StackTrace stack) {
            recordFailure(error, stack, operation: '保存媒体库显示方式');
          }),
    );
  }

  List<Widget> get _displayControls => [
    LibraryDisplayButton(
      display: _display,
      television: _scope.television,
      onChanged: _setDisplay,
    ),
  ];

  void _select(LibraryTab tab) {
    if (tab == _selected) return;
    setState(() => _tab = tab);
    _remember();
  }

  EmbyQuery _query(LibraryTab tab) {
    final base = EmbyQuery(
      parentId: _library.id,
      includeTypes: _types,
      sortBy: _sortBy,
      descending: _descending,
    );
    return switch (tab) {
      LibraryTab.resumable => base.copyWith(
        includeTypes: switch (_kind) {
          'movies' => const ['Movie'],
          'tvshows' => const ['Episode'],
          _ => const ['Movie', 'Episode'],
        },
        filters: const {'IsResumable'},
      ),
      LibraryTab.favorites => base.copyWith(
        sortBy: addedSort.fields,
        descending: true,
        includeTypes: _kind == 'tvshows' ? const ['Series', 'Episode'] : null,
        filters: const {'IsFavorite'},
      ),
      LibraryTab.collections => base.copyWith(includeTypes: const ['BoxSet']),
      _ => base,
    };
  }

  Future<void> _gacha() => showGacha(
    context,
    scope: _scope,
    query: EmbyQuery(parentId: _library.id, includeTypes: _types),
  );

  Widget _tabBar() => Container(
    height: 54,
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(color: MaokaiColors.border.withValues(alpha: 0.45)),
      ),
    ),
    child: FocusTraversalGroup(
      policy: _scope.television ? LineTraversalPolicy() : null,
      child: ControlRow(
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(
            horizontal: pageGutter(context, _scope.television),
            vertical: 7,
          ),
          children: [
            for (final tab in _tabs)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  autofocus: _scope.television && tab == _selected,
                  label: Text(tab.label),
                  selected: tab == _selected,
                  onSelected: (_) => _select(tab),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _body() {
    final tab = _selected;
    final autofocusContent = _scope.television && _tabs.length <= 1;
    return switch (tab) {
      LibraryTab.genres => GenreGrid(
        key: ValueKey('genres-$_revision'),
        scope: _scope,
        parentId: _library.id,
        includeTypes: _types,
        autofocus: autofocusContent,
      ),
      LibraryTab.people => PeopleGrid(
        key: ValueKey('people-$_revision'),
        scope: _scope,
        autofocus: autofocusContent,
        load: (offset, cancelToken) => _scope.api.people(
          _scope.account,
          parentId: _library.id,
          personTypes: const ['Actor'],
          startIndex: offset,
          limit: PeopleGrid.pageSize,
          cancelToken: cancelToken,
        ),
      ),
      LibraryTab.folders => QueryCatalog(
        key: const ValueKey('folders'),
        api: _scope.api,
        account: _scope.account,
        television: _scope.television,
        query: folderQuery(_library.id),
        revision: _revision,
        sorts: folderSorts,
        filterable: false,
        autofocus: autofocusContent,
        emptyTitle: '这个媒体库没有文件夹',
        onOpen: (item) => openItem(context, _scope, item),
        onRandomPlay: _hasVideos ? _randomPlay : null,
        display: _display,
        trailing: _displayControls,
      ),
      _ => QueryCatalog(
        key: ValueKey(tab),
        api: _scope.api,
        account: _scope.account,
        television: _scope.television,
        query: _query(tab),
        favorites: tab == LibraryTab.favorites ? _scope.activity : null,
        revision: _revision,
        autofocus: autofocusContent,
        emptyTitle: switch (tab) {
          LibraryTab.resumable => '没有看到一半的内容',
          LibraryTab.favorites => '这个媒体库还没有收藏',
          LibraryTab.collections => '这个媒体库没有合集',
          _ => '这里还没有电影或剧集',
        },
        onQueryChanged: (query) {
          if (tab == LibraryTab.favorites) return;
          _sortBy = query.sortBy;
          _descending = query.descending;
          _remember();
        },
        onOpen: (item) => openItem(context, _scope, item),
        // A collection's videos are not below the library's boxsets.
        onRandomPlay: tab == LibraryTab.collections || _kind == 'boxsets'
            ? null
            : _randomPlay,
        display: _display,
        trailing: _displayControls,
      ),
    };
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_library.name),
      actions: [
        if (_video)
          IconButton(
            tooltip: '随机抽卡',
            onPressed: _gacha,
            icon: const Icon(Icons.casino_outlined),
          ),
        IconButton(
          tooltip: '刷新媒体库',
          onPressed: () => setState(() => _revision++),
          icon: const Icon(Icons.refresh_rounded),
        ),
        LibraryAdminButton(scope: _scope, library: _library),
      ],
    ),
    body: SafeArea(
      top: false,
      child: FutureBuilder<void>(
        future: _restored,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          return Column(
            children: [
              if (_tabs.length > 1) _tabBar(),
              Expanded(child: _body()),
            ],
          );
        },
      ),
    ),
  );
}

/// The genres used in a library, opening each as a grid.
class GenreGrid extends StatefulWidget {
  const GenreGrid({
    super.key,
    required this.scope,
    required this.parentId,
    required this.includeTypes,
    this.autofocus = true,
  });

  final BrowseScope scope;
  final String? parentId;
  final List<String> includeTypes;
  final bool autofocus;

  @override
  State<GenreGrid> createState() => _GenreGridState();
}

class _GenreGridState extends State<GenreGrid> {
  late Future<List<EmbyItem>> _genres;
  CancelToken? _request;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    _genres = widget.scope.api.genres(
      widget.scope.account,
      parentId: widget.parentId,
      includeTypes: widget.includeTypes,
      cancelToken: request,
    );
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<EmbyItem>>(
    future: _genres,
    builder: (context, snapshot) {
      final genres = snapshot.data;
      if (genres == null) {
        return snapshot.hasError
            ? RetryMessage(error: snapshot.error, retry: () => setState(_load))
            : const Center(child: CircularProgressIndicator());
      }
      if (genres.isEmpty) {
        return const PageMessage(
          icon: Icons.category_outlined,
          title: '这个媒体库还没有类型信息',
        );
      }
      final gutter = pageGutter(context, widget.scope.television);
      return GridView.builder(
        padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 24),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 220,
          mainAxisExtent: 64,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
        ),
        itemCount: genres.length,
        itemBuilder: (context, index) {
          final genre = genres[index];
          return FocusCard(
            key: ValueKey(genre.id),
            label: genre.name,
            television: widget.scope.television,
            autofocus: widget.scope.television && widget.autofocus && index == 0,
            onTap: () => openQuery(
              context,
              widget.scope,
              title: genre.name,
              query: EmbyQuery(
                parentId: widget.parentId,
                includeTypes: widget.includeTypes,
                genreIds: [genre.id],
              ),
            ),
            child: Container(
              color: MaokaiColors.panel,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  const Icon(
                    Icons.local_offer_outlined,
                    color: MaokaiColors.accent,
                    size: 19,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      genre.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

/// A paged grid of people, opening each person's page.
class PeopleGrid extends StatefulWidget {
  const PeopleGrid({
    super.key,
    required this.scope,
    required this.load,
    this.emptyTitle = '没有找到演员',
    this.paged = true,
    this.autofocus = true,
  });

  static const pageSize = 60;
  final bool paged;
  final bool autofocus;

  final BrowseScope scope;
  final Future<List<EmbyItem>> Function(int offset, CancelToken cancelToken)
  load;
  final String emptyTitle;

  @override
  State<PeopleGrid> createState() => _PeopleGridState();
}

class _PeopleGridState extends State<PeopleGrid> {
  final _people = <EmbyItem>[];
  CancelToken? _request;
  bool _busy = false;
  bool _hasMore = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_next());
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  Future<void> _next() async {
    if (_busy || !_hasMore) return;
    final request = CancelToken();
    _request = request;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final page = await widget.load(_people.length, request);
      if (!mounted || request != _request) return;
      final seen = _people.map((person) => person.id).toSet();
      setState(() {
        _people.addAll(page.where((person) => seen.add(person.id)));
        _hasMore = widget.paged && page.length >= PeopleGrid.pageSize;
      });
    } catch (error, stack) {
      if (mounted && request == _request) {
        setState(() => _error = recordFailure(error, stack, operation: '载入演员'));
      }
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_people.isEmpty) {
      if (_error != null) return RetryMessage(error: _error, retry: _next);
      if (_busy) return const Center(child: CircularProgressIndicator());
      return PageMessage(
        icon: Icons.person_search_outlined,
        title: widget.emptyTitle,
      );
    }
    final scope = widget.scope;
    final gutter = pageGutter(context, scope.television);
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 12),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: scope.television ? 150 : 128,
              mainAxisExtent: (scope.television ? 150 : 128) + 44,
              crossAxisSpacing: 8,
              mainAxisSpacing: 10,
            ),
            delegate: SliverChildBuilderDelegate((context, index) {
              final person = _people[index];
              return PersonCard(
                key: ValueKey(person.id),
                api: scope.api,
                account: scope.account,
                person: person,
                role: switch (person.childCount) {
                  final int count when count > 0 => '$count 部作品',
                  _ => null,
                },
                television: scope.television,
                autofocus: scope.television && widget.autofocus && index == 0,
                onTap: () => openItem(context, scope, person),
              );
            }, childCount: _people.length),
          ),
        ),
        if (_hasMore || _error != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 24),
              child: Center(
                child: _busy
                    ? const CircularProgressIndicator()
                    : _error != null
                    ? RetryMessage(
                        error: _error,
                        retry: _next,
                        autofocus: false,
                      )
                    : OutlinedButton(
                        onPressed: _next,
                        child: const Text('加载更多'),
                      ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 随机抽卡: draws random titles from [query] and flips them over one by
/// one. Picking a card opens it.
Future<void> showGacha(
  BuildContext context, {
  required BrowseScope scope,
  required EmbyQuery query,
}) async {
  final picked = await showDialog<EmbyItem>(
    context: context,
    builder: (context) => _GachaDialog(scope: scope, query: query),
  );
  if (picked != null && context.mounted) {
    await openItem(context, scope, picked);
  }
}

class _GachaDialog extends StatefulWidget {
  const _GachaDialog({required this.scope, required this.query});

  final BrowseScope scope;
  final EmbyQuery query;

  @override
  State<_GachaDialog> createState() => _GachaDialogState();
}

class _GachaDialogState extends State<_GachaDialog> {
  static const _counts = [1, 3, 5];

  int _count = 3;
  bool _unplayedOnly = true;
  List<EmbyItem> _cards = const [];
  int _revealed = 0;
  int _draw = 0;
  bool _busy = false;
  Object? _error;
  CancelToken? _request;
  Timer? _flip;

  @override
  void initState() {
    super.initState();
    unawaited(_drawCards());
  }

  @override
  void dispose() {
    _request?.cancel();
    _flip?.cancel();
    super.dispose();
  }

  Future<void> _drawCards() async {
    _request?.cancel();
    _flip?.cancel();
    final request = CancelToken();
    _request = request;
    setState(() {
      _busy = true;
      _error = null;
      _revealed = 0;
    });
    try {
      final page = await widget.scope.api.browse(
        widget.scope.account,
        widget.query.copyWith(
          sortBy: const ['Random'],
          filters: {...widget.query.filters, if (_unplayedOnly) 'IsUnplayed'},
        ),
        limit: 20,
        cancelToken: request,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _cards = page.items.take(_count).toList();
        _draw++;
      });
      _flip = Timer.periodic(const Duration(milliseconds: 260), (timer) {
        if (!mounted || _revealed >= _cards.length) {
          timer.cancel();
          return;
        }
        setState(() => _revealed++);
      });
    } catch (error, stack) {
      if (mounted && request == _request) {
        setState(() => _error = recordFailure(error, stack, operation: '随机抽卡'));
      }
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = widget.scope;
    final cardWidth = scope.television ? 150.0 : 118.0;
    return AlertDialog(
      title: const Text('随机抽卡'),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final count in _counts)
                  ChoiceChip(
                    label: Text('$count 张'),
                    selected: _count == count,
                    onSelected: (_) => setState(() => _count = count),
                  ),
                FilterChip(
                  label: const Text('只抽未看'),
                  selected: _unplayedOnly,
                  onSelected: (value) => setState(() => _unplayedOnly = value),
                ),
              ],
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: cardWidth * 1.5 + 58,
              child: _error != null
                  ? RetryMessage(error: _error, retry: _drawCards)
                  : _cards.isEmpty
                  ? Center(
                      child: _busy
                          ? const CircularProgressIndicator()
                          : const Text(
                              '没有可以抽的影片。',
                              style: TextStyle(color: MaokaiColors.muted),
                            ),
                    )
                  : Center(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final (index, item) in _cards.indexed)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                ),
                                child: SizedBox(
                                  width: cardWidth,
                                  child: _FlipCard(
                                    key: ValueKey('$_draw-${item.id}'),
                                    revealed: index < _revealed,
                                    back: _CardBack(width: cardWidth),
                                    front: MediaCard(
                                      api: scope.api,
                                      account: scope.account,
                                      item: item,
                                      television: scope.television,
                                      autofocus: scope.television && index == 0,
                                      onTap: () => Navigator.pop(context, item),
                                    ),
                                  ),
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
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _drawCards,
          icon: const Icon(Icons.casino_outlined),
          label: const Text('再抽一次'),
        ),
      ],
    );
  }
}

class _FlipCard extends StatelessWidget {
  const _FlipCard({
    super.key,
    required this.revealed,
    required this.front,
    required this.back,
  });

  final bool revealed;
  final Widget front;
  final Widget back;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: revealed ? 1 : 0),
    duration: const Duration(milliseconds: 420),
    curve: Curves.easeInOutCubic,
    builder: (context, value, _) {
      final showFront = value >= 0.5;
      final angle = (showFront ? 1 - value : value) * math.pi;
      return Transform(
        alignment: Alignment.center,
        transform: Matrix4.identity()
          ..setEntry(3, 2, 0.0012)
          ..rotateY(angle),
        child: showFront ? front : ExcludeFocus(child: back),
      );
    },
  );
}

class _CardBack extends StatelessWidget {
  const _CardBack({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) => Container(
    height: width * 1.5,
    decoration: BoxDecoration(
      color: MaokaiColors.raised,
      borderRadius: BorderRadius.circular(13),
      border: Border.all(color: MaokaiColors.accent.withValues(alpha: 0.5)),
    ),
    alignment: Alignment.center,
    child: const Icon(
      Icons.question_mark_rounded,
      color: MaokaiColors.accent,
      size: 34,
    ),
  );
}
