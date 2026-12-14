import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'detail_widgets.dart';
import 'media_widgets.dart';
import 'navigation.dart';
import 'play_queue.dart';
import 'theme.dart';
import 'storage_prompts.dart' show DpadTextField;
import 'widgets.dart';

/// The most titles a playlist page loads, and so plays.
const playlistLimit = 1000;

const _playlistPage = 200;

/// The 播放列表 card on the 媒体库 page.
class PlaylistsEntry extends StatelessWidget {
  const PlaylistsEntry({super.key, required this.scope});

  final BrowseScope scope;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: FocusCard(
      television: scope.television,
      label: '播放列表',
      onTap: () => unawaited(
        Navigator.of(context).push<void>(
          MaterialPageRoute(builder: (_) => PlaylistsPage(scope: scope)),
        ),
      ),
      child: Container(
        constraints: const BoxConstraints(minHeight: 54, maxWidth: 360),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        color: MaokaiColors.panel,
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.playlist_play_rounded,
              color: MaokaiColors.accent,
              size: 20,
            ),
            SizedBox(width: 9),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('播放列表'),
                  SizedBox(height: 2),
                  Text(
                    '按自己排的顺序连着播放',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: MaokaiColors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            SizedBox(width: 7),
            Icon(
              Icons.arrow_forward_ios_rounded,
              color: MaokaiColors.muted,
              size: 11,
            ),
          ],
        ),
      ),
    ),
  );
}

/// The user's video playlists on the server.
class PlaylistsPage extends StatefulWidget {
  const PlaylistsPage({super.key, required this.scope});

  final BrowseScope scope;

  @override
  State<PlaylistsPage> createState() => _PlaylistsPageState();
}

class _PlaylistsPageState extends State<PlaylistsPage> {
  late Future<List<EmbyItem>> _playlists;
  CancelToken? _request;

  BrowseScope get _scope => widget.scope;

  @override
  void initState() {
    super.initState();
    _scope.activity.playlistsChanged.addListener(_reload);
    _load();
  }

  @override
  void dispose() {
    _scope.activity.playlistsChanged.removeListener(_reload);
    _request?.cancel();
    super.dispose();
  }

  void _load() {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    _playlists = _scope.api.playlists(_scope.account, cancelToken: request);
  }

  void _reload() => setState(_load);

  Future<void> _create() async {
    final name = await newPlaylist(context, _scope);
    if (name != null && mounted) _reload();
  }

