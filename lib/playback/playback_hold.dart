import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../emby/models.dart' show recordFailure;

/// Keeps playback from starting while the app lock covers the app. The lock
/// screen already covers Flutter's own controls; this covers what reaches
/// players another way. On Android those are media keys from headsets and
/// TV remotes, Bluetooth devices and other apps controlling the ExoPlayer
/// media session (which can still pause), and the mpv kernel resuming once
/// a call ends.
class PlaybackHold {
  PlaybackHold({
    this._channel = const MethodChannel('maokai/playback_hold'),
    bool? android,
  }) : _android = android ?? Platform.isAndroid;

  static final instance = PlaybackHold();

  final MethodChannel _channel;
  final bool _android;
  bool _held = false;

  /// Whether playback may not start.
  bool get held => _held;

  set held(bool value) {
    if (value == _held) return;
    _held = value;
    if (_android) unawaited(_send(value));
  }

  /// Holds playback whenever [covered] says so, checked each time [changes]
  /// notifies, such as while the app lock's screen shows.
  void follow(Listenable changes, bool Function() covered) {
    void update() => held = covered();
    changes.addListener(update);
    update();
  }

  Future<void> _send(bool value) async {
    try {
      await _channel.invokeMethod<void>('set', value);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '同步播放锁定');
    }
  }
}
