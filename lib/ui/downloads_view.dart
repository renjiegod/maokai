import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../downloads/download_manager.dart';
import '../downloads/download_models.dart';
import '../downloads/offline_playback.dart';
import '../emby/emby.dart';
import 'app_controller.dart';
import 'episode_pages.dart';
import 'media_detail.dart' show openPlayer;
import 'media_widgets.dart' show episodeLabel;
import 'theme.dart';
import 'widgets.dart';

String formatBytes(num bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  if (unit == 0) return '${bytes.round()} B';
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

/// The title of a download: the movie, or the series and the episode.
String downloadTitle(DownloadTask task) => task.isEpisode
    ? [
        ?task.item.seriesName,
        episodeLabel(task.item, withName: true),
      ].where((part) => part.isNotEmpty).join(' · ')
    : task.item.name;

String? _percent(DownloadTask task) {
  final progress = task.progress;
  return progress == null ? null : '${(progress * 100).floor()}%';
}

/// Where a download stands, e.g. 下载中 · 45% · 2.1 MB/s.
String downloadStatus(DownloadTask task) => switch (task.state) {
  DownloadState.queued => '排队中',
  DownloadState.downloading => [
    '下载中',
    ?_percent(task),
    if (task.speed > 0) '${formatBytes(task.speed)}/s',
  ].join(' · '),
  DownloadState.paused => task.error ?? ['已暂停', ?_percent(task)].join(' · '),
  DownloadState.failed => task.error ?? '下载失败',
  DownloadState.completed => '已下载',
};

String _clock(Duration value) {
  String two(int number) => number.toString().padLeft(2, '0');
  final hours = value.inHours;
  final minutes = two(value.inMinutes % 60);
  final seconds = two(value.inSeconds % 60);
  return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
}

/// Plays a downloaded title from its file, with the other downloaded
/// episodes of its series as the queue. Needs no connection.
Future<void> openOfflinePlayer(
  BuildContext context, {
  required AppController controller,
  required EmbyAccount account,
  required DownloadTask task,
}) async {
  final downloads = controller.downloads;
  final path = task.filePath;
  if (path == null || !File(path).existsSync()) {
    if (context.mounted) showMessage(context, '下载的文件已不存在，请删除后重新下载。');
    return;
  }
  final session = await OfflinePlayback.session(downloads, task);
  if (!context.mounted) return;
  await openPlayer(
    context,
    controller: controller,
    account: account,
    item: session.item,
    queue: session.queue,
    startPosition: session.start,
    direct: OfflinePlayback(downloads, account),
  );
}

Future<bool> _confirmDelete(BuildContext context, DownloadTask task) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除下载'),
        content: Text('删除「${downloadTitle(task)}」的下载文件？删除后需要重新下载才能离线观看。'),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    ) ==
    true;

Future<void> _attempt(
  BuildContext context,
  String operation,
  Future<void> Function() action,
) async {
  try {
    await action();
  } catch (error, stack) {
    final failure = recordFailure(error, stack, operation: operation);
    if (context.mounted) showFailure(context, failure);
  }
}

/// The 已下载 entry on the 媒体库 page. It works without a connection.
class DownloadsEntry extends ConsumerStatefulWidget {
  const DownloadsEntry({
    super.key,
    required this.account,
    this.television = false,
  });

  final EmbyAccount account;
  final bool television;

  @override
  ConsumerState<DownloadsEntry> createState() => _DownloadsEntryState();
}

