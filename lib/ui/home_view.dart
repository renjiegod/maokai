import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'library_views.dart';
import 'theme.dart';
import 'widgets.dart';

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
