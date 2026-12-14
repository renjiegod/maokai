import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'media_widgets.dart' show episodeLabel;

/// Only the visible rows are paged. Indices still refer to the complete
/// season or queue, including when it is shuffled or spans several seasons.
class EpisodePages extends StatefulWidget {
  const EpisodePages({
    super.key,
    required this.items,
    required this.builder,
    this.target = 0,
    this.inPanel = false,
    this.onBrowse,
  });

  final List<EmbyItem> items;
  final Widget Function(BuildContext context, int start, int end) builder;
  final int target;

  /// A player panel has its own scrolling list below the fixed controls.
  final bool inPanel;
  final VoidCallback? onBrowse;

  @override
  State<EpisodePages> createState() => _EpisodePagesState();
}

class _EpisodePagesState extends State<EpisodePages> {
  static const _size = 20;
  final _range = FocusNode();
  int? _picked;

  @override
  void dispose() {
    _range.dispose();
    super.dispose();
  }

  void _select(int page) {
    widget.onBrowse?.call();
    setState(() => _picked = page);
    // A footer disappears on the last page and an arrow can become disabled.
    // Keep the remote on a stable control directly above the new rows.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _range.context == null) return;
      _range.requestFocus();
      if (!widget.inPanel) {
        Scrollable.ensureVisible(_range.context!, alignment: 0.12);
      }
    });
  }

  // A queue can span seasons, contain gaps, or be a shuffled playlist.
  // Use positions throughout if the episode numbers are not ordered.
  static bool _ordered(List<EmbyItem> items) {
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.episodeNumber == null || item.seriesId != items.first.seriesId) {
        return false;
      }
      if (i == 0) continue;
      final previous = items[i - 1];
      if (item.seasonNumber == previous.seasonNumber) {
        if (item.episodeNumber! <= previous.episodeNumber!) return false;
      } else if (item.seasonNumber == null ||
          previous.seasonNumber == null ||
          item.seasonNumber! < previous.seasonNumber!) {
        return false;
      }
    }
    return true;
  }

  static List<String> _ranges(List<EmbyItem> items) {
    if (items.length <= _size) return const [];
    final numbered = _ordered(items);
    final seasons = items.first.seasonNumber != items.last.seasonNumber;
    String span(Object a, Object b) => a == b ? '$a' : '$a–$b';
    return List.generate((items.length + _size - 1) ~/ _size, (page) {
      final start = page * _size;
      final end = math.min(start + _size, items.length);
      if (!numbered) return '第 ${span(start + 1, end)} 项';
      final first = items[start];
      final last = items[end - 1];
      if (seasons) return span(episodeLabel(first), episodeLabel(last));
      return '第 ${span(first.episodeNumber!, last.episodeNumber!)} 集';
    });
  }

  // The player rebuilds on every progress update with the same queue.
  late List<String> _labels = _ranges(widget.items);

  @override
  void didUpdateWidget(EpisodePages oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items != widget.items) _labels = _ranges(widget.items);
  }

  Future<void> _choose(int page) async {
    final labels = _labels;
    final picked = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('选择范围 · 共 ${labels.length} 页'),
        scrollable: true,
        content: Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (var i = 0; i < labels.length; i++)
              ChoiceChip(
                label: Text(labels[i]),
                selected: i == page,
                showCheckmark: false,
                autofocus: i == page,
                onSelected: (_) => Navigator.pop(context, i),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (mounted && picked != null && picked != page) _select(picked);
  }

  @override
  Widget build(BuildContext context) {
    final length = widget.items.length;
    if (length <= _size) return widget.builder(context, 0, length);
    final page = (_picked ?? widget.target ~/ _size).clamp(
      0,
      _labels.length - 1,
    );
    final start = page * _size;
    final end = math.min(start + _size, length);
    final rows = widget.builder(context, start, end);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: '上一页',
              onPressed: page == 0 ? null : () => _select(page - 1),
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Flexible(
              child: TextButton(
                focusNode: _range,
                onPressed: () => _choose(page),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: Text(_labels[page], maxLines: 1)),
                    const Icon(Icons.arrow_drop_down_rounded),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: '下一页',
              onPressed: end == length ? null : () => _select(page + 1),
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
        ),
        if (widget.inPanel) Expanded(child: rows) else rows,
        if (!widget.inPanel && end < length)
          TextButton(
            onPressed: () => _select(page + 1),
            child: Text('下一页 · ${_labels[page + 1]}'),
          ),
      ],
    );
  }
}
