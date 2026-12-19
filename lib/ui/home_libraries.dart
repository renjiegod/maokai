import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'app_controller.dart';
import 'library_preferences.dart';
import 'library_views.dart';
import 'media_widgets.dart';
import 'navigation.dart';
import 'theme.dart';
import 'widgets.dart';

Future<void> openHomeLibraries(
  BuildContext context, {
  required AppController controller,
  required EmbyAccount account,
  required bool television,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => HomeLibrariesPage(
      controller: controller,
      account: account,
      television: television,
    ),
  ),
);

/// Titles from several 最近添加 rows, newest first and each once.
List<EmbyItem> newestFirst(List<List<EmbyItem>> rows, {int limit = 24}) {
  final seen = <String>{};
  final items = [
    for (final row in rows)
      for (final item in row)
        if (seen.add(item.id)) item,
  ];
  final indexed = items.indexed.toList()
    ..sort((a, b) {
      final first = a.$2.dateCreated;
      final second = b.$2.dateCreated;
      if (first != null && second != null && first != second) {
        return second.compareTo(first);
      }
      if ((first == null) != (second == null)) return first == null ? 1 : -1;
      return a.$1.compareTo(b.$1);
    });
  return [for (final (_, item) in indexed.take(limit)) item];
}

/// The 首页媒体库 row in settings.
class HomeLibrariesEntry extends StatelessWidget {
  const HomeLibrariesEntry({
    super.key,
    required this.controller,
    required this.account,
    required this.television,
  });

  final AppController controller;
  final EmbyAccount account;
  final bool television;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.dashboard_customize_outlined),
    title: const Text('首页媒体库'),
    subtitle: const Text('隐藏、排序或置顶首页上的媒体库'),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () => unawaited(
      openHomeLibraries(
        context,
        controller: controller,
        account: account,
        television: television,
      ),
    ),
  );
}

/// The 媒体库 row of the home page, with 管理 to arrange it.
class HomeLibraryStrip extends StatelessWidget {
  const HomeLibraryStrip({
    super.key,
    required this.scope,
    required this.libraries,
    required this.onOpen,
    this.onMenu,
    this.onManage,
    this.manageFocus,
  });

  final BrowseScope scope;

  /// The libraries the home page shows, in the arranged order.
  final List<EmbyItem> libraries;
  final MediaSelection onOpen;

  /// Long-press, right-click or menu key on a library, e.g. the
  /// administrator's library menu; null when there is none.
  final MediaSelection? onMenu;

  /// Opens 首页媒体库 instead of the plain page, e.g. to restore the focus.
  final Future<void> Function()? onManage;

  /// The focus of 管理, kept by the home page across its rebuilds.
  final FocusNode? manageFocus;

  @override
  Widget build(BuildContext context) {
    final manage = TextButton.icon(
      focusNode: manageFocus,
      onPressed: () => unawaited(
        onManage?.call() ??
            openHomeLibraries(
              context,
              controller: scope.controller,
              account: scope.account,
              television: scope.television,
            ),
      ),
      icon: const Icon(Icons.tune_rounded, size: 18),
      label: const Text('管理'),
    );
    final strip = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ShelfHeader(
          title: '媒体库',
          television: scope.television,
          trailing: scope.television
              ? Shortcuts(
                  shortcuts: const {
                    SingleActivator(LogicalKeyboardKey.arrowLeft):
                        DoNothingAndStopPropagationIntent(),
                    SingleActivator(LogicalKeyboardKey.arrowRight):
                        DoNothingAndStopPropagationIntent(),
                  },
                  child: manage,
                )
              : manage,
        ),
        const SizedBox(height: 10),
        if (libraries.isEmpty)
          const Text(
            '媒体库都已在首页隐藏，可以在「管理」里重新显示。',
            style: TextStyle(color: MaokaiColors.muted),
          )
        else
          LibraryStrip(
            libraries: libraries,
            api: scope.api,
            account: scope.account,
            television: scope.television,
            onOpen: onOpen,
            onMenu: onMenu,
            showHeading: false,
          ),
      ],
    );
    return scope.television
        ? FocusTraversalGroup(policy: LineTraversalPolicy(), child: strip)
        : strip;
  }
}

/// Hides, orders and pins one account's libraries on the home page. Every
/// change is saved at once.
class HomeLibrariesPage extends StatefulWidget {
  const HomeLibrariesPage({
    super.key,
    required this.controller,
    required this.account,
    required this.television,
  });

  final AppController controller;
  final EmbyAccount account;
  final bool television;

  @override
  State<HomeLibrariesPage> createState() => _HomeLibrariesPageState();
}

class _HomeLibrariesPageState extends State<HomeLibrariesPage> {
  late Future<List<EmbyItem>> _libraries;
  HomeLibraries? _arrangement;
  CancelToken? _request;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _load() {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    _libraries = _fetch(request);
  }

  void _reload() => setState(_load);

  Future<List<EmbyItem>> _fetch(CancelToken request) async {
    final libraries = await widget.controller.api.views(
      widget.account,
      cancelToken: request,
    );
    _arrangement ??= await widget.controller.preferences
        .homeLibraries(widget.account)
        .catchError((Object error, StackTrace stack) {
          recordFailure(error, stack, operation: '读取首页媒体库');
          return const HomeLibraries();
        });
    return libraries;
  }

