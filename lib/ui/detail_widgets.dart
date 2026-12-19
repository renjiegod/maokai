import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'tv_controls.dart';
import 'widgets.dart';

/// Text clipped to [maxLines] with a 展开/收起 toggle when it overflows.
/// The toggle is a button, so a TV remote can reach it.
class ExpandableText extends StatefulWidget {
  const ExpandableText(
    this.text, {
    super.key,
    this.maxLines = 4,
    this.style,
    this.television = false,
  });

  final String text;
  final int maxLines;
  final bool television;
  final TextStyle? style;

  @override
  State<ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<ExpandableText> {
  bool _expanded = false;

  void _toggle() {
    if (!widget.television) {
      setState(() => _expanded = !_expanded);
      return;
    }
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 740),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: TvReadingPane(
                  dialog: true,
                  child: Padding(
                    padding: const EdgeInsets.all(22),
                    child: Text(widget.text, style: widget.style),
                  ),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('上下滚动 · 确认收起'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final style = DefaultTextStyle.of(context).style.merge(widget.style);
      final painter = TextPainter(
        text: TextSpan(text: widget.text, style: style),
        maxLines: widget.maxLines,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: bounds.maxWidth);
      final overflows = painter.didExceedMaxLines;
      painter.dispose();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedSize(
            duration: const Duration(milliseconds: 160),
            alignment: Alignment.topCenter,
            child: Text(
              widget.text,
              style: style,
              maxLines: _expanded ? null : widget.maxLines,
              overflow: _expanded ? null : TextOverflow.ellipsis,
            ),
          ),
          if (overflows)
            TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(48, 36),
              ),
              onPressed: _toggle,
              icon: Icon(
                _expanded
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 18,
              ),
              label: Text(_expanded ? '收起' : '展开'),
            ),
        ],
      );
    },
  );
}

/// A compact fact in the detail header, e.g. a rating or the runtime.
class MetaPill extends StatelessWidget {
  const MetaPill({
    super.key,
    required this.label,
    this.icon,
    this.outlined = false,
    this.semanticLabel,
  });

  final String label;
  final IconData? icon;

  /// Draws a border, for content ratings such as PG-13.
  final bool outlined;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) => Semantics(
    label: semanticLabel,
    excludeSemantics: semanticLabel != null,
    child: Container(
      padding: outlined
          ? const EdgeInsets.symmetric(horizontal: 6, vertical: 1)
          : EdgeInsets.zero,
      decoration: outlined
          ? BoxDecoration(
              border: Border.all(color: MaokaiColors.muted),
              borderRadius: BorderRadius.circular(5),
            )
          : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: MaokaiColors.accent),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: TextStyle(
              color: outlined ? MaokaiColors.foreground : MaokaiColors.muted,
              fontSize: outlined ? 12.5 : 14,
              fontWeight: outlined ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ],
      ),
    ),
  );
}

/// A focusable pill that opens a genre, studio or other related list.
class LinkChip extends StatelessWidget {
  const LinkChip({
    super.key,
    required this.label,
    required this.television,
    this.onTap,
  });

  final String label;
  final bool television;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => FocusCard(
    television: television,
    radius: 18,
    label: label,
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: MaokaiColors.raised,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: television ? 14 : 13,
          color: onTap == null ? MaokaiColors.muted : MaokaiColors.foreground,
        ),
      ),
    ),
  );
}

/// 2 小时 29 分钟, or 45 分钟.
String runtimeLabel(int ticks) {
  final minutes = (ticks / 600000000).round();
  if (minutes < 60) return '$minutes 分钟';
  final rest = minutes % 60;
  return rest == 0 ? '${minutes ~/ 60} 小时' : '${minutes ~/ 60} 小时 $rest 分钟';
}

/// The date part of an Emby UTC time, without shifting it to another day.
String dateLabel(DateTime date) {
  final utc = date.toUtc();
  return '${utc.year}-${_two(utc.month)}-${_two(utc.day)}';
}

/// 预计 21:47 结束, when [remaining] starts now.
String endTimeLabel(Duration remaining, {DateTime? now}) {
  final end = (now ?? DateTime.now()).add(remaining);
  return '预计 ${_two(end.hour)}:${_two(end.minute)} 结束';
}

String _two(int value) => value.toString().padLeft(2, '0');
