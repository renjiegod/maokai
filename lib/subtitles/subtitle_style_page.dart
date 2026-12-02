import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'subtitle_style.dart';

/// The preview: one Chinese and one English line.
const subtitlePreviewText = '字幕会以这个样子显示\nSubtitles will look like this.';

/// The 字幕样式 settings: size, position, colour, edge and weight, with a
/// preview over a dark frame.
class SubtitleStylePage extends StatefulWidget {
  const SubtitleStylePage({super.key, required this.store});

  final SubtitleStyleStore store;

  @override
  State<SubtitleStylePage> createState() => _SubtitleStylePageState();
}

class _SubtitleStylePageState extends State<SubtitleStylePage> {
  SubtitleStyleStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    unawaited(_store.load());
  }

  // Changes the latest style, so that quick presses add up.
  void _change(SubtitleStyle Function(SubtitleStyle style) change) =>
      unawaited(_store.update(change(_store.style)));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('字幕样式')),
    body: SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: _store,
        builder: (context, _) => LayoutBuilder(
          builder: (context, bounds) {
            final preview = SubtitlePreview(style: _store.style);
            if (bounds.maxWidth >= 720 || bounds.maxWidth > bounds.maxHeight) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 5,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 16),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: preview,
                      ),
                    ),
                  ),
                  Expanded(flex: 4, child: _controls(context)),
                ],
              );
            }
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: bounds.maxHeight * 0.4,
                    ),
                    child: preview,
                  ),
                ),
                Expanded(child: _controls(context)),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _controls(BuildContext context) {
    final theme = Theme.of(context);
    final style = _store.style;
    return Theme(
      // A stronger highlight shows where the remote is on TV.
      data: theme.copyWith(
        focusColor: theme.colorScheme.primary.withValues(alpha: 0.28),
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 24),
        children: [
          SubtitleSizeSteppers(store: _store, autofocus: true),
          _heading(theme, '文字颜色 · ${style.color.label}'),
          ControlRow(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                children: [
                  for (final color in SubtitleColor.values)
                    _Swatch(
                      color: color,
                      selected: style.color == color,
                      onTap: () =>
                          _change((style) => style.copyWith(color: color)),
                    ),
                ],
              ),
            ),
          ),
          _heading(theme, '边框样式'),
          ControlRow(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final edge in SubtitleEdge.values)
                    ChoiceChip(
                      label: Text(edge.label),
                      selected: style.edge == edge,
                      side: _focusSide,
                      onSelected: (_) =>
                          _change((style) => style.copyWith(edge: edge)),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            title: const Text('粗体'),
            value: style.bold,
            onChanged: (value) =>
                _change((style) => style.copyWith(bold: value)),
          ),
          ListTile(
            leading: const Icon(Icons.restart_alt_rounded),
            title: const Text('恢复默认'),
            onTap: () => unawaited(_store.reset()),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              [
                if (Platform.isAndroid)
                  'ASS 特效字幕保留原有的颜色和字体。'
                      '图形字幕（如 PGS）只在 mpv 内核中调整大小和位置。',
                '只保存在这台设备上。',
              ].join(),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _heading(ThemeData theme, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(text, style: theme.textTheme.titleSmall),
  );
}

/// A white border while focused, so that the remote's position shows on TV.
final _focusSide = WidgetStateBorderSide.resolveWith(
  (states) => states.contains(WidgetState.focused)
      ? const BorderSide(color: Colors.white, width: 2)
      : null,
);

/// A round button in [color], ticked while [selected].
class _Swatch extends StatefulWidget {
  const _Swatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final SubtitleColor color;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_Swatch> createState() => _SwatchState();
}

class _SwatchState extends State<_Swatch> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final ring = _focused
        ? Colors.white
        : widget.selected
        ? Theme.of(context).colorScheme.primary
        : Colors.transparent;
    return Tooltip(
      message: widget.color.label,
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        selected: widget.selected,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: widget.onTap,
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: Container(
            width: 48,
            height: 48,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: ring, width: 2),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: widget.color.color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.black26),
              ),
              child: widget.selected
                  ? const Icon(
                      Icons.check_rounded,
                      size: 22,
                      color: Colors.black87,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

/// Keeps the remote's left and right on one row of controls, in reading
/// order. Without it they can jump to a control in another row once the
/// row ends.
class ControlRow extends StatelessWidget {
  const ControlRow({super.key, required this.child});

  final Widget child;

  KeyEventResult _key(FocusNode row, KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => -1,
      LogicalKeyboardKey.arrowRight => 1,
      _ => 0,
    };
    if (step == 0 || event is KeyUpEvent) return KeyEventResult.ignored;
    // Controls overlapping vertically share a line, even when the focus
    // border shifts one by a pixel.
    final items = row.traversalDescendants.toList()
      ..sort(
        (a, b) => a.rect.bottom > b.rect.top && b.rect.bottom > a.rect.top
            ? a.rect.left.compareTo(b.rect.left)
            : a.rect.top.compareTo(b.rect.top),
      );
    final index = items.indexOf(FocusManager.instance.primaryFocus!);
    if (index < 0) return KeyEventResult.ignored;
    if (index + step >= 0 && index + step < items.length) {
      items[index + step].requestFocus();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _key,
    child: child,
  );
}

/// [style] on one Chinese and one English line over a dark frame.
class SubtitlePreview extends StatelessWidget {
  const SubtitlePreview({super.key, required this.style});

  final SubtitleStyle style;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 16 / 9,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0D1216), Color(0xFF27313A), Color(0xFF4B5763)],
          ),
        ),
        child: SubtitleLayer(text: subtitlePreviewText, style: style),
      ),
    ),
  );
}

