import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../playback/playback_plan.dart';
import '../playback/player_panels.dart' show playerClock;
import 'downloads_view.dart';
import 'media_widgets.dart';
import 'navigation.dart';
import 'network_storage_browser.dart';
import 'network_storage_view.dart';
import 'theme.dart';
import 'widgets.dart';

Future<void> openWatchHistory(BuildContext context, BrowseScope scope) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => WatchHistoryPage(scope: scope)),
    );

typedef _Timeline = ({List<String> days, Map<String, List<WatchEntry>> groups});

class WatchHistoryPage extends StatefulWidget {
  const WatchHistoryPage({super.key, required this.scope});

  final BrowseScope scope;

  @override
  State<WatchHistoryPage> createState() => _WatchHistoryPageState();
}

class _WatchHistoryPageState extends State<WatchHistoryPage> {
  BrowseScope get _scope => widget.scope;
  EmbyStore get _store => _scope.controller.store;
  EmbyAccount get _account => _scope.account;
  static const _pageSize = 7;
  int _limit = _pageSize;
  String? _filter;
  CancelToken? _import;
  bool _opening = false;
  late Future<_Timeline> _timeline = _load();

  @override
  void dispose() {
    _import?.cancel();
    super.dispose();
  }

  Future<_Timeline> _load() async {
    final days = await _store.watchDays(_account);
    final groups = <String, List<WatchEntry>>{};
    if (days.isNotEmpty) {
      final day = days.contains(_filter) ? _filter : null;
      final entries = await _store.watchHistory(
        _account,
        from: day ?? days.take(_limit).last,
        through: day ?? days.first,
      );
      for (final entry in entries) {
        (groups[entry.day] ??= []).add(entry);
      }
    }
    return (days: days, groups: groups);
  }

  void _refresh() => setState(() {
    _timeline = _load();
  });

  void _select(String? day) {
    _filter = day;
    _limit = _pageSize;
    _refresh();
  }

  Future<void> _calendar(List<String> days) async {
    final available = days.toSet();
    final date = await showDatePicker(
      context: context,
      helpText: '选择有观看记录的日期',
      firstDate: DateTime.parse(days.last),
      lastDate: DateTime.parse(days.first),
      initialDate: DateTime.parse(
        available.contains(_filter) ? _filter! : days.first,
      ),
      selectableDayPredicate: (date) =>
          available.contains(WatchEntry.dateKey(date)),
    );
    if (mounted && date != null) _select(WatchEntry.dateKey(date));
  }

