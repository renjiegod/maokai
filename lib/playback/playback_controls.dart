import 'dart:async';

import 'package:flutter/widgets.dart';

/// Calls [onIdle] after ten seconds of playback without input.
class PlaybackControlsTimer {
  PlaybackControlsTimer(this.onIdle);

  final VoidCallback onIdle;
  Timer? _timer;

  void update({required bool enabled, bool restart = false}) {
    if (!enabled || restart) cancel();
    if (enabled) {
      _timer ??= Timer(const Duration(seconds: 10), () {
        _timer = null;
        onIdle();
      });
    }
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}

/// Sits above the picture and any remaining prompts while allowing input
/// through to them.
const hiddenPlaybackCursor = MouseRegion(
  cursor: SystemMouseCursors.none,
  hitTestBehavior: HitTestBehavior.translucent,
  opaque: false,
);
