import 'package:dio/dio.dart';

import '../emby/emby.dart';
import 'playback_plan.dart';

/// Keeps the terminal update behind the last in-flight event for this session.
class SessionReporter {
  SessionReporter(
    this.api,
    this.account,
    this.item,
    this.plan, {
    this.diagnosticId,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final PlaybackPlan plan;
  final String? diagnosticId;
  final _cancelToken = CancelToken();
  Future<void> _tail = Future.value();
  bool _started = false;
  bool _closed = false;
  bool _heartbeatQueued = false;
  Map<String, Object?>? _heartbeat;

  Map<String, Object?> payload({
    required Duration position,
    required bool paused,
    required bool canSeek,
    required double speed,
    double subtitleOffset = 0,
    int? audioIndex,
    int? subtitleIndex,
  }) => {
    'ItemId': item.id,
    'MediaSourceId': plan.source.id,
    'PlaySessionId': plan.playSessionId,
    'PositionTicks': toTicks(position),
    'IsPaused': paused,
    'CanSeek': canSeek,
    'PlayMethod': plan.mode.playMethod,
    'PlaybackRate': speed,
    'SubtitleOffset': subtitleOffset,
    'QueueableMediaTypes': ['Video'],
    'AudioStreamIndex': ?audioIndex,
    'SubtitleStreamIndex': ?subtitleIndex,
  };

  void _send(EmbyPlaybackEvent event, Map<String, Object?> body) {
    _tail = _tail.then((_) => _report(event, body)).catchError((Object _) {});
  }

  Future<void> _report(
    EmbyPlaybackEvent event,
    Map<String, Object?> body,
  ) async {
    if (_cancelToken.isCancelled) return;
    await api.report(
      account,
      event,
      body,
      diagnosticId: diagnosticId,
      cancelToken: _cancelToken,
    );
  }

  void start(Map<String, Object?> body) {
    if (_closed || _started) return;
    _started = true;
    _send(EmbyPlaybackEvent.started, body);
  }

  void cancelPendingReports() => _cancelToken.cancel();

  void progress(Map<String, Object?> body, String event) {
    if (_closed || !_started) return;
    final payload = {...body, 'EventName': event};
    if (event != 'TimeUpdate') {
      _heartbeat = null;
      _send(EmbyPlaybackEvent.progress, payload);
      return;
    }
    _heartbeat = payload;
    if (_heartbeatQueued) return;
    _heartbeatQueued = true;
    _tail = _tail
        .then((_) async {
          _heartbeatQueued = false;
          final latest = _heartbeat;
          _heartbeat = null;
          if (latest != null) {
            await _report(EmbyPlaybackEvent.progress, latest);
          }
        })
        .catchError((Object _) {});
  }

  Future<void> stop(Map<String, Object?> body, {Duration? timeout}) {
    if (_closed) return _tail;
    _closed = true;
    _heartbeat = null;
    if (_started) _send(EmbyPlaybackEvent.stopped, body);
    if (plan.mode != DeliveryMode.original) {
      _tail = _tail
          .then((_) async {
            if (_cancelToken.isCancelled) return;
            await api.stopEncodings(
              account,
              plan.playSessionId,
              diagnosticId: diagnosticId,
              cancelToken: _cancelToken,
            );
          })
          .catchError((Object _) {});
    }
    final drained = Future.any<void>([
      _tail,
      _cancelToken.whenCancel.then<void>((_) {}),
    ]);
    return timeout == null
        ? drained
        : drained.timeout(timeout, onTimeout: cancelPendingReports);
  }
}
