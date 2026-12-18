import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../cloud/cloud_controller.dart';
import '../cloud/remote.dart';
import '../cloud/remote_catalog.dart';
import '../emby/emby.dart';
import 'detail_widgets.dart' show runtimeLabel;
import 'theme.dart';
import 'widgets.dart';

class RemoteCatalogView extends StatelessWidget {
  const RemoteCatalogView({
    super.key,
    required this.cloud,
    required this.deviceId,
    required this.showControls,
    this.parent,
    this.scope,
    this.libraryId,
    this.libraryName,
  });

  final CloudController cloud;
  final String deviceId;
  final VoidCallback showControls;
  final EmbyItem? parent;
  final String? scope;
  final String? libraryId;
  final String? libraryName;

  @override
  Widget build(BuildContext context) => _CatalogScaffold(
    cloud: cloud,
    deviceId: deviceId,
    title: parent?.name ?? libraryName ?? '电视媒体库',
    child: _CatalogList(view: this),
  );
}

class _CatalogScaffold extends StatelessWidget {
  const _CatalogScaffold({
    required this.cloud,
    required this.deviceId,
    required this.title,
    required this.child,
  });

  final CloudController cloud;
  final String deviceId;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListenableBuilder(
            listenable: cloud,
            builder: (context, _) {
              final device = cloud.peers[deviceId];
              if (device == null) {
                return const PageMessage(
                  icon: Icons.wifi_off_rounded,
                  title: '电视已离线',
                  description: '在电视上打开 Maokai 后可继续浏览。',
                );
              }
              if (device.state?.catalogReady != true) {
                return const PageMessage(
                  icon: Icons.video_library_outlined,
                  title: '等待电视媒体库',
                  description: '在电视上打开 Emby 媒体库后可继续浏览。',
                );
              }
              return child;
            },
          ),
        ),
      ),
    ),
  );
}

class _CatalogList extends StatefulWidget {
  const _CatalogList({required this.view});

  final RemoteCatalogView view;

  @override
  State<_CatalogList> createState() => _CatalogListState();
}

class _CatalogListState extends State<_CatalogList> {
  final _field = TextEditingController();
  final _scroll = ScrollController();
  final _items = <String, EmbyItem>{};
  String _query = '';
  String? _scope;
  int? _next;
  int _request = 0;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _field.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _search(String text) {
    FocusScope.of(context).unfocus();
    _query = text.trim();
    unawaited(_load());
  }

