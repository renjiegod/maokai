import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Material sliders reserve up/down for traversal in directional mode.
/// Scope the mode to the slider so disabled buttons retain their usual behavior.
Widget directionalSlider(bool television, Slider slider) {
  if (!television) return slider;
  return Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(navigationMode: NavigationMode.directional),
      child: slider,
    ),
  );
}

/// Vertical arrows leave the editor, including when the IME was dismissed
/// with Back. A horizontal arrow still moves the caret until it hits an edge.
class DpadTextField extends StatelessWidget {
  const DpadTextField({super.key, required this.child})
    : enabled = true,
      _edges = false;
  const DpadTextField.tv({
    super.key,
    required this.child,
    required this.enabled,
  }) : _edges = true;
  final bool _edges;
  final TextField child;
  final bool enabled;

  KeyEventResult _edge(FocusNode node, KeyEvent event) {
    final focus = FocusManager.instance.primaryFocus;
    final value = child.controller?.value;
    if (event is KeyUpEvent ||
        focus == null ||
        value == null ||
        !value.selection.isCollapsed ||
        value.composing.isValid ||
        HardwareKeyboard.instance.isShiftPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        focus.context?.findAncestorStateOfType<EditableTextState>() == null) {
      return KeyEventResult.ignored;
    }
    final caret = value.selection.extentOffset;
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft when caret == 0 => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight when caret == value.text.length =>
        TraversalDirection.right,
      _ => null,
    };
    if (direction == null || !focus.focusInDirection(direction)) {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(
          TraversalDirection.up,
          ignoreTextFields: false,
        ),
        SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(
          TraversalDirection.down,
          ignoreTextFields: false,
        ),
      },
      child: _edges
          ? Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: _edge,
              child: child,
            )
          : child,
    );
  }
}

/// Read a block taller than the screen without jumping straight from the
/// control above it to the next one. At either end, release the arrow to
/// normal page traversal. In a dialog, OK and Back return to the opener.
class TvReadingPane extends StatefulWidget {
  const TvReadingPane({super.key, required this.child, this.dialog = false});
  final Widget child;
  final bool dialog;

  @override
  State<TvReadingPane> createState() => _TvReadingPaneState();
}

class _TvReadingPaneState extends State<TvReadingPane> {
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _focused = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _read(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (widget.dialog &&
        (key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.gameButtonA)) {
      if (event is KeyDownEvent) Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    final pos = _scroll.position;
    final step = switch (key) {
      LogicalKeyboardKey.arrowUp => -0.45,
      LogicalKeyboardKey.arrowDown => 0.45,
      LogicalKeyboardKey.pageUp => -0.85,
      LogicalKeyboardKey.pageDown => 0.85,
      _ => 0.0,
    };
    if (step == 0) return KeyEventResult.ignored;
    final end = (pos.pixels + step * pos.viewportDimension).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if (end == pos.pixels && !widget.dialog) return KeyEventResult.ignored;
    pos.jumpTo(end);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: widget.dialog,
    onKeyEvent: _read,
    onFocusChange: (focused) {
      setState(() => _focused = focused);
      if (focused && !widget.dialog) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _focused) {
            Scrollable.ensureVisible(context, alignment: 0.5);
          }
        });
      }
    },
    child: Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .64,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _focused
              ? Theme.of(context).colorScheme.primary
              : Colors.transparent,
          width: 2,
        ),
      ),
      child: Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: SingleChildScrollView(controller: _scroll, child: widget.child),
      ),
    ),
  );
}
