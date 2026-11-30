import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'navigation.dart';
import 'theme.dart';
import 'widgets.dart';

typedef MediaSelection = Future<void> Function(EmbyItem item);

class LibraryStrip extends StatelessWidget {
  const LibraryStrip({
    super.key,
    required this.libraries,
    required this.television,
    required this.onOpen,
    this.showHeading = true,
    this.autofocus = false,
  });

  final List<EmbyItem> libraries;
  final bool television;
  final MediaSelection onOpen;
  final bool showHeading;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (showHeading) ...[
        Text('媒体库', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 10),
      ],
      Wrap(
        spacing: 9,
        runSpacing: 9,
        children: [
          for (final (index, library) in libraries.indexed)
            FocusCard(
              key: ValueKey(library.id),
              television: television,
              autofocus: autofocus && index == 0,
              onTap: () => onOpen(library),
              child: Container(
                constraints: const BoxConstraints(
                  minHeight: 54,
                  minWidth: 126,
                  maxWidth: 215,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                color: MaokaiColors.panel,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.video_library_outlined,
                      color: MaokaiColors.accent,
                      size: 20,
                    ),
                    const SizedBox(width: 9),
                    Flexible(
                      child: Text(
                        library.name,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 2,
                      ),
                    ),
                    const SizedBox(width: 7),
                    const Icon(
                      Icons.arrow_forward_ios_rounded,
                      color: MaokaiColors.muted,
                      size: 11,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ],
  );
}

class LibrariesView extends StatefulWidget {
  const LibrariesView({
    super.key,
    required this.api,
    required this.account,
    required this.television,
    required this.onLibrary,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final MediaSelection onLibrary;

  @override
  State<LibrariesView> createState() => _LibrariesViewState();
}

class _LibrariesViewState extends State<LibrariesView> {
  late Future<List<EmbyItem>> _libraries;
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
    _libraries = widget.api.views(widget.account, cancelToken: request);
  }

  void _reload() => setState(_load);

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<EmbyItem>>(
    future: _libraries,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return RetryMessage(error: snapshot.error, retry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final libraries = snapshot.data!;
      final gutter = pageGutter(context, widget.television);
      return ListView(
        key: const PageStorageKey('libraries-scroll'),
        padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 34),
        children: [
          PageHeading(
            title: '媒体库',
            action: IconButton(
              tooltip: '刷新媒体库',
              onPressed: _reload,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ),
          const SizedBox(height: 22),
          if (libraries.isEmpty)
            const PageMessage(
              icon: Icons.video_library_outlined,
              title: '没有可访问的媒体库',
              description: '在 Emby 中检查此账号的媒体库权限。',
            )
          else
            LibraryStrip(
              libraries: libraries,
              television: widget.television,
              onOpen: widget.onLibrary,
              showHeading: false,
              autofocus: widget.television,
            ),
        ],
      );
    },
  );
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
  });

  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final int revision;
  final Future<EmbyPage> Function(int offset, CancelToken cancelToken) load;

  /// Shown above the grid, e.g. sort and filter controls.
  final Widget? header;

  /// Receives the server's item count after each load.
  final ValueChanged<int?>? onTotal;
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
    if (widget.revision != oldWidget.revision) _reload();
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
        return CustomScrollView(
          controller: _scroll,
          scrollCacheExtent: const ScrollCacheExtent.pixels(380),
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
                    crossAxisCount: columns,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    mainAxisExtent:
                        (cardWidth - 4) * 1.5 + (widget.television ? 62 : 57),
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final item = _items[index];
                      return MediaCard(
                        key: ValueKey(item.id),
                        api: widget.api,
                        account: widget.account,
                        item: item,
                        autofocus: index == 0 && widget.autofocus,
                        television: widget.television,
                        onTap: () => widget.onOpen(item),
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

/// A titled grid of the items matching a query, e.g. a genre or a folder.
class ItemBrowserPage extends StatelessWidget {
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
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: SafeArea(
      top: false,
      child: CatalogView(
        api: scope.api,
        account: scope.account,
        television: scope.television,
        revision: 0,
        autofocus: scope.television,
        load: (offset, cancelToken) => scope.api.browse(
          scope.account,
          query,
          startIndex: offset,
          cancelToken: cancelToken,
        ),
        onOpen: (item) => openItem(context, scope, item),
      ),
    ),
  );
}

/// One Emby library.
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.scope, required this.library});

  final BrowseScope scope;
  final EmbyItem library;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  int _revision = 0;

  BrowseScope get _scope => widget.scope.withChanged(() {
    if (mounted) setState(() => _revision++);
  });

  @override
  Widget build(BuildContext context) {
    final library = widget.library;
    return Scaffold(
      appBar: AppBar(
        title: Text(library.name),
        actions: [
          IconButton(
            tooltip: '刷新媒体库',
            onPressed: () => setState(() => _revision++),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: CatalogView(
          api: _scope.api,
          account: _scope.account,
          television: _scope.television,
          revision: _revision,
          autofocus: _scope.television,
          load: (offset, cancelToken) => _scope.api.browse(
            _scope.account,
            EmbyQuery(
              parentId: library.id,
              includeTypes: switch (library.collectionType) {
                'movies' => const ['Movie'],
                'tvshows' => const ['Series'],
                _ => const ['Movie', 'Series'],
              },
            ),
            startIndex: offset,
            cancelToken: cancelToken,
          ),
          onOpen: (item) => openItem(context, _scope, item),
        ),
      ),
    );
  }
}