class _DownloadsEntryState extends ConsumerState<DownloadsEntry> {
  @override
  void initState() {
    super.initState();
    unawaited(ref.read(appControllerProvider).downloads.load());
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final downloads = controller.downloads;
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final completed = downloads.completed(widget.account.key);
        final active = downloads.tasks.where((task) => task.active).length;
        final summary = [
          if (active > 0) '正在下载 $active 项',
          if (completed.isNotEmpty)
            '${completed.length} 项 · ${formatBytes(completed.fold(0, (sum, task) => sum + task.storedBytes))}',
        ];
        return FocusCard(
          label: '已下载',
          radius: 14,
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => DownloadsPage(
                controller: controller,
                account: widget.account,
                television: widget.television,
              ),
            ),
          ),
          child: Container(
            color: MaokaiColors.panel,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                const Icon(
                  Icons.download_for_offline_rounded,
                  color: MaokaiColors.accent,
                  size: 30,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '已下载',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        summary.isEmpty
                            ? '下载影片后，没有网络也能观看'
                            : summary.join(' · '),
                        style: const TextStyle(color: MaokaiColors.muted),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: MaokaiColors.muted,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Downloaded titles to watch offline, and the download queue.
class DownloadsPage extends StatefulWidget {
  const DownloadsPage({
    super.key,
    required this.controller,
    required this.account,
    this.initialTab = 0,
    this.television = false,
  });

  final AppController controller;
  final EmbyAccount account;

  /// 0 for 已下载, 1 for 下载管理.
  final int initialTab;

  /// Puts the remote on the first title or task as the page opens.
  final bool television;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  final _backFocus = FocusNode(debugLabel: '下载返回');

  DownloadManager get _downloads => widget.controller.downloads;

  @override
  void initState() {
    super.initState();
    // Sends progress watched offline once the server can be reached.
    unawaited(_downloads.syncProgress());
  }

  @override
  void dispose() {
    _backFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _downloads,
    builder: (context, _) {
      final active = _downloads.tasks.where((task) => task.active).length;
      return DefaultTabController(
        length: 2,
        initialIndex: widget.initialTab,
        child: Scaffold(
          appBar: AppBar(
            leading:
                widget.television &&
                    ModalRoute.of(context)?.impliesAppBarDismissal == true
                ? IconButton(
                    focusNode: _backFocus,
                    autofocus:
                        widget.initialTab == 0 &&
                        _downloads.loaded &&
                        _downloads.completed(widget.account.key).isEmpty,
                    onPressed: () => Navigator.maybePop(context),
                    tooltip: MaterialLocalizations.of(context)
                        .backButtonTooltip,
                    icon: const BackButtonIcon(),
                  )
                : null,
            title: const Text('下载'),
            bottom: TabBar(
              tabs: [
                const Tab(text: '已下载'),
                Tab(text: active == 0 ? '下载管理' : '下载管理 · $active'),
              ],
            ),
          ),
          body: SafeArea(
            top: false,
            child: !_downloads.loaded
                ? _downloads.loadError == null
                      ? const Center(child: CircularProgressIndicator())
                      : RetryMessage(
                          error: _downloads.loadError,
                          retry: () => unawaited(_downloads.reload()),
                        )
                : TabBarView(
                    children: [
                      _OfflineLibrary(
                        controller: widget.controller,
                        account: widget.account,
                        autofocus: widget.television && widget.initialTab == 0,
                        emptyFocus: widget.television ? _backFocus : null,
                      ),
                      _DownloadQueue(
                        controller: widget.controller,
                        account: widget.account,
                        autofocus: widget.television && widget.initialTab == 1,
                      ),
                    ],
                  ),
          ),
        ),
      );
    },
  );
}

class _OfflineLibrary extends StatelessWidget {
  const _OfflineLibrary({
    required this.controller,
    required this.account,
    required this.autofocus,
    required this.emptyFocus,
  });

  final AppController controller;
  final EmbyAccount account;
  final bool autofocus;
  final FocusNode? emptyFocus;

  Future<void> _delete(BuildContext context, DownloadTask task) async {
    if (!await _confirmDelete(context, task) || !context.mounted) return;
    final downloads = controller.downloads;
    await _attempt(context, '删除下载', () => downloads.remove(task));
    if (emptyFocus case final FocusNode focus
        when focus.context != null &&
            context.mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            DefaultTabController.of(context).index == 0 &&
            downloads.completed(account.key).isEmpty) {
      focus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final downloads = controller.downloads;
    final completed = downloads.completed(account.key);
    if (completed.isEmpty) {
      return const PageMessage(
        icon: Icons.download_for_offline_outlined,
        title: '还没有下载的影片',
        description: '在电影或剧集的详情页点「下载」，下载完成后没有网络也能观看。',
      );
    }
    final groups = <String, List<DownloadTask>>{};
    for (final task in completed) {
      final key = task.isEpisode
          ? 'series:${task.item.seriesId ?? task.item.seriesName}'
          : 'item:${task.itemId}';
      groups.putIfAbsent(key, () => []).add(task);
    }
    DateTime newest(List<DownloadTask> group) => group
        .map((task) => task.updatedAt)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    final ordered = groups.values.toList()
      ..sort((a, b) => newest(b).compareTo(newest(a)));
    final gutter = pageGutter(context, false);
    final total = completed.fold(0, (sum, task) => sum + task.storedBytes);
    return ListView(
      padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 32),
      children: [
        Text(
          '${completed.length} 项 · 共 ${formatBytes(total)} · 没有网络也能观看',
          style: const TextStyle(color: MaokaiColors.muted),
        ),
        const SizedBox(height: 12),
        for (final (index, group) in ordered.indexed) ...[
          _OfflineGroup(
            controller: controller,
            account: account,
            tasks: group..sort(OfflinePlayback.compareEpisodes),
            autofocus: autofocus && index == 0,
            onDelete: (task) => _delete(context, task),
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}

/// A movie, or a series with its downloaded episodes.
class _OfflineGroup extends StatelessWidget {
  const _OfflineGroup({
    required this.controller,
    required this.account,
    required this.tasks,
    required this.autofocus,
    required this.onDelete,
  });

  final AppController controller;
  final EmbyAccount account;
  final List<DownloadTask> tasks;
  final ValueChanged<DownloadTask> onDelete;

  /// Focuses the movie, or the first episode.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final first = tasks.first;
    final series = first.isEpisode;
    final size = tasks.fold(0, (sum, task) => sum + task.storedBytes);
    final heading = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _LocalArtwork(
          path: tasks
              .map((task) => task.posterPath)
              .firstWhere((path) => path != null, orElse: () => null),
          width: 64,
          height: 96,
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                series
                    ? first.item.seriesName ?? first.item.name
                    : first.item.name,
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                [
                  if (series) '${tasks.length} 集',
                  if (!series && first.item.productionYear != null)
                    '${first.item.productionYear}',
                  formatBytes(size),
                  if (!series) ?_watched(first),
                ].join(' · '),
                style: const TextStyle(color: MaokaiColors.muted),
              ),
            ],
          ),
        ),
      ],
    );
    return Material(
      color: MaokaiColors.panel,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: MaokaiColors.border),
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The buttons sit beside the row's tap target rather than in
            // it, so a remote can move right onto them.
            if (series)
              heading
            else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: InkWell(
                      autofocus: autofocus,
                      onTap: () => _play(context, first),
                      child: heading,
                    ),
                  ),
                  ..._actions(context, first),
                ],
              ),
            if (series) ...[
              const SizedBox(height: 8),
              EpisodePages(
                key: ValueKey(first.item.seriesId ?? first.item.seriesName),
                items: [for (final task in tasks) task.item],
                builder: (context, start, end) => Column(
                  children: [
                    for (final (index, task)
                        in tasks.getRange(start, end).indexed)
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              autofocus: autofocus && index == 0,
                              onTap: () => _play(context, task),
                              borderRadius: BorderRadius.circular(9),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 6,
                                ),
                                child: Row(
                                  children: [
                                    _LocalArtwork(
                                      path: task.thumbPath ?? task.posterPath,
                                      width: 96,
                                      height: 54,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            episodeLabel(
                                              task.item,
                                              withName: true,
                                            ),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            [
                                              formatBytes(task.storedBytes),
                                              ?_watched(task),
                                            ].join(' · '),
                                            style: const TextStyle(
                                              color: MaokaiColors.muted,
                                              fontSize: 12.5,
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
                          ..._actions(context, task),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String? _watched(DownloadTask task) {
    final state = controller.downloads.resumeState(task);
    if (state.played && state.positionTicks == 0) return '已看完';
    if (state.positionTicks <= 0) return null;
    return '看到 ${_clock(Duration(microseconds: state.positionTicks ~/ 10))}';
  }

  List<Widget> _actions(BuildContext context, DownloadTask task) => [
    IconButton(
      tooltip: '播放',
      onPressed: () => _play(context, task),
      icon: const Icon(Icons.play_arrow_rounded),
    ),
    IconButton(
      tooltip: '删除',
      onPressed: () => onDelete(task),
      icon: const Icon(Icons.delete_outline_rounded),
    ),
  ];

  Future<void> _play(BuildContext context, DownloadTask task) =>
      openOfflinePlayer(
        context,
        controller: controller,
        account: account,
        task: task,
      );
}

class _DownloadQueue extends StatelessWidget {
  const _DownloadQueue({
    required this.controller,
    required this.account,
    required this.autofocus,
  });

  final AppController controller;
  final EmbyAccount account;

  /// Focuses the first task's first button.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final downloads = controller.downloads;
    final tasks = downloads.tasks.where((task) => task.listed).toList();
    final gutter = pageGutter(context, false);
    final canPause = tasks.any((task) => task.active);
    final canResume = tasks.any(
      (task) =>
          task.state == DownloadState.paused ||
          task.state == DownloadState.failed,
    );
    final canClear = tasks.any((task) => task.completed);
    return ListView(
      padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 32),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: canPause ? downloads.pauseAll : null,
              icon: const Icon(Icons.pause_rounded),
              label: const Text('全部暂停'),
            ),
            OutlinedButton.icon(
              onPressed: canResume ? downloads.resumeAll : null,
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('全部开始'),
            ),
            OutlinedButton.icon(
              onPressed: canClear ? downloads.clearCompleted : null,
              icon: const Icon(Icons.done_all_rounded),
              label: const Text('清除已完成'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (tasks.isEmpty)
          const PageMessage(
            icon: Icons.download_outlined,
            title: '没有下载任务',
            description: '下载中的影片会显示在这里。',
          ),
        for (final (index, task) in tasks.indexed) ...[
          _QueueRow(
            controller: controller,
            account: account,
            task: task,
            first: index == 0,
            autofocus: autofocus && index == 0,
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    required this.controller,
    required this.account,
    required this.task,
    required this.first,
    this.autofocus = false,
  });

  final AppController controller;
  final EmbyAccount account;
  final DownloadTask task;
  final bool first;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final downloads = controller.downloads;
    final state = task.state;
    final total = task.totalBytes;
    final failed = state == DownloadState.failed;
    return Material(
      color: MaokaiColors.panel,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: MaokaiColors.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
        child: Row(
          children: [
            _LocalArtwork(path: task.posterPath, width: 44, height: 66),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    downloadTitle(task),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    downloadStatus(task),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: failed
                          ? Theme.of(context).colorScheme.error
                          : MaokaiColors.muted,
                    ),
                  ),
                  if (!task.completed) ...[
                    const SizedBox(height: 7),
                    LinearProgressIndicator(
                      value: state == DownloadState.downloading
                          ? task.progress
                          : task.progress ?? 0,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    total == null
                        ? formatBytes(task.receivedBytes)
                        : task.completed
                        ? formatBytes(total)
                        : '${formatBytes(task.receivedBytes)} / ${formatBytes(total)}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: MaokaiColors.muted,
                    ),
                  ),
                ],
              ),
            ),
            if (task.active)
              IconButton(
                autofocus: autofocus,
                tooltip: '暂停',
                onPressed: () => downloads.pause(task),
                icon: const Icon(Icons.pause_rounded),
              )
            else if (state == DownloadState.paused)
              IconButton(
                autofocus: autofocus,
                tooltip: '继续',
                onPressed: () => downloads.resume(task),
                icon: const Icon(Icons.play_arrow_rounded),
              )
            else if (failed)
              IconButton(
                autofocus: autofocus,
                tooltip: '重试',
                onPressed: () => downloads.resume(task),
                icon: const Icon(Icons.refresh_rounded),
              )
            else if (task.accountKey == account.key)
              IconButton(
                autofocus: autofocus,
                tooltip: '播放',
                onPressed: () => openOfflinePlayer(
                  context,
                  controller: controller,
                  account: account,
                  task: task,
                ),
                icon: const Icon(Icons.play_arrow_rounded),
              ),
            if (!first &&
                (state == DownloadState.queued ||
                    state == DownloadState.paused))
              IconButton(
                tooltip: '移到最前',
                onPressed: () => downloads.moveToFront(task),
                icon: const Icon(Icons.vertical_align_top_rounded),
              ),
            IconButton(
              tooltip: '删除',
              onPressed: () async {
                if (task.completed &&
                    (!await _confirmDelete(context, task) ||
                        !context.mounted)) {
                  return;
                }
                await _attempt(context, '删除下载', () => downloads.remove(task));
              },
              icon: const Icon(Icons.delete_outline_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

/// Artwork saved with a download.
class _LocalArtwork extends StatelessWidget {
  const _LocalArtwork({
    required this.path,
    required this.width,
    required this.height,
  });

  final String? path;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    const placeholder = ColoredBox(
      color: MaokaiColors.raised,
      child: Center(
        child: Icon(Icons.movie_outlined, color: MaokaiColors.muted),
      ),
    );
    final file = path;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: width,
        height: height,
        child: file == null
            ? placeholder
            : Image.file(
                File(file),
                fit: BoxFit.cover,
                cacheWidth: (width * 3).round(),
                errorBuilder: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}

/// The download action of a movie or episode on its detail page.
class DownloadButton extends StatefulWidget {
  const DownloadButton({
    super.key,
    required this.controller,
    required this.account,
    required this.item,
    this.mediaSourceId,
    this.television = false,
  });

  final AppController controller;
  final EmbyAccount account;
  final EmbyItem item;

  /// The version shown on the page; the first one when null.
  final String? mediaSourceId;
  final bool television;

  @override
  State<DownloadButton> createState() => _DownloadButtonState();
}

class _DownloadButtonState extends State<DownloadButton> {
  DownloadManager get _downloads => widget.controller.downloads;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_remember());
  }

  @override
  void didUpdateWidget(DownloadButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item != widget.item) unawaited(_remember());
  }

  /// The page has the server's current progress; offline playback compares
  /// its own progress with it. The server is reachable, so progress watched
  /// offline is sent now too.
  Future<void> _remember() async {
    await _downloads.load();
    await _downloads.rememberServerState(widget.account, widget.item);
    unawaited(_downloads.syncProgress());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _downloads,
    builder: (context, _) {
      final task = _downloads.task(widget.account.key, widget.item.id);
      final (icon, label) = switch (task?.state) {
        null => (Icons.download_rounded, '下载'),
        DownloadState.queued => (Icons.schedule_rounded, '排队中'),
        DownloadState.downloading => (
          Icons.downloading_rounded,
          ['下载中', ?_percent(task!)].join(' '),
        ),
        DownloadState.paused => (
          Icons.pause_circle_outline_rounded,
          task!.waitingForNetwork ? '等待网络' : '已暂停',
        ),
        DownloadState.failed => (Icons.error_outline_rounded, '下载失败'),
        DownloadState.completed => (Icons.download_done_rounded, '已下载'),
      };
      // Stays enabled while busy, so a remote keeps its place on it.
      return OutlinedButton.icon(
        onPressed: () => _pressed(task),
        icon: Icon(icon),
        label: Text(label),
      );
    },
  );

  Future<void> _pressed(DownloadTask? task) async {
    if (_busy) return;
    if (task == null) {
      setState(() => _busy = true);
      await _attempt(
        context,
        '添加下载',
        () => _downloads.enqueue(
          widget.account,
          widget.item,
          mediaSourceId: widget.mediaSourceId,
        ),
      );
      if (mounted) setState(() => _busy = false);
      return;
    }
    final options = switch (task.state) {
      DownloadState.completed => [
        (id: 'offline', icon: Icons.offline_pin_rounded, label: '播放离线副本'),
        (id: 'delete', icon: Icons.delete_outline_rounded, label: '删除'),
      ],
      DownloadState.failed => [
        (id: 'resume', icon: Icons.refresh_rounded, label: '重试'),
        (id: 'delete', icon: Icons.close_rounded, label: '取消下载'),
        (id: 'manage', icon: Icons.download_rounded, label: '下载管理'),
      ],
      DownloadState.paused when !task.waitingForNetwork => [
        (id: 'resume', icon: Icons.play_arrow_rounded, label: '继续下载'),
        (id: 'delete', icon: Icons.close_rounded, label: '取消下载'),
        (id: 'manage', icon: Icons.download_rounded, label: '下载管理'),
      ],
      _ => [
        (id: 'pause', icon: Icons.pause_rounded, label: '暂停'),
        (id: 'delete', icon: Icons.close_rounded, label: '取消下载'),
        (id: 'manage', icon: Icons.download_rounded, label: '下载管理'),
      ],
    };
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(downloadTitle(task)),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              downloadStatus(task),
              style: const TextStyle(color: MaokaiColors.muted),
            ),
          ),
          for (final (index, option) in options.indexed)
            ListTile(
              autofocus: index == 0,
              leading: Icon(option.icon),
              title: Text(option.label),
              onTap: () => Navigator.pop(context, option.id),
            ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'offline':
        await openOfflinePlayer(
          context,
          controller: widget.controller,
          account: widget.account,
          task: task,
        );
      case 'delete':
        if (task.completed && !await _confirmDelete(context, task)) return;
        if (!mounted) return;
        await _attempt(context, '删除下载', () => _downloads.remove(task));
      case 'pause':
        await _downloads.pause(task);
      case 'resume':
        await _downloads.resume(task);
      case 'manage':
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => DownloadsPage(
              controller: widget.controller,
              account: widget.account,
              initialTab: 1,
              television: widget.television,
            ),
          ),
        );
    }
  }
}

/// 下载本季 on a series page: queues the season's episodes that are not
/// downloaded yet.
class SeasonDownloadButton extends StatefulWidget {
  const SeasonDownloadButton({
    super.key,
    required this.controller,
    required this.account,
    required this.episodes,
  });

  final AppController controller;
  final EmbyAccount account;
  final List<EmbyItem> episodes;

  @override
  State<SeasonDownloadButton> createState() => _SeasonDownloadButtonState();
}

class _SeasonDownloadButtonState extends State<SeasonDownloadButton> {
  DownloadManager get _downloads => widget.controller.downloads;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_downloads.load());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _downloads,
    builder: (context, _) {
      final playable = widget.episodes.where(
        (episode) => episode.isPlayable && !episode.isVirtual,
      );
      final tasks = [
        for (final episode in playable)
          _downloads.task(widget.account.key, episode.id),
      ];
      final missing = tasks.where((task) => task == null).length;
      final label = tasks.isEmpty || missing > 0
          ? '下载本季'
          : tasks.every((task) => task!.completed)
          ? '本季已下载'
          : '本季下载中';
      return TextButton.icon(
        onPressed: _busy || missing == 0 ? null : _download,
        icon: const Icon(Icons.download_rounded),
        label: Text(label),
      );
    },
  );

  Future<void> _download() async {
    setState(() => _busy = true);
    await _attempt(context, '下载本季', () async {
      final added = await _downloads.enqueueAll(
        widget.account,
        widget.episodes,
      );
      if (mounted) showMessage(context, '已将 $added 集加入下载');
    });
    if (mounted) setState(() => _busy = false);
  }
}

/// Download settings: how many at once, space used, and deleting everything.
class DownloadSettings extends StatefulWidget {
  const DownloadSettings({super.key, required this.controller});