  Future<void> _open(EmbyItem playlist) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PlaylistPage(scope: _scope, playlist: playlist),
      ),
    );
    // Titles may have been played or removed.
    if (mounted) _reload();
  }

  Widget _tile(EmbyItem playlist, int index) {
    final television = _scope.television;
    final count = playlist.childCount;
    return FocusCard(
      key: ValueKey(playlist.id),
      television: television,
      autofocus: television && index == 0,
      label: playlist.name,
      onTap: () => unawaited(_open(playlist)),
      child: Container(
        color: MaokaiColors.panel,
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: SizedBox.square(
                dimension: television ? 72 : 60,
                child: EmbyArtwork(
                  api: _scope.api,
                  account: _scope.account,
                  item: playlist,
                  width: 180,
                  placeholder: const ColoredBox(
                    color: MaokaiColors.raised,
                    child: Center(
                      child: Icon(
                        Icons.playlist_play_rounded,
                        color: MaokaiColors.muted,
                        size: 26,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    playlist.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: television ? 17 : 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (count != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      '$count 项',
                      style: const TextStyle(
                        color: MaokaiColors.muted,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: Icon(
                Icons.arrow_forward_ios_rounded,
                color: MaokaiColors.muted,
                size: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, _scope.television);
    return Scaffold(
      appBar: AppBar(
        title: const Text('播放列表'),
        actions: [
          IconButton(
            tooltip: '新建播放列表',
            onPressed: _create,
            icon: const Icon(Icons.playlist_add_rounded),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: _reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: FutureBuilder<List<EmbyItem>>(
          future: _playlists,
          builder: (context, snapshot) {
            final playlists = snapshot.data;
            if (playlists == null) {
              return snapshot.hasError
                  ? RetryMessage(error: snapshot.error, retry: _reload)
                  : const Center(child: CircularProgressIndicator());
            }
            if (playlists.isEmpty) {
              return PageMessage(
                icon: Icons.playlist_play_rounded,
                title: '还没有播放列表',
                description: '在详情页点「加入播放列表」，或在这里新建一个。',
                action: FilledButton.icon(
                  autofocus: _scope.television,
                  onPressed: _create,
                  icon: const Icon(Icons.playlist_add_rounded),
                  label: const Text('新建播放列表'),
                ),
              );
            }
            return ListView.separated(
              padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 34),
              itemCount: playlists.length,
              separatorBuilder: (_, _) => const SizedBox(height: 9),
              itemBuilder: (context, index) => _tile(playlists[index], index),
            );
          },
        ),
      ),
    );
  }
}

enum _EntryAction { play, open, remove }

/// One playlist in its own order. A title plays with the rest of the list
/// queued after it, and 移出播放列表 removes just that row.
class PlaylistPage extends StatefulWidget {
  const PlaylistPage({super.key, required this.scope, required this.playlist});

  final BrowseScope scope;
  final EmbyItem playlist;

  @override
  State<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<PlaylistPage> {
  List<EmbyPlaylistEntry>? _entries;
  int? _total;
  Object? _error;
  CancelToken? _request;
  bool _launching = false;

  /// Rows keep their focus node across reloads, so the remote stays on the
  /// title it was on after the player closes.
  final _nodes = <String, FocusNode>{};

  BrowseScope get _scope => widget.scope;
  EmbyItem get _playlist => widget.playlist;

  List<EmbyItem> get _items => [
    for (final entry in _entries ?? const <EmbyPlaylistEntry>[]) entry.item,
  ];

  @override
  void initState() {
    super.initState();
    _scope.activity.playlistsChanged.addListener(_refresh);
    _refresh();
  }

  void _refresh() => unawaited(_load());

  @override
  void dispose() {
    _scope.activity.playlistsChanged.removeListener(_refresh);
    _request?.cancel();
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    if (_error != null) setState(() => _error = null);
    try {
      final entries = <EmbyPlaylistEntry>[];
      int? total;
      var offset = 0;
      while (true) {
        final page = await _scope.api.playlistItems(
          _scope.account,
          _playlist.id,
          startIndex: offset,
          limit: _playlistPage,
          cancelToken: request,
        );
        entries.addAll(page.entries);
        offset += _playlistPage;
        total = page.total;
        final more = total == null
            ? page.entries.length >= _playlistPage
            : offset < total;
        if (!more || offset >= playlistLimit) break;
      }
      if (!mounted || request != _request) return;
      setState(() {
        _entries = entries;
        _total = total;
      });
    } catch (error, stack) {
      if (!mounted || request != _request) return;
      final failure = recordFailure(error, stack, operation: '载入播放列表');
      if (_entries == null) {
        setState(() => _error = failure);
      } else {
        showFailure(context, failure);
      }
    }
  }

  String _key(EmbyPlaylistEntry entry, int index) =>
      entry.entryId.isNotEmpty ? entry.entryId : '${entry.item.id}#$index';

  FocusNode _node(String key) =>
      _nodes.putIfAbsent(key, () => FocusNode(debugLabel: 'playlist $key'));

  Future<void> _start(EmbyItem item, List<EmbyItem> queue) async {
    if (_launching) return;
    _launching = true;
    try {
      await playQueue(context, _scope, item, queue);
    } finally {
      _launching = false;
    }
    if (!mounted) return;
    _scope.changed();
    unawaited(_load());
  }

  Future<void> _playFrom(int index) async {
    final items = _items;
    if (index < 0 || index >= items.length) return;
    final item = items[index];
    if (!canQueue(item)) {
      await openItem(context, _scope, item);
      return;
    }
    await _start(item, queueFrom(items, index));
  }

  Future<void> _playAll() async {
    final first = _items.indexWhere(canQueue);
    if (first < 0) {
      showMessage(context, '没有可以播放的视频');
      return;
    }
    await _playFrom(first);
  }

  Future<void> _shuffle() async {
    final queue = shuffledQueue(playableQueue(_items));
    if (queue.isEmpty) {
      showMessage(context, '没有可以播放的视频');
      return;
    }
    await _start(queue.first, queue);
  }

  Future<void> _menu(EmbyPlaylistEntry entry) async {
    final item = entry.item;
    final action = await showDialog<_EntryAction>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(_title(item)),
        children: [
          for (final (index, (action, icon, label)) in [
            if (canQueue(item))
              (_EntryAction.play, Icons.play_arrow_rounded, '从这里播放'),
            (_EntryAction.open, Icons.info_outline_rounded, '查看详情'),
            if (entry.entryId.isNotEmpty)
              (_EntryAction.remove, Icons.playlist_remove_rounded, '移出播放列表'),
          ].indexed)
            DialogOption(
              autofocus: _scope.television && index == 0,
              onPressed: () => Navigator.of(context).pop(action),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: MaokaiColors.accent),
                  const SizedBox(width: 12),
                  Flexible(child: Text(label)),
                ],
              ),
            ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case _EntryAction.play:
        final index = _entries?.indexOf(entry) ?? -1;
        if (index >= 0) await _playFrom(index);
      case _EntryAction.open:
        await openItem(context, _scope, item);
        if (mounted) unawaited(_load());
      case _EntryAction.remove:
        await _remove(entry);
    }
  }

  Future<void> _remove(EmbyPlaylistEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移出播放列表'),
        content: Text('把“${_title(entry.item)}”移出“${_playlist.name}”？'),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _scope.activity.edit(
        () => _scope.api.removeFromPlaylist(_scope.account, _playlist.id, [
          entry.entryId,
        ]),
      );
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '移出播放列表');
      if (mounted) showFailure(context, failure);
      return;
    }
    if (!mounted) return;
    showMessage(context, '已移出播放列表');
    final entries = [...?_entries];
    final index = entries.indexOf(entry);
    if (index < 0) {
      unawaited(_load());
      return;
    }
    entries.removeAt(index);
    setState(() {
      _entries = entries;
      _total = _total == null ? null : math.max(0, _total! - 1);
    });
    if (entries.isEmpty) return;
    // The removed row had the focus; give it to the row now in its place.
    final next = math.min(index, entries.length - 1);
    final key = _key(entries[next], next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nodes[key]?.requestFocus();
    });
  }

  Widget _header(List<EmbyPlaylistEntry> entries) {
    final total = _total ?? entries.length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: ControlRow(
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              autofocus: _scope.television,
              onPressed: _playAll,
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('播放全部'),
            ),
            OutlinedButton.icon(
              onPressed: _shuffle,
              icon: const Icon(Icons.shuffle_rounded, size: 18),
              label: const Text('随机播放'),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                total > entries.length
                    ? '共 $total 项，只显示前 ${entries.length} 项'
                    : '共 $total 项',
                style: const TextStyle(color: MaokaiColors.muted),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, _scope.television);
    final entries = _entries;
    final Widget body;
    if (entries == null) {
      body = _error != null
          ? RetryMessage(error: _error, retry: () => unawaited(_load()))
          : const Center(child: CircularProgressIndicator());
    } else if (entries.isEmpty) {
      body = const PageMessage(
        icon: Icons.playlist_play_rounded,
        title: '这个播放列表是空的',
        description: '在详情页点「加入播放列表」添加影片或剧集。',
      );
    } else {
      final keys = [
        for (final (index, entry) in entries.indexed) _key(entry, index),
      ];
      body = ListView.builder(
        padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 34),
        itemCount: entries.length + 1,
        findChildIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = keys.indexOf(key.value);
          return index < 0 ? null : index + 1;
        },
        itemBuilder: (context, index) {
          if (index == 0) return _header(entries);
          final at = index - 1;
          final entry = entries[at];
          final key = keys[at];
          return Padding(
            key: ValueKey(key),
            padding: const EdgeInsets.only(bottom: 8),
            child: _EntryRow(
              scope: _scope,
              entry: entry,
              position: at + 1,
              focusNode: _node(key),
              onTap: () => unawaited(_playFrom(at)),
              onMenu: () => unawaited(_menu(entry)),
            ),
          );
        },
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(_playlist.name),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: () => unawaited(_load()),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(top: false, child: body),
    );
  }
}

/// An episode shows its series as the title; other titles their own name.
String _title(EmbyItem item) =>
    item.type == 'Episode' ? item.seriesName ?? item.name : item.name;

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    required this.scope,
    required this.entry,
    required this.position,
    required this.focusNode,
    required this.onTap,
    required this.onMenu,
  });

  final BrowseScope scope;
  final EmbyPlaylistEntry entry;
  final int position;
  final FocusNode focusNode;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final item = entry.item;
    final television = scope.television;
    final compact = !television && MediaQuery.sizeOf(context).width < 600;
    final episode = item.type == 'Episode';
    final runtime = item.runtimeTicks ?? 0;
    final caption = episode
        ? episodeLabel(item, withName: true)
        : [
            mediaCaption(item),
            if (runtime >= 600000000) runtimeLabel(runtime),
          ].where((part) => part.isNotEmpty).join(' · ');
    final progress = runtime > 0 && !item.userData.played
        ? (item.userData.positionTicks / runtime).clamp(0.0, 1.0).toDouble()
        : 0.0;
    // Left and right move between the row and 更多操作 only.
    return ControlRow(
      child: Row(
        children: [
          Expanded(
            child: FocusCard(
              television: television,
              focusNode: focusNode,
              label: _title(item),
              onTap: onTap,
              onMenu: onMenu,
              child: Container(
                color: MaokaiColors.panel,
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    SizedBox(
                      width: compact ? 24 : 34,
                      child: Text(
                        '$position',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: MaokaiColors.muted),
                      ),
                    ),
                    const SizedBox(width: 6),
                    SizedBox(
                      width: compact
                          ? 96
                          : television
                          ? 150
                          : 128,
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              EmbyArtwork(
                                api: scope.api,
                                account: scope.account,
                                item: item,
                                type: episode && item.primaryImageTag != null
                                    ? 'Primary'
                                    : artworkType(item),
                                width: 320,
                              ),
                              if (progress > 0 && progress < 1)
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  child: LinearProgressIndicator(
                                    value: progress,
                                    color: MaokaiColors.accent,
                                    backgroundColor: MaokaiColors.canvas
                                        .withValues(alpha: 0.7),
                                    minHeight: 3,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _title(item),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: television ? 17 : 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (caption.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              caption,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: MaokaiColors.muted,
                                fontSize: television ? 14 : 13,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (item.userData.played)
                      const Padding(
                        padding: EdgeInsets.only(left: 8, right: 4),
                        child: Icon(
                          Icons.check_circle_rounded,
                          color: MaokaiColors.accent,
                          size: 20,
                          semanticLabel: '已观看',
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: '更多操作',
            onPressed: onMenu,
            icon: const Icon(Icons.more_vert_rounded),
          ),
        ],
      ),
    );
  }
}

/// Whether a playlist can take [item]. Series, seasons and collections add
/// their videos.
bool playlistCanHold(EmbyItem item) =>
    !item.isVirtual &&
    (item.isPlayable ||
        const {'Series', 'Season', 'BoxSet'}.contains(item.type));

/// Detail-page actions for lists: 随机播放 for a collection, and
/// 加入播放列表 for anything a playlist can hold.
List<Widget> detailListActions(BrowseScope scope, EmbyItem item) => [
  if (item.type == 'BoxSet')
    Builder(
      builder: (context) => RandomPlayButton(
        onPressed: () => playRandom(
          context,
          scope,
          EmbyQuery(parentId: item.id, includeTypes: const []),
        ),
      ),
    ),
  if (playlistCanHold(item)) AddToPlaylistButton(scope: scope, item: item),
];

class AddToPlaylistButton extends StatelessWidget {
  const AddToPlaylistButton({
    super.key,
    required this.scope,
    required this.item,
  });

  final BrowseScope scope;
  final EmbyItem item;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: () => unawaited(addToPlaylist(context, scope, item)),
    icon: const Icon(Icons.playlist_add_rounded),
    label: const Text('加入播放列表'),
  );
}

/// 加入播放列表: adds [item] to a playlist the user picks, or to a new one.
Future<void> addToPlaylist(
  BuildContext context,
  BrowseScope scope,
  EmbyItem item,
) async {
  final choice = await showDialog<({EmbyItem? playlist})>(
    context: context,
    builder: (_) => _PlaylistPicker(scope: scope),
  );
  if (choice == null || !context.mounted) return;
  final playlist = choice.playlist;
  if (playlist == null) {
    await newPlaylist(context, scope, item: item);
    return;
  }
  try {
    await scope.activity.edit(
      () => scope.api.addToPlaylist(scope.account, playlist.id, [item.id]),
    );
  } catch (error, stack) {
    final failure = recordFailure(error, stack, operation: '加入播放列表');
    if (context.mounted) showFailure(context, failure);
    return;
  }
  if (context.mounted) showMessage(context, '已加入“${playlist.name}”');
}

/// Asks for a name and creates a playlist, holding [item] when given.
/// Returns the name, or null when nothing was created.
Future<String?> newPlaylist(
  BuildContext context,
  BrowseScope scope, {
  EmbyItem? item,
}) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => const _NameDialog(),
  );
  if (name == null || !context.mounted) return null;
  try {
    await scope.activity.edit(
      () => scope.api.createPlaylist(
        scope.account,
        name,
        itemIds: item == null ? const [] : [item.id],
      ),
    );
  } catch (error, stack) {
    final failure = recordFailure(error, stack, operation: '新建播放列表');
    if (context.mounted) showFailure(context, failure);
    return null;
  }
  if (context.mounted) {
    showMessage(context, item == null ? '已新建播放列表“$name”' : '已加入新播放列表“$name”');
  }
  return name;
}

class _PlaylistPicker extends StatefulWidget {
  const _PlaylistPicker({required this.scope});

  final BrowseScope scope;

  @override
  State<_PlaylistPicker> createState() => _PlaylistPickerState();
}

class _PlaylistPickerState extends State<_PlaylistPicker> {
  late Future<List<EmbyItem>> _playlists;
  CancelToken? _request;

  @override
  void initState() {
    super.initState();
    widget.scope.activity.playlistsChanged.addListener(_reload);
    _load();
  }

  void _reload() => setState(_load);

  void _load() {
    _request?.cancel();
    _request = CancelToken();
    _playlists = widget.scope.api.playlists(
      widget.scope.account,
      cancelToken: _request,
    );
  }

  @override
  void dispose() {
    widget.scope.activity.playlistsChanged.removeListener(_reload);
    _request?.cancel();
    super.dispose();
  }

  Widget _option({
    required IconData icon,
    required String label,
    String? detail,
    required bool autofocus,
    required ({EmbyItem? playlist}) result,
  }) => ListTile(
    autofocus: autofocus,
    leading: Icon(icon, color: MaokaiColors.accent),
    title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: detail == null ? null : Text(detail),
    focusColor: MaokaiColors.accent.withValues(alpha: 0.16),
    contentPadding: const EdgeInsets.symmetric(horizontal: 24),
    onTap: () => Navigator.of(context).pop(result),
  );

  @override
  Widget build(BuildContext context) {
    final television = widget.scope.television;
    return SimpleDialog(
      title: const Text('加入播放列表'),
      children: [
        FutureBuilder<List<EmbyItem>>(
          future: _playlists,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final playlists = snapshot.data ?? const <EmbyItem>[];
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (snapshot.hasError)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(24, 4, 24, 8),
                    child: Text(
                      '播放列表暂时无法载入，可以新建一个。',
                      style: TextStyle(color: MaokaiColors.muted),
                    ),
                  ),
                for (final (index, playlist) in playlists.indexed)
                  _option(
                    icon: Icons.playlist_play_rounded,
                    label: playlist.name,
                    detail: playlist.childCount == null
                        ? null
                        : '${playlist.childCount} 项',
                    autofocus: television && index == 0,
                    result: (playlist: playlist),
                  ),
                _option(
                  icon: Icons.playlist_add_rounded,
                  label: '新建播放列表',
                  autofocus: television && playlists.isEmpty,
                  result: (playlist: null),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog();

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('新建播放列表'),
    content: DpadTextField(
      child: TextField(
        controller: _name,
        autofocus: true,
        decoration: const InputDecoration(labelText: '名称'),
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _submit, child: const Text('确定')),
    ],
  );
}