  Future<void> _load({bool more = false}) async {
    final start = more ? _next : 0;
    if (start == null || (more && _loading)) return;
    final request = ++_request;
    final view = widget.view;
    final scope = more ? _scope : view.scope;
    if (!more && _scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _loading = true;
      _error = null;
      if (!more) {
        _items.clear();
        _next = null;
      }
    });
    try {
      final parent = view.parent;
      final reply = await view.cloud.requestCatalog(
        view.deviceId,
        RemoteCatalogCommand.catalogList,
        {
          'scope': ?scope,
          if (_query.isNotEmpty) 'term': _query,
          if (start > 0) 'start': start,
          if (parent != null) 'parentId': parent.id,
          if (parent != null) 'parentType': parent.type,
          if (parent == null && view.libraryId != null)
            'libraryId': view.libraryId,
        },
      );
      final page = RemoteCatalogPage.fromJson(reply);
      if (!mounted || request != _request) return;
      setState(() {
        _scope = page.scope;
        for (final item in page.items) {
          _items[item.id] = item;
        }
        final next = page.nextStart;
        _next = next != null && next > start ? next : null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = _catalogError(error);
        _loading = false;
      });
    }
  }

  void _open(EmbyItem item) {
    final view = widget.view;
    final scope = _scope!;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => item.type == 'Season'
            ? RemoteCatalogView(
                cloud: view.cloud,
                deviceId: view.deviceId,
                parent: item,
                scope: scope,
                showControls: view.showControls,
              )
            : _CatalogScaffold(
                cloud: view.cloud,
                deviceId: view.deviceId,
                title: '影片详情',
                child: _RemoteTitle(view: view, summary: item, scope: scope),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _items.values.toList();
    return Column(
      children: [
        if (widget.view.parent == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
            child: TextField(
              controller: _field,
              textInputAction: TextInputAction.search,
              maxLength: 120,
              onSubmitted: _search,
              decoration: InputDecoration(
                labelText: '搜索电影、剧集或单集',
                counterText: '',
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_query.isNotEmpty)
                      IconButton(
                        tooltip: '清空搜索',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () {
                          _field.clear();
                          _search('');
                        },
                      ),
                    IconButton(
                      tooltip: '搜索',
                      icon: const Icon(Icons.search_rounded),
                      onPressed: () => _search(_field.text),
                    ),
                  ],
                ),
              ),
            ),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView.builder(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
              itemCount: items.length + 1,
              itemBuilder: (context, index) {
                if (index == items.length) return _footer(items.isEmpty);
                final item = items[index];
                final caption = mediaCaption(item);
                return ListTile(
                  leading: _TitleIcon(item: item),
                  title: Text(
                    item.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: caption.isEmpty
                      ? null
                      : Text(
                          caption,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _open(item),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _footer(bool empty) {
    if (_loading) return const _CatalogSpinner();
    final error = _error;
    if (error != null) {
      return _CatalogRetry(
        error: error,
        retry: () => _load(more: !empty),
      );
    }
    if (_next != null) {
      return Center(
        child: TextButton(
          onPressed: () => _load(more: true),
          child: const Text('加载更多'),
        ),
      );
    }
    return empty
        ? PageMessage(
            icon: _query.isEmpty
                ? Icons.video_library_outlined
                : Icons.search_off_rounded,
            title: _query.isEmpty ? '暂无影片' : '未找到匹配的影片',
          )
        : const SizedBox.shrink();
  }
}

class _RemoteTitle extends StatefulWidget {
  const _RemoteTitle({
    required this.view,
    required this.summary,
    required this.scope,
  });

  final RemoteCatalogView view;
  final EmbyItem summary;
  final String scope;

  @override
  State<_RemoteTitle> createState() => _RemoteTitleState();
}

class _RemoteTitleState extends State<_RemoteTitle> {
  late Future<EmbyItem> _detail = _load();
  bool _sending = false;

  Map<String, Object?> get _args => {
    'scope': widget.scope,
    'itemId': widget.summary.id,
  };

  Future<EmbyItem> _load() async => readRemoteCatalogItem(
    (await widget.view.cloud.requestCatalog(
      widget.view.deviceId,
      RemoteCatalogCommand.catalogDetail,
      _args,
    ))['item'],
  );

  Future<void> _send(RemoteCatalogCommand command) async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      await widget.view.cloud.sendCommand(
        widget.view.deviceId,
        command.name,
        _args,
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final play = command == RemoteCatalogCommand.catalogPlay;
      showMessage(context, play ? '已发送播放请求' : '已在电视上打开详情');
      if (play) widget.view.showControls();
    } catch (error) {
      if (mounted) showMessage(context, _catalogError(error));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _episodes(EmbyItem item) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => RemoteCatalogView(
        cloud: widget.view.cloud,
        deviceId: widget.view.deviceId,
        showControls: widget.view.showControls,
        parent: item,
        scope: widget.scope,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<EmbyItem>(
    future: _detail,
    builder: (context, snapshot) {
      final loaded = snapshot.connectionState == ConnectionState.done;
      final item = snapshot.data ?? widget.summary;
      final runtime = item.runtimeTicks ?? 0;
      final rating = item.communityRating;
      final caption = [
        mediaCaption(item),
        if (runtime > 0) runtimeLabel(runtime),
        if (rating != null) '评分 ${rating.toStringAsFixed(1)}',
        ?item.officialRating,
      ].where((text) => text.isNotEmpty).join(' · ');
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _TitleIcon(item: item, size: 52),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    if (caption.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        caption,
                        style: const TextStyle(color: MaokaiColors.muted),
                      ),
                    ],
                    if (item.genres.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        item.genres.join(' · '),
                        style: const TextStyle(color: MaokaiColors.muted),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (!loaded)
            const _CatalogSpinner()
          else if (snapshot.hasError)
            _CatalogRetry(
              error: _catalogError(snapshot.error),
              retry: () => setState(() => _detail = _load()),
            )
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (item.isPlayable && !item.isVirtual)
                  FilledButton.icon(
                    onPressed: _sending
                        ? null
                        : () => _send(RemoteCatalogCommand.catalogPlay),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: const Text('在电视播放'),
                  ),
                if (item.type == 'Series')
                  FilledButton.tonalIcon(
                    onPressed: _sending ? null : () => _episodes(item),
                    icon: const Icon(Icons.list_rounded),
                    label: const Text('查看分季和单集'),
                  ),
                OutlinedButton.icon(
                  onPressed: _sending
                      ? null
                      : () => _send(RemoteCatalogCommand.catalogOpen),
                  icon: const Icon(Icons.tv_rounded),
                  label: const Text('在电视打开详情'),
                ),
              ],
            ),
            if (_sending)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(semanticsLabel: '发送遥控指令'),
              ),
            const SizedBox(height: 20),
            Text(
              item.overview?.trim().isNotEmpty == true
                  ? item.overview!
                  : '暂无简介',
              style: const TextStyle(height: 1.55),
            ),
          ],
        ],
      );
    },
  );
}

class _TitleIcon extends StatelessWidget {
  const _TitleIcon({required this.item, this.size = 40});

  final EmbyItem item;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: MaokaiColors.raised,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(switch (item.type) {
      'Series' || 'Season' => Icons.video_library_outlined,
      'Episode' || 'Video' => Icons.play_circle_outline_rounded,
      _ => Icons.movie_outlined,
    }, color: MaokaiColors.accent),
  );
}

class _CatalogSpinner extends StatelessWidget {
  const _CatalogSpinner();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(24),
    child: Center(child: CircularProgressIndicator(semanticsLabel: '读取电视媒体库')),
  );
}

String _catalogError(Object? error) =>
    error is RemoteFailure ? error.message : '电视未能返回媒体资料，请重试。';

class _CatalogRetry extends StatelessWidget {
  const _CatalogRetry({required this.error, required this.retry});

  final String error;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => PageMessage(
    icon: Icons.error_outline_rounded,
    title: '读取失败',
    description: error,
    action: OutlinedButton(onPressed: retry, child: const Text('重试')),
  );
}
