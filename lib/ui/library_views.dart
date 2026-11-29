import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'theme.dart';
import 'widgets.dart';

typedef MediaSelection = Future<void> Function(EmbyItem item);

class HomeView extends StatefulWidget {
  const HomeView({
    super.key,
    required this.api,
    required this.account,
    required this.television,
    required this.revision,
    required this.onMedia,
    required this.onPlay,
    required this.onLibrary,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final int revision;
  final MediaSelection onMedia;
  final MediaSelection onPlay;
  final MediaSelection onLibrary;

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  late Future<List<List<EmbyItem>>> _rows;
  CancelToken? _request;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant HomeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) _load();
  }

  Future<void> _load() async {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    _rows = Future.wait([
      widget.api.resume(widget.account, cancelToken: request),
      widget.api.latest(widget.account, cancelToken: request),
      widget.api.views(widget.account, cancelToken: request),
    ]);
    await _rows.then<void>((_) {}, onError: (Object _) {});
  }

  void _refresh() => setState(() => unawaited(_load()));

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, widget.television);
    return FutureBuilder<List<List<EmbyItem>>>(
      future: _rows,
      builder: (context, snapshot) {
        final rows = snapshot.data;
        if (rows == null) {
          if (snapshot.hasError) {
            return RetryMessage(error: snapshot.error, retry: _refresh);
          }
          return const Center(
            child: CircularProgressIndicator(semanticsLabel: '载入首页'),
          );
        }
        final resume = rows[0].where(_playable).toList();
        final latest = rows[1].where(_movieOrSeries).toList();
        final libraries = rows[2];
        final hero = resume.firstOrNull ?? latest.firstOrNull;
        return RefreshIndicator(
          onRefresh: () {
            setState(() => unawaited(_load()));
            return _rows.then<void>((_) {}, onError: (Object _) {});
          },
          child: ListView(
            key: const PageStorageKey('home-scroll'),
            padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 34),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              PageHeading(
                title: '首页',
                subtitle: widget.account.serverName,
                action: IconButton(
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: '刷新首页',
                ),
              ),
              const SizedBox(height: 22),
              if (hero != null) ...[
                _MediaHero(
                  api: widget.api,
                  account: widget.account,
                  item: hero,
                  television: widget.television,
                  resume: resume.isNotEmpty,
                  onOpen: () => widget.onMedia(hero),
                  onPlay: () => widget.onPlay(hero),
                ),
                const SizedBox(height: 26),
              ],
              if (resume.isNotEmpty) ...[
                _PosterShelf(
                  key: const ValueKey('resume'),
                  title: '继续观看',
                  items: resume,
                  api: widget.api,
                  account: widget.account,
                  television: widget.television,
                  onOpen: widget.onMedia,
                ),
                const SizedBox(height: 26),
              ],
              if (latest.isNotEmpty) ...[
                _PosterShelf(
                  key: const ValueKey('latest'),
                  title: '最近添加',
                  items: latest,
                  api: widget.api,
                  account: widget.account,
                  television: widget.television,
                  onOpen: widget.onMedia,
                ),
                const SizedBox(height: 26),
              ],
              if (libraries.isNotEmpty)
                LibraryStrip(
                  libraries: libraries,
                  television: widget.television,
                  onOpen: widget.onLibrary,
                ),
              if (hero == null && libraries.isEmpty)
                const PageMessage(
                  icon: Icons.video_library_outlined,
                  title: '媒体库还没有影片',
                  description: '可以在 Emby 服务端添加电影或剧集，再回来刷新。',
                ),
            ],
          ),
        );
      },
    );
  }
}

bool _playable(EmbyItem item) => item.type == 'Movie' || item.type == 'Episode';
bool _movieOrSeries(EmbyItem item) =>
    item.type == 'Movie' || item.type == 'Series';

