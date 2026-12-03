import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import 'navigation.dart';
import 'storage_prompts.dart' show DpadTextField;
import 'theme.dart';
import 'widgets.dart';

/// Whether [UnscrapedPage] can check [library]: one with movies or series.
bool scrapableLibrary(EmbyItem library) =>
    const {'movies', 'tvshows', 'mixed', null}.contains(library.collectionType);

/// The movies and series of a library that lack a provider match, an
/// overview or a poster, for an administrator to scrape again or match by
/// hand.
class UnscrapedPage extends StatefulWidget {
  const UnscrapedPage({super.key, required this.scope, required this.library});

  final BrowseScope scope;
  final EmbyItem library;

  /// Items read per request while checking the library.
  static const pageSize = 200;

  /// How often items Emby is working on are read again.
  static const pollInterval = Duration(seconds: 4);

  /// Reads in a row without any item changing after which Emby counts as
  /// done with an item.
  static const patience = 15;

  @override
  State<UnscrapedPage> createState() => _UnscrapedPageState();
}

enum _Work { idle, scraping, matching }

class _Entry {
  _Entry(this.item, this.missing);

  EmbyItem item;
  Set<MissingMetadata> missing;
  _Work work = _Work.idle;

  /// Reads since an item last changed while Emby works on this one.
  int waited = 0;

  /// Whether the outcome gets its own message, unlike a batch's items.
  bool announce = false;

  /// Whether scraping finished and left something missing.
  bool tried = false;

  final card = FocusNode();

  /// Has focus while anything in the row does.
  final row = FocusNode(canRequestFocus: false, skipTraversal: true);

  void dispose() {
    card.dispose();
    row.dispose();
  }
}

class _Batch {
  _Batch(this.entries);

  final List<_Entry> entries;
  int sent = 0;
  int fixed = 0;
  int failed = 0;
  bool sending = true;
}

class _UnscrapedPageState extends State<UnscrapedPage> {
  final _entries = <_Entry>[];
  final _seen = <String>{};
  final _requests = CancelToken();
  final _rescanFocus = FocusNode();
  final _batchFocus = FocusNode();
  CancelToken? _scan;
  int _checked = 0;
  int? _total;
  bool _scanning = false;
  AppDiagnostic? _scanFailure;
  MissingMetadata? _filter;
  _Batch? _batch;
  Timer? _poll;
  bool _reading = false;
  bool _fixedAny = false;

  EmbyApi get _api => widget.scope.api;
  EmbyAccount get _account => widget.scope.account;
  bool get _television => widget.scope.television;

  List<String> get _types => switch (widget.library.collectionType) {
    'movies' => const ['Movie'],
    'tvshows' => const ['Series'],
    _ => const ['Movie', 'Series'],
  };

