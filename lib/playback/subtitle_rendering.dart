import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../subtitles/subtitle_style.dart';
import 'player_engine.dart';

/// mpv options that draw text subtitles in [style] when libass renders
/// them. The bundled mpv (0.36) has no `sub-border-style`: a visible
/// `sub-back-color` already draws a box, padded by `sub-shadow-offset`.
///
/// `sub-ass-override=scale` applies `sub-scale` to the dialogue of ASS
/// subtitles and `sub-pos` to their bottom lines while keeping their own
/// styling and typesetting. Image subtitles such as PGS follow both, too.
Map<String, String> mpvSubtitleProperties(SubtitleStyle style) {
  String color(Color value) =>
      '#${value.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';
  final (border, shadow, back) = switch (style.edge) {
    SubtitleEdge.outline => ('3', '0', 0x00000000),
    SubtitleEdge.shadow => ('0', '2.5', 0x00000000),
    SubtitleEdge.box => ('0', '5', 0x99000000),
  };
  return {
    'sub-ass-override': 'scale',
    'sub-scale': style.scale.toStringAsFixed(2),
    'sub-pos': '${100 - style.lift}',
    'sub-color': color(style.color.color),
    'sub-bold': style.bold ? 'yes' : 'no',
    'sub-border-color': '#FF000000',
    'sub-border-size': border,
    'sub-shadow-color': '#C0000000',
    'sub-shadow-offset': shadow,
    'sub-back-color': color(Color(back)),
  };
}

/// What the ExoPlayer bridge needs to style Media3's subtitle view; see
/// `SubtitleAppearance.kt`.
Map<String, Object?> androidSubtitleStyle(SubtitleStyle style) => {
  'size': style.size,
  'lift': style.lift,
  'color': style.color.color.toARGB32(),
  'edge': style.edge.name,
  'bold': style.bold,
};

/// Keeps [engine] drawing subtitles in the style of [store], also after the
/// style changes in the settings or the player.
class SubtitleStyleBinding {
  SubtitleStyleBinding(this.engine, this.store) {
    store.addListener(_apply);
    // The saved style once it is read, or right away if it already was.
    unawaited(store.load().then((_) => _apply()));
  }

  final PlayerEngine engine;
  final SubtitleStyleStore store;
  SubtitleStyle? _applied;
  bool _bound = true;

  void _apply() {
    final style = store.style;
    if (!_bound || style == _applied) return;
    _applied = style;
    unawaited(
      engine.subtitleStyle(style).catchError((Object error) {
        // Subtitles keep their previous look; the next title tries again.
        debugPrint('Subtitle style not applied: $error');
      }),
    );
  }

  void dispose() {
    _bound = false;
    store.removeListener(_apply);
  }
}

/// Subtitles drawn by Flutter for libmpv without libass: the [lines] mpv
/// reports, starting from the [current] ones, in [style] near the bottom of
/// the video area.
class SubtitleOverlay extends StatelessWidget {
  const SubtitleOverlay({
    super.key,
    required this.lines,
    required this.current,
    required this.style,
  });

  final Stream<List<String>> lines;
  final List<String> Function() current;
  final ValueListenable<SubtitleStyle> style;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: StreamBuilder<List<String>>(
      stream: lines,
      initialData: current(),
      builder: (context, snapshot) => ValueListenableBuilder<SubtitleStyle>(
        valueListenable: style,
        builder: (context, style, _) => SubtitleLayer(
          text: [
            for (final line in snapshot.data ?? const <String>[])
              if (line.trim().isNotEmpty) line.trim(),
          ].join('\n'),
          style: style,
        ),
      ),
    ),
  );
}