  Future<bool> _confirm(String title, String message, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _remove([WatchEntry? entry]) async {
    final all = entry == null;
    if (!await _confirm(
          all ? '清空观看历史？' : '移除这条记录？',
          all
              ? '清空本机当前账号的所有日期记录。Emby 的观看状态和续播进度会保留。'
              : '仅移除 ${entry.day} 的「${entry.item.name}」，其他日期和续播进度会保留。',
          all ? '清空' : '移除',
        ) ||
        !mounted) {
      return;
    }
    try {
      await _store.removeWatchHistory(_account, entry: entry);
      if (!mounted) return;
      if (all ||
          _filter != null && (await _timeline).groups[_filter]?.length == 1) {
        _filter = null;
      }
      if (mounted) _refresh();
    } catch (_) {
      if (mounted) showMessage(context, '删除失败，请重试。');
    }
  }

  Future<void> _importRecent() async {
    if (_import != null ||
        !await _confirm(
          '从 Emby 导入',
          '读取最近 200 部影片和单集。每部只能补入服务器保留的最后一次播放日期，不会覆盖本机记录。',
          '导入',
        ) ||
        !mounted) {
      return;
    }
    final token = CancelToken();
    setState(() => _import = token);
    try {
      final page = await _scope.api.browse(
        _account,
        const EmbyQuery(
          includeTypes: ['Movie', 'Episode', 'Video'],
          sortBy: ['DatePlayed'],
          descending: true,
          isFolder: false,
        ),
        limit: 200,
        cancelToken: token,
      );
      if (!mounted) return;
      final count = await _store.importWatchHistory(_account, page.items);
      if (!mounted) return;
      _select(null);
      showMessage(context, count == 0 ? '没有可补入的新记录' : '已导入 $count 条记录');
    } catch (_) {
      if (mounted) showMessage(context, '导入失败，请检查 Emby 连接后重试。');
    } finally {
      if (mounted) setState(() => _import = null);
    }
  }

  Future<void> _open(WatchEntry entry) async {
    if (_opening) return;
    _opening = true;
    try {
      final item = entry.item;
      if (entry.storageId case final id?) {
        final storage = ProviderScope.containerOf(
          context,
          listen: false,
        ).read(networkStorageProvider);
        final shares = await storage.repository.connections();
        if (!mounted) return;
        final share = shares.where((s) => s.id == id).firstOrNull;
        if (share == null || !storage.supports(share)) {
          showMessage(context, '原网络存储不可用。');
          return;
        }
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => StorageBrowserPage(
              storage: storage,
              connection: share,
              controller: _scope.controller,
              account: _account,
              television: _scope.television,
              initialVideo: item,
            ),
          ),
        );
        return;
      }
      if (entry.downloaded) {
        final downloads = _scope.controller.downloads;
        await downloads.load();
        if (!mounted) return;
        final task = downloads.task(_account.key, item.id);
        if (task != null && task.completed) {
          await openOfflinePlayer(
            context,
            controller: _scope.controller,
            account: _account,
            task: task,
          );
          return;
        }
      }
      if (mounted) await openItem(context, _scope, item);
    } catch (_) {
      if (mounted) showMessage(context, '无法打开这条记录，请重试。');
    } finally {
      _opening = false;
      if (mounted) _refresh();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Timeline>(
    future: _timeline,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final days = data?.days ?? const <String>[];
      final filtered = days.contains(_filter);
      return Scaffold(
        appBar: AppBar(
          title: const Text('观看历史'),
          actions: [
            if (days.isNotEmpty)
              IconButton(
                tooltip: '按日期查看',
                onPressed: () => _calendar(days),
                icon: const Icon(Icons.calendar_month_outlined),
              ),
            PopupMenuButton<String>(
              tooltip: '管理观看历史',
              onSelected: (action) =>
                  action == 'import' ? _importRecent() : _remove(),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'import',
                  enabled: _import == null,
                  child: const Text('从 Emby 导入'),
                ),
                if (days.isNotEmpty)
                  PopupMenuItem(
                    value: 'clear',
                    enabled: _import == null,
                    child: const Text('清空观看历史'),
                  ),
              ],
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              if (_import != null) const LinearProgressIndicator(),
              if (filtered)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => _select(null),
                    icon: const Icon(Icons.clear),
                    label: const Text('显示全部日期'),
                  ),
                ),
              Expanded(
                child: snapshot.hasError
                    ? RetryMessage(error: snapshot.error, retry: _refresh)
                    : data == null
                    ? const Center(child: CircularProgressIndicator())
                    : days.isEmpty
                    ? Center(
                        child: SingleChildScrollView(
                          child: PageMessage(
                            icon: Icons.history_rounded,
                            title: '还没有观看历史',
                            description: '播放后会按天保存在本机，只有当前账号可见。',
                            action: OutlinedButton.icon(
                              autofocus: _scope.television,
                              onPressed: _import == null ? _importRecent : null,
                              icon: const Icon(Icons.cloud_download_outlined),
                              label: const Text('从 Emby 导入'),
                            ),
                          ),
                        ),
                      )
                    : _list(data, filtered),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _list(_Timeline data, bool filtered) {
    final groups = data.groups.entries.toList();
    final more = !filtered && data.days.length > groups.length;
    final gutter = pageGutter(context, _scope.television);
    return ListView.builder(
      key: ValueKey(_filter),
      padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 32),
      itemCount: groups.length + (more ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == groups.length) {
          return Center(
            child: OutlinedButton(
              onPressed: () {
                _limit += _pageSize;
                _refresh();
              },
              child: const Text('查看更早的记录'),
            ),
          );
        }
        final group = groups[index];
        final date = DateTime.parse(group.key);
        final now = DateTime.now();
        final yesterday = DateTime(now.year, now.month, now.day - 1);
        final when = DateUtils.isSameDay(date, now)
            ? '今天'
            : DateUtils.isSameDay(date, yesterday)
            ? '昨天'
            : '星期${"一二三四五六日"[date.weekday - 1]}';
        return Padding(
          padding: const EdgeInsets.only(bottom: 26),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(when, style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      group.key,
                      style: const TextStyle(color: MaokaiColors.muted),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '${group.value.length} 条',
                    style: const TextStyle(color: MaokaiColors.accent),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, bounds) {
                  const gap = 12.0;
                  final columns =
                      ((bounds.maxWidth + gap) /
                              (_scope.television ? 260 : 220))
                          .floor()
                          .clamp(1, 7);
                  final width = (bounds.maxWidth + gap) / columns - gap;
                  return Wrap(
                    spacing: gap,
                    runSpacing: 12,
                    children: [
                      for (final (i, entry) in group.value.indexed)
                        SizedBox(
                          key: ValueKey(entry.item.id),
                          width: width,
                          child: _card(
                            entry,
                            index == 0 && i == 0,
                            columns == 1,
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _card(WatchEntry entry, bool first, bool compact) {
    final item = entry.item;
    final at = entry.watchedAt;
    String two(int n) => n.toString().padLeft(2, '0');
    final progress = entry.finished
        ? '已看完'
        : entry.positionTicks == 0
        ? '已播放'
        : '看到 ${playerClock(fromTicks(entry.positionTicks))}';
    final number = episodeLabel(item);
    return LandscapeCard(
      api: _scope.api,
      account: _account,
      item: item,
      television: _scope.television,
      autofocus: first && _scope.television,
      compact: compact,
      badge: '${two(at.hour)}:${two(at.minute)}',
      title: item.seriesName != null && number.isNotEmpty
          ? '${item.seriesName} · $number'
          : item.name,
      caption: [
        if (entry.imported) 'Emby',
        if (entry.downloaded) '离线',
        if (entry.storageId != null) '网络存储',
        progress,
        if (item.seriesName != null && number.isNotEmpty) item.name,
      ].join(' · '),
      artwork: entry.storageId == null
          ? null
          : const ColoredBox(
              color: MaokaiColors.raised,
              child: Center(
                child: Icon(
                  Icons.lan_outlined,
                  size: 40,
                  color: MaokaiColors.muted,
                ),
              ),
            ),
      onTap: () => _open(entry),
      onMenu: () => _remove(entry),
    );
  }
}