  Future<void> _update(HomeLibraries next) async {
    final previous = _arrangement;
    if (previous == null || next == previous) return;
    final focused = widget.television
        ? FocusManager.instance.primaryFocus
        : null;
    setState(() => _arrangement = next);
    revealAfterLayout(focused);
    try {
      await widget.controller.preferences.saveHomeLibraries(
        widget.account,
        next,
      );
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '保存首页媒体库');
      if (!mounted) return;
      setState(() => _arrangement = previous);
      revealAfterLayout(focused);
      showFailure(context, failure);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, widget.television);
    return Scaffold(
      appBar: AppBar(
        title: const Text('首页媒体库'),
        actions: [
          IconButton(
            tooltip: '恢复默认',
            onPressed: () => unawaited(_update(const HomeLibraries())),
            icon: const Icon(Icons.restart_alt_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: FutureBuilder<List<EmbyItem>>(
          future: _libraries,
          builder: (context, snapshot) {
            final libraries = snapshot.data;
            final arrangement = _arrangement;
            if (libraries == null || arrangement == null) {
              return snapshot.hasError
                  ? RetryMessage(error: snapshot.error, retry: _reload)
                  : const Center(child: CircularProgressIndicator());
            }
            if (libraries.isEmpty) {
              return const PageMessage(
                icon: Icons.video_library_outlined,
                title: '没有可访问的媒体库',
                description: '在 Emby 中检查此账号的媒体库权限。',
              );
            }
            return ListView(
              padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 34),
              children: [
                const Text(
                  '置顶的媒体库排在最前面。隐藏的媒体库不出现在首页的媒体库和最近添加里，'
                  '仍可以在「媒体库」页打开。',
                  style: TextStyle(color: MaokaiColors.muted, height: 1.5),
                ),
                const SizedBox(height: 16),
                for (final (index, library)
                    in arrangement.arrange(libraries).indexed)
                  Padding(
                    key: ValueKey(library.id),
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _LibraryRow(
                      library: library,
                      pinned: arrangement.pinned.contains(library.id),
                      hidden: arrangement.isHidden(library),
                      autofocus: widget.television && index == 0,
                      onMove: (delta) => unawaited(
                        _update(arrangement.move(libraries, library, delta)),
                      ),
                      onPin: () => unawaited(
                        _update(
                          arrangement.pin(
                            libraries,
                            library,
                            !arrangement.pinned.contains(library.id),
                          ),
                        ),
                      ),
                      onHide: () => unawaited(
                        _update(
                          arrangement.hide(
                            library,
                            !arrangement.isHidden(library),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Icon buttons with the accent ring when the remote is on them.
final _controlStyle = ButtonStyle(
  side: WidgetStateProperty.resolveWith(
    (states) => states.contains(WidgetState.focused)
        ? const BorderSide(color: MaokaiColors.accent, width: 2)
        : BorderSide.none,
  ),
);

class _LibraryRow extends StatelessWidget {
  const _LibraryRow({
    required this.library,
    required this.pinned,
    required this.hidden,
    required this.autofocus,
    required this.onMove,
    required this.onPin,
    required this.onHide,
  });

  final EmbyItem library;
  final bool pinned;
  final bool hidden;
  final bool autofocus;
  final void Function(int delta) onMove;
  final VoidCallback onPin;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final status = [if (pinned) '已置顶', hidden ? '首页已隐藏' : '在首页显示'];
    return Container(
      decoration: BoxDecoration(
        color: MaokaiColors.panel,
        borderRadius: BorderRadius.circular(13),
      ),
      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
      child: ControlRow(
        child: Row(
          children: [
            Icon(
              hidden
                  ? Icons.visibility_off_outlined
                  : Icons.video_library_outlined,
              color: hidden ? MaokaiColors.muted : MaokaiColors.accent,
              size: 22,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    library.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: hidden ? MaokaiColors.muted : null,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: MaokaiColors.muted,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            // At either end the buttons stay enabled and do nothing, so the
            // remote never loses its place on a button that turned off.
            IconButton(
              tooltip: '上移',
              autofocus: autofocus,
              style: _controlStyle,
              onPressed: () => onMove(-1),
              icon: const Icon(Icons.arrow_upward_rounded),
            ),
            IconButton(
              tooltip: '下移',
              style: _controlStyle,
              onPressed: () => onMove(1),
              icon: const Icon(Icons.arrow_downward_rounded),
            ),
            IconButton(
              tooltip: pinned ? '取消置顶' : '置顶',
              style: _controlStyle,
              color: pinned ? MaokaiColors.accent : null,
              onPressed: onPin,
              icon: Icon(
                pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              ),
            ),
            IconButton(
              tooltip: hidden ? '在首页显示' : '在首页隐藏',
              style: _controlStyle,
              onPressed: onHide,
              icon: Icon(
                hidden
                    ? Icons.visibility_off_rounded
                    : Icons.visibility_rounded,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
