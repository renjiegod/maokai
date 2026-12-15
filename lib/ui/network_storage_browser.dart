import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../storage/natural_sort.dart';
import '../storage/network_storage.dart';
import '../storage/storage_client.dart';
import '../storage/storage_models.dart';
import '../storage/storage_playback.dart';
import 'app_controller.dart';
import 'media_detail.dart';
import 'storage_prompts.dart';
import 'theme.dart';
import 'widgets.dart';

/// Opens the player for a share's video; tests replace it.
typedef StoragePlayer = Future<void> Function(
  BuildContext context,
  EmbyItem item,
  List<EmbyItem> queue,
  StorageDirectPlayback playback,
);

/// Browses one share: folders first in natural order, videos with their
/// sizes, other files on request. Back goes up a folder.
class StorageBrowserPage extends StatefulWidget {
  const StorageBrowserPage({
    super.key,
    required this.storage,
    required this.connection,
    required this.controller,
    required this.account,
    required this.television,
    this.play,
    this.sessionPassword,
    this.initialVideo,
  });

  final NetworkStorage storage;
  final StorageConnection connection;
  final AppController controller;
  final EmbyAccount account;
  final bool television;
  final StoragePlayer? play;

  /// Reopen a video from local history using a fresh directory listing.
  final EmbyItem? initialVideo;

  /// Password for a temporary nearby share, kept only while this page is open.
  final String? sessionPassword;

  @override
  State<StorageBrowserPage> createState() => _StorageBrowserPageState();
}