  List<_Entry> get _visible => [
    for (final entry in _entries)
      if (_filter == null || entry.missing.contains(_filter)) entry,
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  @override
  void dispose() {
    _scan?.cancel();
    _requests.cancel();
    _poll?.cancel();
    for (final entry in _entries) {
      entry.dispose();
    }
    _rescanFocus.dispose();
    _batchFocus.dispose();
    super.dispose();
  }

  /// Reads the library from [start] on, keeping what was found before it.
  Future<void> _check({int start = 0}) async {
    _scan?.cancel();
    final request = CancelToken();
    _scan = request;
    setState(() {
      _scanning = true;
      _scanFailure = null;
      if (start == 0) _clear();
    });
    var offset = start;
    try {
      while (true) {
        final page = await _api.metadataPage(
          _account,
          parentId: widget.library.id,
          includeTypes: _types,
          startIndex: offset,
          limit: UnscrapedPage.pageSize,
          cancelToken: request,
        );
        if (!mounted || request.isCancelled) return;
        offset += page.items.length;
        final total = page.total;
        setState(() {
          for (final item in page.items) {
            if (!_seen.add(item.id)) continue;
            final missing = MissingMetadata.of(item);
            if (missing.isNotEmpty) _entries.add(_Entry(item, missing));
          }
          _checked = offset;
          _total = total;
        });
        if (page.items.isEmpty ||
            (total != null
                ? offset >= total
                : page.items.length < UnscrapedPage.pageSize)) {
          break;
        }
      }
    } catch (error, stack) {
      if (!mounted || request.isCancelled) return;
      setState(() {
        _scanFailure = recordFailure(error, stack, operation: '检查未刮削条目');
      });
    } finally {
      if (mounted && identical(_scan, request)) {
        setState(() => _scanning = false);
      }
    }
  }

  void _clear() {
    _batch = null;
    final old = List.of(_entries);
    _entries.clear();
    _seen.clear();
    _checked = 0;
    _total = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final entry in old) {
        entry.dispose();
      }
    });
  }

  /// Runs [change] and, when the row with the remote's focus leaves the
  /// list, moves the focus to the next row.
  void _change(VoidCallback change) {
    final before = _visible;
    final focused = before.indexWhere((entry) => entry.row.hasFocus);
    setState(change);
    if (focused < 0) return;
    final after = _visible.toSet();
    if (after.contains(before[focused])) return;
    final next =
        before.skip(focused + 1).where(after.contains).firstOrNull ??
        before.take(focused).where(after.contains).lastOrNull;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) (next?.card ?? _batchFocus).requestFocus();
    });
  }

  void _remove(_Entry entry) {
    _entries.remove(entry);
    WidgetsBinding.instance.addPostFrameCallback((_) => entry.dispose());
  }

  /// Takes what the server now has for [entry]: a fixed or deleted item
  /// leaves the list, others show what they still lack. Whether anything
  /// changed.
  bool _take(_Entry entry, EmbyItem? fresh) {
    if (fresh == null) {
      _remove(entry);
      return true;
    }
    final missing = MissingMetadata.of(fresh);
    if (missing.isEmpty) {
      _remove(entry);
      _fixedAny = true;
      if (_batch?.entries.contains(entry) ?? false) _batch!.fixed++;
      if (entry.announce) _say('「${fresh.name}」已补全');
      return true;
    }
    final changed =
        !setEquals(missing, entry.missing) ||
        fresh.name != entry.item.name ||
        fresh.overview != entry.item.overview ||
        fresh.primaryImageTag != entry.item.primaryImageTag ||
        !mapEquals(fresh.providerIds, entry.item.providerIds);
    entry
      ..item = fresh
      ..missing = missing;
    return changed;
  }

  void _say(String message) {
    if (mounted) showMessage(context, message);
  }

  String _lacking(_Entry entry) =>
      entry.missing.map((missing) => missing.label).join('、');

  void _watch() {
    if (_poll != null || _reading || !mounted) return;
    if (!_entries.any((entry) => entry.work == _Work.scraping)) return;
    _poll = Timer(UnscrapedPage.pollInterval, () {
      _poll = null;
      unawaited(_reread());
    });
  }

  /// Reads the items Emby is working on again.
  Future<void> _reread() async {
    final waiting = [
      for (final entry in _entries)
        if (entry.work == _Work.scraping) entry,
    ];
    if (waiting.isEmpty) return;
    _reading = true;
    var progressed = false;
    try {
      for (var start = 0; start < waiting.length; start += 50) {
        final chunk = waiting.sublist(
          start,
          math.min(start + 50, waiting.length),
        );
        final List<EmbyItem> fresh;
        try {
          fresh = await _api.metadataItems(_account, [
            for (final entry in chunk) entry.item.id,
          ], cancelToken: _requests);
        } on Object {
          // Logged by the request; the next round tries again.
          if (!mounted) return;
          continue;
        }
        if (!mounted) return;
        final byId = {for (final item in fresh) item.id: item};
        _change(() {
          for (final entry in chunk) {
            if (!_entries.contains(entry) || entry.work != _Work.scraping) {
              continue;
            }
            if (_take(entry, byId[entry.item.id])) progressed = true;
          }
        });
      }
    } finally {
      _reading = false;
    }
    if (!mounted) return;
    _change(() {
      for (final entry in waiting) {
        if (!_entries.contains(entry) || entry.work != _Work.scraping) {
          continue;
        }
        entry.waited = progressed ? 0 : entry.waited + 1;
        if (entry.waited < UnscrapedPage.patience) continue;
        entry
          ..work = _Work.idle
          ..tried = true;
        if (entry.announce) {
          _say('「${entry.item.name}」自动刮削后仍缺少：${_lacking(entry)}');
        }
      }
    });
    _finishBatch();
    _watch();
  }

  Future<void> _scrape(_Entry entry) async {
    if (entry.work != _Work.idle) return;
    _change(
      () => entry
        ..work = _Work.scraping
        ..waited = 0
        ..announce = true
        ..tried = false,
    );
    try {
      await _api.refreshItem(
        _account,
        entry.item.id,
        EmbyRefresh.missing,
        cancelToken: _requests,
      );
      _watch();
    } catch (error, stack) {
      if (!mounted || !_entries.contains(entry)) return;
      _change(() => entry.work = _Work.idle);
      showFailure(context, recordFailure(error, stack, operation: '自动刮削'));
    }
  }

  Future<void> _match(_Entry entry) async {
    if (entry.work == _Work.matching) return;
    final choice = await Navigator.of(context).push<_MatchChoice>(
      MaterialPageRoute(
        builder: (_) => _MatchPage(scope: widget.scope, item: entry.item),
      ),
    );
    if (choice == null || !mounted || !_entries.contains(entry)) return;
    _change(
      () => entry
        ..work = _Work.matching
        ..announce = true
        ..tried = false,
    );
    var timedOut = false;
    try {
      await _api.applyRemoteMatch(
        _account,
        entry.item.id,
        choice.match,
        replaceImages: choice.replaceImages,
        cancelToken: _requests,
      );
    } catch (error, stack) {
      if (!mounted || !_entries.contains(entry)) return;
      timedOut = error is EmbyException && error.kind == EmbyErrorKind.timeout;
      if (!timedOut) {
        _change(() => entry.work = _Work.idle);
        showFailure(context, recordFailure(error, stack, operation: '手动匹配'));
        return;
      }
    }
    if (!mounted || !_entries.contains(entry)) return;
    if (timedOut) {
      // The server keeps going after the request gives up, so the row
      // waits for the item to change like after 自动刮削.
      _change(
        () => entry
          ..work = _Work.scraping
          ..waited = 0,
      );
      _watch();
      _say('Emby 仍在处理「${entry.item.name}」，完成后这里会更新');
      return;
    }
    // Emby has the new metadata once the match is applied; reading the
    // item again shows whether anything is still missing.
    try {
      final fresh = await _api.metadataItems(_account, [
        entry.item.id,
      ], cancelToken: _requests);
      if (!mounted || !_entries.contains(entry)) return;
      _change(() {
        entry.work = _Work.idle;
        _take(entry, fresh.firstOrNull);
        if (_entries.contains(entry)) {
          entry.tried = true;
          _say('「${entry.item.name}」已匹配，仍缺少：${_lacking(entry)}');
        }
      });
    } on Object {
      if (!mounted || !_entries.contains(entry)) return;
      _change(
        () => entry
          ..work = _Work.scraping
          ..waited = 0,
      );
      _watch();
    }
  }

  Future<void> _open(_Entry entry) async {
    await openItem(context, widget.scope, entry.item);
    if (!mounted || !_entries.contains(entry) || entry.work != _Work.idle) {
      return;
    }
    try {
      final fresh = await _api.metadataItems(_account, [
        entry.item.id,
      ], cancelToken: _requests);
      if (mounted && _entries.contains(entry)) {
        _change(() => _take(entry, fresh.firstOrNull));
      }
    } on Object {
      // The row keeps what it showed.
    }
  }

  Future<void> _toggleBatch() async {
    if (_batch != null) {
      _stopBatch();
      return;
    }
    final targets = [
      for (final entry in _visible)
        if (entry.work == _Work.idle) entry,
    ];
    if (_scanning || targets.isEmpty) {
      _say(_scanning ? '请等检查完成后再开始' : '没有需要自动刮削的条目');
      return;
    }
    final start = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('全部自动刮削'),
        content: Text(
          '让 Emby 为列表中的 ${targets.length} 部补全缺少的资料和图片？'
          '数量多时需要一段时间，可以随时停止。',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('开始'),
          ),
        ],
      ),
    );
    if (start != true || !mounted) return;
    final batch = _Batch(targets);
    setState(() => _batch = batch);
    var failures = 0;
    for (final entry in targets) {
      if (!mounted || !identical(_batch, batch)) return;
      if (_entries.contains(entry) && entry.work == _Work.idle) {
        _change(
          () => entry
            ..work = _Work.scraping
            ..waited = 0
            ..announce = false
            ..tried = false,
        );
        try {
          await _api.refreshItem(
            _account,
            entry.item.id,
            EmbyRefresh.missing,
            cancelToken: _requests,
          );
          failures = 0;
          _watch();
        } catch (error, stack) {
          if (!mounted) return;
          if (_entries.contains(entry)) {
            _change(() => entry.work = _Work.idle);
          }
          batch.failed++;
          if (++failures >= 3 && identical(_batch, batch)) {
            // The server is probably unreachable; stop instead of failing
            // every item.
            setState(() => _batch = null);
            showFailure(
              context,
              recordFailure(error, stack, operation: '全部自动刮削'),
            );
            return;
          }
        }
      }
      if (!mounted || !identical(_batch, batch)) return;
      setState(() => batch.sent++);
    }
    setState(() => batch.sending = false);
    _finishBatch();
  }

  void _finishBatch() {
    final batch = _batch;
    if (batch == null || batch.sending) return;
    final left = batch.entries.where(
      (entry) => _entries.contains(entry) && entry.work == _Work.scraping,
    );
    if (left.isNotEmpty) return;
    setState(() => _batch = null);
    final missing = batch.entries.where(_entries.contains).length;
    _say(
      [
        '全部自动刮削完成：${batch.fixed} 部已补全',
        if (missing > 0) '$missing 部仍缺少资料',
        if (batch.failed > 0) '${batch.failed} 部未能提交',
      ].join('，'),
    );
  }

  void _stopBatch() {
    final batch = _batch;
    if (batch == null) return;
    setState(() => _batch = null);
    _say(batch.sent > 0 ? '已停止。已提交的条目 Emby 会继续处理' : '已停止');
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final gutter = pageGutter(context, _television);
    return PopScope(
      canPop: _batch == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _stopBatch();
        } else if (_fixedAny) {
          widget.scope.changed();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('未刮削条目'),
          actions: [
            IconButton(
              focusNode: _rescanFocus,
              tooltip: '重新检查',
              onPressed: () => unawaited(_check()),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, bounds) {
              final wide = bounds.maxWidth >= 720;
              return ListView.builder(
                padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 28),
                itemCount: visible.length + 1,
                itemBuilder: (context, index) => index == 0
                    ? _header(context, visible)
                    : _row(context, visible[index - 1], wide: wide),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, List<_Entry> visible) {
    final total = _total;
    final counted = total == null ? '$_checked' : '$_checked / $total';
    final batch = _batch;
    final waiting = batch == null
        ? 0
        : batch.entries
              .where(
                (entry) =>
                    _entries.contains(entry) && entry.work == _Work.scraping,
              )
              .length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.library.name,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 5),
          Text(
            _scanning
                ? '正在检查 $counted 部…'
                : '已检查 $_checked 部，${_entries.length} 部缺少编号、简介或海报',
            style: const TextStyle(color: MaokaiColors.muted),
          ),
          if (_scanning) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: total == null || total == 0 ? null : _checked / total,
              semanticsLabel: '检查进度',
            ),
          ],
          if (_scanFailure case final failure?) ...[
            const SizedBox(height: 10),
            Text(
              '检查中断：${failure.message}',
              style: const TextStyle(color: MaokaiColors.muted),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => unawaited(_check(start: _checked)),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('继续检查'),
                ),
                FailureDetailsButton(failure: failure),
              ],
            ),
          ],
          const SizedBox(height: 12),
          // Left and right stay on each line of the page; past its ends
          // they would jump to the app bar or into the list.
          FocusTraversalGroup(
            policy: _television ? LineTraversalPolicy() : null,
            child: ControlRow(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    autofocus: _television,
                    label: Text('全部 ${_entries.length}'),
                    selected: _filter == null,
                    onSelected: (_) => _change(() => _filter = null),
                  ),
                  for (final missing in MissingMetadata.values)
                    ChoiceChip(
                      label: Text(
                        '${missing.label} '
                        '${_entries.where((entry) => entry.missing.contains(missing)).length}',
                      ),
                      selected: _filter == missing,
                      onSelected: (_) => _change(() => _filter = missing),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          ControlRow(
            child: FilledButton.icon(
              focusNode: _batchFocus,
              onPressed: () => unawaited(_toggleBatch()),
              icon: Icon(
                batch == null
                    ? Icons.auto_fix_high_rounded
                    : Icons.stop_rounded,
              ),
              label: Text(batch == null ? '全部自动刮削' : '停止全部自动刮削'),
            ),
          ),
          if (batch != null) ...[
            const SizedBox(height: 10),
            Text(
              batch.sending
                  ? '正在提交 ${batch.sent} / ${batch.entries.length}，'
                        '已补全 ${batch.fixed} 部'
                  : '等待 Emby 完成，还剩 $waiting 部',
              style: const TextStyle(color: MaokaiColors.muted),
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: batch.entries.isEmpty
                  ? null
                  : batch.sending
                  ? batch.sent / batch.entries.length
                  : (batch.entries.length - waiting) / batch.entries.length,
              semanticsLabel: '全部自动刮削进度',
            ),
          ],
          if (!_scanning && _scanFailure == null && visible.isEmpty)
            PageMessage(
              icon: Icons.task_alt_rounded,
              title: _entries.isEmpty ? '没有未刮削条目' : '没有这类条目',
              description: _entries.isEmpty ? '这个媒体库的电影和剧集都有编号、简介和海报。' : null,
            ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, _Entry entry, {required bool wide}) {
    final item = entry.item;
    final path = item.path;
    final details = [
      item.type == 'Series' ? '剧集' : '电影',
      if (item.productionYear case final year?) '$year',
      if (path != null) _shortPath(path),
    ];
    final card = FocusCard(
      focusNode: entry.card,
      television: _television,
      label: item.name,
      onTap: () => unawaited(_open(entry)),
      child: Padding(
        padding: const EdgeInsets.all(9),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: SizedBox(
                width: 54,
                height: 80,
                child: item.primaryImageTag == null
                    ? const ColoredBox(
                        color: MaokaiColors.raised,
                        child: Icon(
                          Icons.image_not_supported_outlined,
                          color: MaokaiColors.muted,
                        ),
                      )
                    : EmbyArtwork(
                        api: _api,
                        account: _account,
                        item: item,
                        width: 160,
                      ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    details.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: MaokaiColors.muted,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: [
                      for (final missing in entry.missing)
                        MediaBadge(label: missing.label),
                      if (entry.tried && entry.work == _Work.idle)
                        const Text(
                          '自动刮削未能补全，可以手动匹配',
                          style: TextStyle(
                            color: MaokaiColors.muted,
                            fontSize: 12,
                          ),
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
    Widget progress() => const SizedBox.square(
      dimension: 16,
      child: CircularProgressIndicator(strokeWidth: 2),
    );
    // The buttons stay enabled while busy so a remote keeps its focus on
    // them; presses are ignored until the work is done.
    final actions = [
      OutlinedButton.icon(
        onPressed: () => unawaited(_scrape(entry)),
        icon: entry.work == _Work.scraping
            ? progress()
            : const Icon(Icons.auto_fix_high_rounded),
        label: Text(entry.work == _Work.scraping ? '正在刮削' : '自动刮削'),
      ),
      OutlinedButton.icon(
        onPressed: () => unawaited(_match(entry)),
        icon: entry.work == _Work.matching
            ? progress()
            : const Icon(Icons.manage_search_rounded),
        label: Text(entry.work == _Work.matching ? '正在匹配' : '手动匹配'),
      ),
    ];
    return Focus(
      key: ObjectKey(entry),
      focusNode: entry.row,
      canRequestFocus: false,
      skipTraversal: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: ControlRow(
          child: wide
              ? Row(
                  children: [
                    Expanded(child: card),
                    const SizedBox(width: 12),
                    actions[0],
                    const SizedBox(width: 8),
                    actions[1],
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    card,
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, runSpacing: 8, children: actions),
                  ],
                ),
        ),
      ),
    );
  }
}

/// The last two parts of a server path, which usually name the title.
String _shortPath(String path) {
  final parts = path.split(RegExp(r'[\\/]')).where((part) => part.isNotEmpty);
  return parts.skip(math.max(0, parts.length - 2)).join('/');
}

class _MatchChoice {
  const _MatchChoice(this.match, this.replaceImages);

  final EmbyRemoteMatch match;
  final bool replaceImages;
}

String _matchTitle(EmbyRemoteMatch match) =>
    match.year == null ? match.name : '${match.name}（${match.year}）';

/// 手动匹配: searches the server's metadata providers by name and year and
/// returns the title chosen for [item].
class _MatchPage extends StatefulWidget {
  const _MatchPage({required this.scope, required this.item});

  final BrowseScope scope;
  final EmbyItem item;

  @override
  State<_MatchPage> createState() => _MatchPageState();
}

class _MatchPageState extends State<_MatchPage> {
  late final _name = TextEditingController(text: widget.item.name);
  late final _year = TextEditingController(
    text: widget.item.productionYear?.toString() ?? '',
  );
  final _searchFocus = FocusNode();
  final _nameFocus = FocusNode();
  final _firstResult = FocusNode();

  /// Has focus while anything on the page does.
  final _body = FocusNode(canRequestFocus: false, skipTraversal: true);
  CancelToken? _request;
  late Future<List<EmbyRemoteMatch>> _results;

  bool get _television => widget.scope.television;

  @override
  void initState() {
    super.initState();
    _results = _find();
  }

  @override
  void dispose() {
    _request?.cancel();
    _name.dispose();
    _year.dispose();
    _searchFocus.dispose();
    _nameFocus.dispose();
    _firstResult.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<List<EmbyRemoteMatch>> _find() {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    final name = _name.text.trim();
    final results = widget.scope.api.remoteSearch(
      widget.scope.account,
      widget.item,
      name: name.isEmpty ? widget.item.name : name,
      year: int.tryParse(_year.text.trim()),
      cancelToken: request,
    );
    unawaited(
      results.then((found) {
        if (!_television || found.isEmpty || !identical(_request, request)) {
          return;
        }
        // A remote moves on to the first result unless it went elsewhere
        // on the page meanwhile.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
          if (_searchFocus.hasPrimaryFocus || !_body.hasFocus) {
            _firstResult.requestFocus();
          }
        });
      }, onError: (Object _) {}),
    );
    return results;
  }

  /// Up from the first result goes to 名称, the start of the search line,
  /// rather than to whichever field sits nearest its middle.
  KeyEventResult _upToName(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowUp ||
        !_firstResult.hasPrimaryFocus) {
      return KeyEventResult.ignored;
    }
    _nameFocus.requestFocus();
    return KeyEventResult.handled;
  }

  void _search() {
    final results = _find();
    // A block body: setState must not get the Future back.
    setState(() {
      _results = results;
    });
  }

  Future<void> _choose(EmbyRemoteMatch match) async {
    var images = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('确认匹配'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '把「${widget.item.name}」匹配为「${_matchTitle(match)}」？'
                '现有资料会被替换。',
              ),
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
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('匹配'),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && mounted) {
      Navigator.of(context).pop(_MatchChoice(match, images));
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, _television);
    final path = widget.item.path;
    final width = MediaQuery.sizeOf(context).width - gutter * 2;
    return Scaffold(
      appBar: AppBar(title: const Text('手动匹配')),
      body: SafeArea(
        top: false,
        child: Focus(
          focusNode: _body,
          canRequestFocus: false,
          skipTraversal: true,
          child: FutureBuilder<List<EmbyRemoteMatch>>(
            future: _results,
            builder: (context, snapshot) {
              final results = snapshot.data ?? const <EmbyRemoteMatch>[];
              final searching =
                  snapshot.connectionState != ConnectionState.done;
              return ListView(
                padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 28),
                children: [
                  Text(
                    widget.item.name,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  if (path != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      path,
                      style: const TextStyle(
                        color: MaokaiColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  FocusTraversalGroup(
                    child: ControlRow(
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: math.min(340, width),
                            child: _SearchField(
                              focusNode: _nameFocus,
                              controller: _name,
                              label: '名称',
                              television: _television,
                              onSubmitted: _search,
                            ),
                          ),
                          SizedBox(
                            width: 120,
                            child: _SearchField(
                              controller: _year,
                              label: '年份',
                              television: _television,
                              digits: true,
                              onSubmitted: _search,
                            ),
                          ),
                          FilledButton.icon(
                            focusNode: _searchFocus,
                            autofocus: _television,
                            onPressed: _search,
                            icon: const Icon(Icons.search_rounded),
                            label: const Text('搜索'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  if (searching)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                        child: CircularProgressIndicator(
                          semanticsLabel: '正在搜索',
                        ),
                      ),
                    )
                  else if (snapshot.hasError)
                    RetryMessage(
                      error: snapshot.error,
                      retry: _search,
                      autofocus: false,
                    )
                  else if (results.isEmpty)
                    const PageMessage(
                      icon: Icons.search_off_rounded,
                      title: '没有找到',
                      description: '换个名称或年份再搜索。',
                    )
                  else ...[
                    Text(
                      '找到 ${results.length} 个结果，选择正确的一个',
                      style: const TextStyle(color: MaokaiColors.muted),
                    ),
                    const SizedBox(height: 10),
                    for (final (index, match) in results.indexed)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onKeyEvent: index == 0 ? _upToName : null,
                          child: _Candidate(
                            scope: widget.scope,
                            match: match,
                            focusNode: index == 0 ? _firstResult : null,
                            onTap: () => unawaited(_choose(match)),
                          ),
                        ),
                      ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// A text field, or on a TV a field that opens an editor dialog, so the
/// remote does not get stuck in the on-screen keyboard.
class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.label,
    required this.television,
    required this.onSubmitted,
    this.digits = false,
    this.focusNode,
  });

  final FocusNode? focusNode;
  final TextEditingController controller;
  final String label;
  final bool television;
  final VoidCallback onSubmitted;
  final bool digits;

  List<TextInputFormatter>? get _formatters => digits
      ? [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(4),
        ]
      : null;

  @override
  Widget build(BuildContext context) {
    if (!television) {
      return TextField(
        focusNode: focusNode,
        controller: controller,
        keyboardType: digits ? TextInputType.number : TextInputType.text,
        inputFormatters: _formatters,
        textInputAction: TextInputAction.search,
        onSubmitted: (_) => onSubmitted(),
        decoration: InputDecoration(labelText: label),
      );
    }
    return FocusCard(
      focusNode: focusNode,
      television: true,
      label: label,
      onTap: () async {
        final value = await showDialog<String>(
          context: context,
          builder: (_) => _FieldEditor(
            label: label,
            initial: controller.text,
            digits: digits,
            formatters: _formatters,
          ),
        );
        if (value != null) controller.text = value.trim();
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: const Icon(Icons.edit_outlined, size: 20),
        ),
        child: ValueListenableBuilder(
          valueListenable: controller,
          builder: (context, value, _) => Text(
            value.text.isEmpty ? '按确定输入' : value.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: value.text.isEmpty
                  ? MaokaiColors.muted
                  : MaokaiColors.foreground,
            ),
          ),
        ),
      ),
    );
  }
}

class _FieldEditor extends StatefulWidget {
  const _FieldEditor({
    required this.label,
    required this.initial,
    required this.digits,
    required this.formatters,
  });

  final String label;
  final String initial;
  final bool digits;
  final List<TextInputFormatter>? formatters;

  @override
  State<_FieldEditor> createState() => _FieldEditorState();
}

class _FieldEditorState extends State<_FieldEditor> {
  late final _input = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _accept() => Navigator.of(context).pop(_input.text);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.label),
    content: SizedBox(
      width: 440,
      // Once Back hides the keyboard, down reaches 取消 and 完成.
      child: DpadTextField(
        child: TextField(
          controller: _input,
          autofocus: true,
          keyboardType: widget.digits
              ? TextInputType.number
              : TextInputType.text,
          inputFormatters: widget.formatters,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _accept(),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _accept, child: const Text('完成')),
    ],
  );
}

class _Candidate extends StatelessWidget {
  const _Candidate({
    required this.scope,
    required this.match,
    required this.focusNode,
    required this.onTap,
  });

  final BrowseScope scope;
  final EmbyRemoteMatch match;
  final FocusNode? focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final overview = match.overview;
    return FocusCard(
      focusNode: focusNode,
      television: scope.television,
      label: _matchTitle(match),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: SizedBox(
                width: 72,
                height: 108,
                child: _RemotePoster(scope: scope, match: match),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _matchTitle(match),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (match.provider case final provider?) ...[
                    const SizedBox(height: 3),
                    Text(
                      provider,
                      style: const TextStyle(
                        color: MaokaiColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  if (overview != null && overview.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      overview,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: MaokaiColors.muted,
                        height: 1.4,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RemotePoster extends StatefulWidget {
  const _RemotePoster({required this.scope, required this.match});

  final BrowseScope scope;
  final EmbyRemoteMatch match;

  @override
  State<_RemotePoster> createState() => _RemotePosterState();
}

class _RemotePosterState extends State<_RemotePoster> {
  final _request = CancelToken();
  late final Future<Uint8List?> _image = widget.scope.api
      .remoteMatchImage(
        widget.scope.account,
        widget.match,
        cancelToken: _request,
      )
      .catchError((Object _) => null);

  @override
  void dispose() {
    _request.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _image,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      const placeholder = ColoredBox(
        color: MaokaiColors.raised,
        child: Icon(Icons.movie_outlined, color: MaokaiColors.muted),
      );
      return bytes == null
          ? placeholder
          : Image.memory(
              bytes,
              fit: BoxFit.cover,
              cacheWidth: 216,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => placeholder,
            );
    },
  );
}
