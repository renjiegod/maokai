import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../emby/models.dart' show recordFailure;

/// The brightness of the player's window on Android phones, which a swipe on
/// the left half of the video changes. The system brightness stays as it is:
/// [dispose] lets the window follow it again.
class ScreenBrightness {
  ScreenBrightness({
    this._channel = const MethodChannel('maokai/screen_brightness'),
  });

  final MethodChannel _channel;
  AppLifecycleListener? _lifecycle;
  double _value = 0.5;
  bool _changed = false;
  double? _next;
  bool _sending = false;

  /// Where the next swipe starts, from 0 to 1: the player's own brightness,
  /// else the system brightness.
  double get value => _value;

  /// Reads the system brightness, and reads it again when the app returns,
  /// e.g. after it was changed in quick settings.
  void start() {
    _lifecycle ??= AppLifecycleListener(onResume: () => unawaited(_read()));
    unawaited(_read());
  }

  Future<void> _read() async {
    if (_changed) return;
    try {
      final value = await _channel.invokeMethod<double>('system');
      if (value != null && !_changed) _value = value.clamp(0.0, 1.0);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '读取屏幕亮度');
    }
  }

  /// Sets the window's brightness. While one change is on its way to
  /// Android, only the latest of the following ones is sent after it.
  void set(double value) {
    _value = value.clamp(0.0, 1.0);
    _changed = true;
    _next = _value;
    if (!_sending) unawaited(_send());
  }

  Future<void> _send() async {
    _sending = true;
    try {
      for (var value = _next; value != null; value = _next) {
        _next = null;
        await _channel.invokeMethod<void>('set', value);
      }
    } catch (error, stack) {
      recordFailure(error, stack, operation: '调整屏幕亮度');
    } finally {
      _sending = false;
    }
  }

  /// Lets the window follow the system brightness again.
  Future<void> dispose() async {
    _lifecycle?.dispose();
    _lifecycle = null;
    _next = null;
    if (!_changed) return;
    _changed = false;
    try {
      await _channel.invokeMethod<void>('restore');
    } catch (error, stack) {
      recordFailure(error, stack, operation: '恢复屏幕亮度');
    }
  }
}