class _StorageBrowserPageState extends State<StorageBrowserPage>
    with StoragePromptDialogs {
  // Folder passwords are asked for over this page, also while the player is
  // open on top of it.
  late final Future<StorageClient> _client = _connect();

  Future<StorageClient> _connect() async {
    if (widget.sessionPassword case final password?) {
      return widget.storage.connect(widget.connection, password, prompts: this);
    }
    return widget.storage.open(widget.connection, prompts: this);
  }

  final _cache = <String, List<StorageEntry>>{};
  String _path = '/';
  late Future<List<StorageEntry>> _listing;
  bool _showAll = false;
  bool _launching = false;

  /// The folder to focus after going up, so the remote stays in place.
  String? _focusName;

  StorageConnection get _connection => widget.connection;

  @override
  void initState() {
    super.initState();
    final video = widget.initialVideo;
    if (video?.path != null) _path = parentStoragePath(video!.path!);
    _load();
    if (video != null) unawaited(_replay(video));
  }

  Future<void> _replay(EmbyItem video) async {
    final listing = _listing;
    try {
      final entries = await listing;
      if (!mounted ||
          listing != _listing ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final file = entries
          .where(
            (e) => e.isVideo && storageItemId(_connection, e.path) == video.id,
          )
          .firstOrNull;
      if (file == null) {
        showMessage(context, '这个视频已移走或删除。');
        return;
      }
      await _play(file, entries);
    } catch (_) {
      // The folder renders listing errors and offers retry.
      if (mounted && _cache.containsKey(_path)) {
        showMessage(context, '打开视频失败，请重试。');
      }
    }
  }

  @override
  void dispose() {
    unawaited(
      _client.then((client) => client.close()).catchError((Object _) {}),
    );
    super.dispose();
  }

  void _load({bool refresh = false}) {
    final path = _path;
    final cached = refresh ? null : _cache[path];
    if (cached != null) {
      _listing = Future.value(cached);
      return;
    }
    _listing = () async {
      try {
        final client = await _client;
        final entries = sortStorageEntries(await client.list(path));
        _cache[path] = entries;
        return entries;
      } catch (error, stack) {
        throw recordFailure(
          error,
          stack,
          operation: '浏览网络存储',
          context: {'protocol': _connection.protocol.name},
        );
      }
    }();
  }

  void _go(String path, {String? focus}) => setState(() {
    _path = normalizeStoragePath(path);
    _focusName = focus;
    _load();
  });

  void _up() {
    final segments = storageSegments(_path);
    if (segments.isEmpty) return;
    _go(parentStoragePath(_path), focus: segments.last);
  }

  Future<void> _refresh() {
    setState(() => _load(refresh: true));
    return _listing.then((_) {}, onError: (Object _) {});
  }

  bool _visible(StorageEntry entry) =>
      _showAll || (entry.isDirectory ? !entry.isHidden : entry.isVideo);

  Future<void> _play(StorageEntry video, List<StorageEntry> entries) async {
    if (_launching) return;
    _launching = true;
    try {
      final client = await _client;
      final playback = StorageDirectPlayback(
        connection: _connection,
        client: client,
        entries: entries,
      );
      final store = widget.controller.store;
      final positions = <String, int>{};
      await Future.wait([
        for (final entry in playback.videos)
          () async {
            final id = storageItemId(_connection, entry.path);
            try {
              final ticks = await store.resumePoint(widget.account, id);
              if (ticks != null && ticks > 0) positions[id] = ticks;
            } catch (_) {
              // Starting from the beginning is fine.
            }
          }(),
      ]);
      final queue = playback.queue(positions);
      final id = storageItemId(_connection, video.path);
      final item = queue.firstWhere((entry) => entry.id == id);
      if (!mounted) return;
      try {
        await (widget.play ?? _openPlayer)(context, item, queue, playback);
      } finally {
        await playback.close();
      }
    } finally {
      _launching = false;
    }
  }

  Future<void> _openPlayer(
    BuildContext context,
    EmbyItem item,
    List<EmbyItem> queue,
    StorageDirectPlayback playback,
  ) => openPlayer(
    context,
    controller: widget.controller,
    account: widget.account,
    item: item,
    queue: queue,
    direct: playback,
  );

  @override
  Widget build(BuildContext context) {
    final atRoot = _path == '/';
    return PopScope(
      canPop: atRoot,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _up();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_connection.title),
          actions: [
            IconButton(
              tooltip: _showAll ? '只显示视频' : '显示所有文件',
              isSelected: _showAll,
              onPressed: () => setState(() => _showAll = !_showAll),
              icon: const Icon(Icons.filter_alt_outlined),
              selectedIcon: const Icon(Icons.filter_alt_off_outlined),
            ),
            IconButton(
              tooltip: '刷新',
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: FocusTraversalGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _breadcrumb(),
                Expanded(
                  child: FutureBuilder<List<StorageEntry>>(
                    key: ValueKey(_path),
                    future: _listing,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return RetryMessage(
                          error: snapshot.error,
                          retry: () => setState(() => _load(refresh: true)),
                        );
                      }
                      final entries = snapshot.data;
                      if (entries == null) {
                        return const Center(
                          child: CircularProgressIndicator(
                            semanticsLabel: '正在读取文件夹',
                          ),
                        );
                      }
                      return _list(entries);
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _breadcrumb() {
    final segments = storageSegments(_path);
    final gutter = pageGutter(context, widget.television);
    final crumbs = [
      (label: _connection.title, path: '/'),
      for (var i = 0; i < segments.length; i++)
        (label: segments[i], path: '/${segments.take(i + 1).join('/')}'),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: true,
      padding: EdgeInsets.fromLTRB(gutter - 6, 0, gutter - 6, 6),
      child: Row(
        children: [
          for (final (index, crumb) in crumbs.indexed) ...[
            if (index > 0)
              const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: MaokaiColors.muted,
              ),
            TextButton(
              onPressed: index == crumbs.length - 1
                  ? null
                  : () => _go(crumb.path, focus: crumbs[index + 1].label),
              child: Text(
                crumb.label,
                style: TextStyle(
                  color: index == crumbs.length - 1
                      ? MaokaiColors.foreground
                      : MaokaiColors.muted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _list(List<StorageEntry> entries) {
    final visible = entries.where(_visible).toList();
    final hidden = entries.length - visible.length;
    if (visible.isEmpty) {
      return PageMessage(
        icon: Icons.folder_open_outlined,
        title: entries.isEmpty ? '这个文件夹是空的' : '这里没有视频',
        description: hidden > 0 ? '有 $hidden 个其他文件已隐藏。' : null,
        action: hidden > 0
            ? OutlinedButton(
                autofocus: widget.television,
                onPressed: () => setState(() => _showAll = true),
                child: const Text('显示所有文件'),
              )
            : null,
      );
    }
    final focusIndex = switch (visible.indexWhere(
      (entry) => entry.name == _focusName,
    )) {
      -1 => 0,
      final index => index,
    };
    final gutter = pageGutter(context, widget.television);
    final videos = visible.where((entry) => entry.isVideo).length;
    final folders = visible.where((entry) => entry.isDirectory).length;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        key: PageStorageKey('storage:$_path'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 34),
        itemCount: visible.length + 1,
        itemBuilder: (context, index) {
          if (index == visible.length) {
            return Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                [
                  if (folders > 0) '$folders 个文件夹',
                  if (videos > 0) '$videos 个视频',
                  if (hidden > 0) '$hidden 个文件已隐藏',
                ].join(' · '),
                textAlign: TextAlign.center,
                style: const TextStyle(color: MaokaiColors.muted, fontSize: 12),
              ),
            );
          }
          final entry = visible[index];
          return Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: _row(
              entry,
              entries,
              autofocus: widget.television && index == focusIndex,
            ),
          );
        },
      ),
    );
  }

  Widget _row(
    StorageEntry entry,
    List<StorageEntry> entries, {
    required bool autofocus,
  }) {
    final details = [
      if (!entry.isDirectory) ?storageSizeLabel(entry.size),
      if (entry.modified case final modified?) _date(modified.toLocal()),
    ].join(' · ');
    final (icon, color) = entry.isDirectory
        ? (Icons.folder_rounded, MaokaiColors.accent)
        : entry.isVideo
        ? (Icons.movie_outlined, MaokaiColors.accent)
        : entry.isSubtitle
        ? (Icons.subtitles_outlined, MaokaiColors.muted)
        : (Icons.insert_drive_file_outlined, MaokaiColors.muted);
    final VoidCallback? onTap = entry.isDirectory
        ? () => _go(entry.path)
        : entry.isVideo
        ? () => unawaited(_play(entry, entries))
        : null;
    return FocusCard(
      key: ValueKey(entry.path),
      television: widget.television,
      autofocus: autofocus,
      radius: 10,
      label: entry.name,
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 12,
          vertical: widget.television ? 12 : 10,
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: onTap == null
                          ? MaokaiColors.muted
                          : MaokaiColors.foreground,
                    ),
                  ),
                  if (details.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      details,
                      style: const TextStyle(
                        color: MaokaiColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (entry.isDirectory)
              const Icon(
                Icons.chevron_right_rounded,
                color: MaokaiColors.muted,
              ),
            if (entry.isVideo)
              const Icon(
                Icons.play_circle_outline_rounded,
                color: MaokaiColors.muted,
              ),
          ],
        ),
      ),
    );
  }

  static String _date(DateTime value) =>
      '${value.year}-${_two(value.month)}-${_two(value.day)}';

  static String _two(int value) => value.toString().padLeft(2, '0');
}

/// `1.4 GB`, `700 MB`, `12 KB` or `512 B`.
String? storageSizeLabel(int? bytes) {
  if (bytes == null || bytes < 0) return null;
  const kib = 1024;
  const mib = kib * 1024;
  const gib = mib * 1024;
  if (bytes >= gib) return '${(bytes / gib).toStringAsFixed(1)} GB';
  if (bytes >= mib) {
    return '${(bytes / mib).toStringAsFixed(bytes >= 100 * mib ? 0 : 1)} MB';
  }
  if (bytes >= kib) return '${(bytes / kib).toStringAsFixed(0)} KB';
  return '$bytes B';
}