  final AppController controller;

  @override
  State<DownloadSettings> createState() => _DownloadSettingsState();
}

class _DownloadSettingsState extends State<DownloadSettings> {
  DownloadManager get _downloads => widget.controller.downloads;

  @override
  void initState() {
    super.initState();
    unawaited(_downloads.load());
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除全部下载'),
        content: const Text('删除所有下载的影片、海报和字幕？正在进行的下载也会取消。'),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _attempt(context, '清除全部下载', _downloads.clearAll);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _downloads,
    builder: (context, _) => Column(
      children: [
        ControlRow(
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('同时下载'),
            trailing: DropdownButton<int>(
              value: _downloads.concurrency,
              onChanged: (value) {
                if (value != null) unawaited(_downloads.setConcurrency(value));
              },
              items: [
                for (
                  var count = 1;
                  count <= DownloadManager.maxConcurrency;
                  count++
                )
                  DropdownMenuItem(value: count, child: Text('$count 个')),
              ],
            ),
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('已用空间'),
          trailing: Text(
            formatBytes(_downloads.usedBytes),
            style: const TextStyle(color: MaokaiColors.muted),
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('清除全部下载'),
          subtitle: const Text('删除所有下载的影片和字幕'),
          trailing: OutlinedButton(
            onPressed: _downloads.tasks.isEmpty ? null : _clear,
            child: const Text('清除'),
          ),
        ),
      ],
    ),
  );
}
