import 'dart:async';

import 'package:flutter/foundation.dart';

/// What the sleep timer waits for.
enum SleepMode { off, timed, endOfItem }

/// Pauses playback after a chosen time or at the end of the current title.
///
/// The countdown follows wall-clock time, so it keeps running while playback
/// is paused or buffering, like a bedside timer.
class SleepTimer extends ChangeNotifier {
  SleepTimer({required this.onExpire, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  static const choices = [
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(minutes: 45),
    Duration(minutes: 60),
    Duration(minutes: 90),
  ];

  /// Called once when a timed countdown runs out.
  final VoidCallback onExpire;
  final DateTime Function() _now;
  Timer? _ticker;
  DateTime? _deadline;
  Duration? _length;
  SleepMode _mode = SleepMode.off;
  bool _disposed = false;

  SleepMode get mode => _mode;
  bool get active => _mode != SleepMode.off;

  /// The countdown length that was chosen, for marking the menu entry.
  Duration? get length => _length;

  /// Time left on a timed countdown, never negative.
  Duration? get remaining {
    final deadline = _deadline;
    if (_mode != SleepMode.timed || deadline == null) return null;
    final left = deadline.difference(_now());
    return left.isNegative ? Duration.zero : left;
  }

  /// A short label for the controls, such as 28:41 or 本集结束.
  String? get label => switch (_mode) {
    SleepMode.off => null,
    SleepMode.endOfItem => '本集结束',
    SleepMode.timed => _clock(remaining ?? Duration.zero),
  };

  void start(Duration length) {
    _ticker?.cancel();
    _mode = SleepMode.timed;
    _length = length;
    _deadline = _now().add(length);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => tick());
    _changed();
  }

  /// Pauses when the current title ends instead of playing the next one.
  void stopAtEnd() {
    _ticker?.cancel();
    _ticker = null;
    _deadline = null;
    _length = null;
    _mode = SleepMode.endOfItem;
    _changed();
  }

  void cancel() {
    if (_mode == SleepMode.off) return;
    _clear();
    _changed();
  }

  /// Consumes an end-of-title timer when the title finishes. Returns whether
  /// playback should stop here.
  bool consumeEndOfItem() {
    if (_mode != SleepMode.endOfItem) return false;
    _clear();
    _changed();
    return true;
  }

  /// Checks the countdown. The periodic timer calls this every second.
  @visibleForTesting
  void tick() {
    if (_mode != SleepMode.timed) return;
    if (remaining == Duration.zero) {
      _clear();
      _changed();
      onExpire();
    } else {
      _changed();
    }
  }

  void _clear() {
    _ticker?.cancel();
    _ticker = null;
    _deadline = null;
    _length = null;
    _mode = SleepMode.off;
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  static String _clock(Duration value) {
    final total = (value.inMilliseconds / 1000).ceil();
    final hours = total ~/ 3600;
    final minutes = (total ~/ 60 % 60).toString().padLeft(2, '0');
    final seconds = (total % 60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    super.dispose();
  }
}