class _MediaHero extends StatelessWidget {
  const _MediaHero({
    required this.api,
    required this.account,
    required this.item,
    required this.television,
    required this.resume,
    required this.onOpen,
    required this.onPlay,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final bool television;
  final bool resume;
  final VoidCallback onOpen;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final wide = bounds.maxWidth >= 650;
      final caption = mediaCaption(item);
      final hasArt = item.backdropImageTag != null;
      final showPlayback = _playable(item);
      return DecoratedBox(
        decoration: BoxDecoration(
          color: MaokaiColors.panel,
          border: Border.all(color: MaokaiColors.border),
          borderRadius: BorderRadius.circular(19),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Stack(
            children: [
              Positioned.fill(
                left: wide ? bounds.maxWidth * 0.22 : 0,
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
                        Color(0xF3141E25),
                        Color(0x3B141E25),
                      ],
                      stops: wide ? const [0.1, 0.38, 1] : const [0.1, 0.44, 1],
                    ),
                  ),
                ),
              ),
              Container(
                constraints: BoxConstraints(minHeight: wide ? 280 : 270),
                width: wide ? bounds.maxWidth * 0.62 : bounds.maxWidth,
                alignment: Alignment.bottomLeft,
                padding: EdgeInsets.fromLTRB(
                  wide ? 29 : 18,
                  wide ? 25 : 88,
                  21,
                  25,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (caption.isNotEmpty) ...[
                      Text(
                        caption,
                        style: const TextStyle(
                          color: MaokaiColors.accent,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    Text(
                      item.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.displaySmall
                          ?.copyWith(fontSize: wide ? 41 : 32, height: 1.13),
                    ),
                    if (item.overview?.isNotEmpty == true) ...[
                      const SizedBox(height: 9),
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
                    const SizedBox(height: 17),
                    Wrap(
                      spacing: 9,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: showPlayback ? onPlay : onOpen,
                          icon: Icon(
                            showPlayback
                                ? Icons.play_arrow_rounded
                                : Icons.list_alt_rounded,
                          ),
                          autofocus: television,
                          label: Text(
                            showPlayback ? (resume ? '继续播放' : '播放') : '剧集详情',
                          ),
                        ),
                        if (showPlayback)
                          OutlinedButton(
                            onPressed: onOpen,
                            child: const Text('影片详情'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _PosterShelf extends StatelessWidget {
  const _PosterShelf({
    super.key,
    required this.title,
    required this.items,
    required this.api,
    required this.account,
    required this.television,
    required this.onOpen,
  });

  final String title;
  final List<EmbyItem> items;
  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final MediaSelection onOpen;

  @override
  Widget build(BuildContext context) {
    final width = television ? 148.0 : 136.0;
    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 9),
          SizedBox(
            height: width * 1.5 + 61,
            child: ListView.separated(
              key: PageStorageKey('shelf-$title'),
              scrollDirection: Axis.horizontal,
              scrollCacheExtent: const ScrollCacheExtent.pixels(450),
              itemCount: items.length,
              findItemIndexCallback: (key) {
                if (key is! ValueKey<String>) return null;
                final index = items.indexWhere((item) => item.id == key.value);
                return index < 0 ? null : index;
              },
              separatorBuilder: (_, _) => const SizedBox(width: 9),
              itemBuilder: (context, index) {
                final item = items[index];
                return SizedBox(
                  key: ValueKey(item.id),
                  width: width,
                  child: MediaCard(
                    api: api,
                    account: account,
                    item: item,
                    television: television,
                    onTap: () => onOpen(item),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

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

class SearchView extends StatefulWidget {
  const SearchView({
    super.key,
    required this.api,
    required this.account,
    required this.television,
    required this.revision,
    required this.onMedia,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final int revision;
  final MediaSelection onMedia;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  final _field = TextEditingController();
  Timer? _timer;
  String _query = '';
  bool _focusResults = false;

  @override
  void dispose() {
    _timer?.cancel();
    _field.dispose();
    super.dispose();
  }

  void _change(String value) {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _submit(value);
    });
    setState(() {});
  }

  void _submit(String value, {bool focusResults = false}) {
    _timer?.cancel();
    final query = value.trim();
    final focus = widget.television && focusResults && query.isNotEmpty;
    if (_query != query || _focusResults != focus) {
      setState(() {
        _query = query;
        _focusResults = focus;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, widget.television);
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const PageHeading(title: '搜索'),
              const SizedBox(height: 17),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: TextField(
                  controller: _field,
                  textInputAction: TextInputAction.search,
                  onChanged: _change,
                  onSubmitted: (value) => _submit(value, focusResults: true),
                  decoration: InputDecoration(
                    labelText: '电影或剧集名称',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _field.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空搜索',
                            onPressed: () {
                              _field.clear();
                              _submit('');
                              setState(() {});
                            },
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _query.isEmpty
              ? const SizedBox.shrink()
              : CatalogView(
                  key: ValueKey(_query),
                  api: widget.api,
                  account: widget.account,
                  television: widget.television,
                  autofocus: _focusResults,
                  revision: widget.revision,
                  emptyTitle: '没有找到匹配的影片',
                  load: (offset, cancelToken) => widget.api.items(
                    widget.account,
                    searchTerm: _query,
                    startIndex: offset,
                    cancelToken: cancelToken,
                  ),
                  onOpen: widget.onMedia,
                ),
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
  });

  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final int revision;
  final Future<List<EmbyItem>> Function(int offset, CancelToken cancelToken)
  load;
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
      do {
        final result = await widget.load(offset, request);
        if (!mounted || request != _request) return;
        received.addAll(result);
        offset += result.length;
        hasMore = result.length >= _pageSize;
      } while (hasMore && offset < target);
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