/// 字号 and 位置, each with buttons to step it down and up.
class SubtitleSizeSteppers extends StatelessWidget {
  const SubtitleSizeSteppers({
    super.key,
    required this.store,
    this.autofocus = false,
  });

  final SubtitleStyleStore store;

  /// Focuses 放大字幕, the step wanted most often.
  final bool autofocus;

  // Steps from the latest style, so that quick presses add up.
  VoidCallback _step(SubtitleStyle Function(SubtitleStyle style) change) =>
      () => unawaited(store.update(change(store.style)));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) => ControlRow(
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SubtitleStepper(
            label: '字号',
            value: store.style.sizeLabel,
            down: (
              icon: Icons.remove_rounded,
              tooltip: '缩小字幕',
              onPressed: _step((style) => style.smaller()),
            ),
            up: (
              icon: Icons.add_rounded,
              tooltip: '放大字幕',
              onPressed: _step((style) => style.larger()),
            ),
            autofocus: autofocus,
          ),
          SubtitleStepper(
            label: '位置',
            value: store.style.liftLabel,
            down: (
              icon: Icons.arrow_downward_rounded,
              tooltip: '字幕下移',
              onPressed: _step((style) => style.lowered()),
            ),
            up: (
              icon: Icons.arrow_upward_rounded,
              tooltip: '字幕上移',
              onPressed: _step((style) => style.raised()),
            ),
          ),
        ],
      ),
    ),
  );
}

typedef SubtitleStep = ({
  IconData icon,
  String tooltip,
  VoidCallback onPressed,
});

/// A label, then buttons to step [value] [down] and [up] around it. The
/// buttons stay enabled at the ends of the range, so that focus does not
/// jump away on TV.
class SubtitleStepper extends StatelessWidget {
  const SubtitleStepper({
    super.key,
    required this.label,
    required this.value,
    required this.down,
    required this.up,
    this.autofocus = false,
  });

  final String label;
  final String value;
  final SubtitleStep down;
  final SubtitleStep up;

  /// Focuses the [up] button.
  final bool autofocus;

  static final _style = ButtonStyle(
    side: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? const BorderSide(color: Colors.white, width: 2)
          : const BorderSide(color: Colors.white38),
    ),
  );

  Widget _button(SubtitleStep step, {bool autofocus = false}) =>
      IconButton.outlined(
        autofocus: autofocus,
        tooltip: step.tooltip,
        onPressed: step.onPressed,
        icon: Icon(step.icon),
        style: _style,
      );

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 48,
          child: Text(label, style: Theme.of(context).textTheme.titleSmall),
        ),
        _button(down),
        SizedBox(
          width: 84,
          child: Text(
            value,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
        _button(up, autofocus: autofocus),
      ],
    ),
  );
}
