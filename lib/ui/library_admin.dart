import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'app_controller.dart';
import 'navigation.dart';
import 'unscraped_page.dart';
import 'widgets.dart';

enum _LibraryAction { scan, refresh, unscraped, scanAll }

/// The library page's button for administrators of the server: scans and
/// metadata refreshes. Others see nothing.
class LibraryAdminButton extends StatelessWidget {
  const LibraryAdminButton({
    super.key,
    required this.scope,
    required this.library,
  });

  final BrowseScope scope;
  final EmbyItem library;

  @override
  Widget build(BuildContext context) {
    final administrators = scope.controller.administrators;
    return ListenableBuilder(
      listenable: administrators,
      builder: (context, _) => administrators.allows(scope.account)
          ? IconButton(
              tooltip: '媒体库管理',
              onPressed: () => showLibraryAdminMenu(context, scope, library),
              icon: const Icon(Icons.admin_panel_settings_outlined),
            )
          : const SizedBox.shrink(),
    );
  }
}

/// Lets an administrator scan [library] or the whole server for files, or
/// refresh the library's metadata.
Future<void> showLibraryAdminMenu(
  BuildContext context,
  BrowseScope scope,
  EmbyItem library,
) async {
  // Only real libraries can be refreshed; views that group several of
  // them cannot.
  final physical = library.type == 'CollectionFolder';
  final action = await showDialog<_LibraryAction>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(library.name),
      children: [
        for (final (index, option) in [
          if (physical)
            (
              action: _LibraryAction.scan,
              icon: Icons.youtube_searched_for_rounded,
              label: '扫描媒体库文件',
              detail: '查找新增、改动和删除的文件',
            ),
          if (physical)
            (
              action: _LibraryAction.refresh,
              icon: Icons.sync_rounded,
              label: '刷新元数据',
              detail: '补全缺失或全部替换',
            ),
          if (scrapableLibrary(library))
            (
              action: _LibraryAction.unscraped,
              icon: Icons.manage_search_rounded,
              label: '未刮削条目',
              detail: '找出缺少编号、简介或海报的电影和剧集',
            ),
          (
            action: _LibraryAction.scanAll,
            icon: Icons.video_library_outlined,
            label: '扫描所有媒体库',
            detail: '扫描服务器上的全部媒体库',
          ),
        ].indexed)
          ListTile(
            autofocus: scope.television && index == 0,
            leading: Icon(option.icon),
            title: Text(option.label),
            subtitle: Text(option.detail),
            onTap: () => Navigator.pop(context, option.action),
          ),
      ],
    ),
  );
  if (action == null || !context.mounted) return;
  final api = scope.api;
  final account = scope.account;
  switch (action) {
    case _LibraryAction.scan:
      await _start(
        context,
        operation: '扫描媒体库文件',
        started: refreshStarted(library.name, EmbyRefresh.scan),
        request: () => api.refreshItem(account, library.id, EmbyRefresh.scan),
      );
    case _LibraryAction.refresh:
      final refresh = await pickRefresh(
        context,
        name: library.name,
        television: scope.television,
      );
      if (refresh == null || !context.mounted) return;
      await _start(
        context,
        operation: '刷新元数据',
        started: refreshStarted(library.name, refresh),
        request: () => api.refreshItem(account, library.id, refresh),
      );
    case _LibraryAction.unscraped:
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => UnscrapedPage(scope: scope, library: library),
        ),
      );
    case _LibraryAction.scanAll:
      await _start(
        context,
        operation: '扫描所有媒体库',
        started: '已开始扫描所有媒体库，Emby 会在后台完成',
        request: () => api.refreshLibraries(account),
      );
  }
}

/// Asks how to refresh the metadata of [name]: fill in what is missing, or
/// download everything again after a confirmation. Null when cancelled.
Future<EmbyRefresh?> pickRefresh(
  BuildContext context, {
  required String name,
  required bool television,
}) async {
  final replace = await showDialog<bool>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('刷新元数据'),
      children: [
        ListTile(
          autofocus: television,
          leading: const Icon(Icons.playlist_add_check_rounded),
          title: const Text('补全缺失'),
          subtitle: const Text('只下载缺少的资料和图片'),
          onTap: () => Navigator.pop(context, false),
        ),
        ListTile(
          leading: const Icon(Icons.find_replace_rounded),
          title: const Text('全部替换'),
          subtitle: const Text('重新下载全部资料，覆盖现有内容'),
          onTap: () => Navigator.pop(context, true),
        ),
      ],
    ),
  );
  if (replace == null || !context.mounted) return null;
  if (!replace) return EmbyRefresh.missing;
  var images = false;
  return showDialog<EmbyRefresh>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('全部替换元数据'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('重新下载「$name」的全部资料？现有资料会被覆盖，包括手动改过的内容。'),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('同时替换图片'),
              value: images,
              onChanged: (value) => setState(() => images = value ?? false),
            ),
          ],
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, EmbyRefresh.replaceAll(images: images)),
            child: const Text('全部替换'),
          ),
        ],
      ),
    ),
  );
}

/// What to tell an administrator once Emby has taken [refresh] of [name].
String refreshStarted(String name, EmbyRefresh refresh) {
  final what = refresh == EmbyRefresh.scan
      ? '扫描「$name」'
      : refresh == EmbyRefresh.missing
      ? '补全「$name」的元数据'
      : '替换「$name」的元数据';
  return '已开始$what，Emby 会在后台完成';
}

Future<void> _start(
  BuildContext context, {
  required String operation,
  required String started,
  required Future<void> Function() request,
}) async {
  try {
    await request();
    if (context.mounted) showMessage(context, started);
  } catch (error, stack) {
    final failure = recordFailure(error, stack, operation: operation);
    if (context.mounted) showFailure(context, failure);
  }
}

/// The detail page's 刷新元数据 button, shown to administrators only.
class MetadataRefreshButton extends StatefulWidget {
  const MetadataRefreshButton({
    super.key,
    required this.controller,
    required this.account,
    required this.item,
    required this.television,
  });

  final AppController controller;
  final EmbyAccount account;
  final EmbyItem item;
  final bool television;

  @override
  State<MetadataRefreshButton> createState() => _MetadataRefreshButtonState();
}

class _MetadataRefreshButtonState extends State<MetadataRefreshButton> {
  bool _busy = false;

  Future<void> _refresh() async {
    if (_busy) return;
    final item = widget.item;
    final refresh = await pickRefresh(
      context,
      name: item.name,
      television: widget.television,
    );
    if (refresh == null || !mounted) return;
    // The button keeps focus while busy, so a remote does not lose its
    // place; it only ignores presses.
    setState(() => _busy = true);
    await _start(
      context,
      operation: '刷新元数据',
      started: refreshStarted(item.name, refresh),
      request: () =>
          widget.controller.api.refreshItem(widget.account, item.id, refresh),
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final administrators = widget.controller.administrators;
    return ListenableBuilder(
      listenable: administrators,
      builder: (context, _) => administrators.allows(widget.account)
          ? OutlinedButton.icon(
              onPressed: _refresh,
              icon: _busy
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync_rounded),
              label: const Text('刷新元数据'),
            )
          : const SizedBox.shrink(),
    );
  }
}
