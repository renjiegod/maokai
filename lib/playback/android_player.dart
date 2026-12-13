import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../diagnostics.dart';
import '../subtitles/subtitle_style.dart';
import 'player_engine.dart';
import 'subtitle_rendering.dart';

enum ExoMode { automatic, ffmpeg, tunneling }

class AndroidPlayer extends PlayerEngine {
  final ExoMode mode;
  AndroidPlayer({this.mode = ExoMode.automatic}) {
    _subscription = _events.listen(_onEvent, onError: _onStreamError);
  }

  static const _channel = MethodChannel('maokai/player');
  static final _events = const EventChannel('maokai/player/events')
      .receiveBroadcastStream();
  final _id = const Uuid().v4();
  final _snapshots = StreamController<PlayerSnapshot>.broadcast();
  late final StreamSubscription<dynamic> _subscription;
  int _generation = -1;
  SubtitleStyle _subtitleStyle = const SubtitleStyle();

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  void _onEvent(dynamic data) {
    if (data is! Map || data['playerId'] != _id || _snapshots.isClosed) {
      return;
    }
    List<PlayerTrack> tracks(Object? values) => values is List
        ? values.whereType<Map>().map(PlayerTrack.fromMap).toList()
        : const [];
    Duration time(String key) => Duration(
      milliseconds: (data[key] as num?)?.toInt().clamp(0, 1 << 52) ?? 0,
    );
    int? positiveInt(Object? value) {
      final number = (value as num?)?.toInt();
      return number != null && number > 0 ? number : null;
    }
    _snapshots.add(
      PlayerSnapshot(
        generation: (data['generation'] as int?) ?? _generation,
        state:
            EngineState.values.asNameMap()[data['state']] ?? EngineState.idle,
        position: time('positionMs'),
        duration: time('durationMs'),
        buffered: time('bufferedPositionMs'),
        seekable: data['seekable'] == true,
        firstFrame: data['firstFrame'] == true,
        speed: (data['speed'] as num?)?.toDouble() ?? 1,
        audioTracks: tracks(data['audioTracks']),
        subtitleTracks: tracks(data['subtitleTracks']),
        errorCode: data['errorCode']?.toString(),
        errorStatus: nativeHttpStatus(data['errorDetails']),
        errorDetails: nativeDiagnosticDetails(data['errorDetails']),
        videoWidth: positiveInt(data['videoWidth']),
        videoHeight: positiveInt(data['videoHeight']),
        videoCodec: data['videoCodec'] as String?,
        audioCodec: data['audioCodec'] as String?,
        hardwareDecoder: data['videoDecoder'] as String?,
        audioDecoder: data['audioDecoder'] as String?,
        tunneling: data['tunneling'] as bool?,
        decoderRetry: data['decoderRetry'] as String?,
        droppedFrames: data['droppedFrames'] as int?,
        inPictureInPicture: data['inPictureInPicture'] == true,
      ),
    );
  }

  void _onStreamError(Object error, StackTrace stack) {
    if (!_snapshots.isClosed) {
      _snapshots.add(
        PlayerSnapshot(
          generation: _generation,
          state: EngineState.error,
          errorCode: 'native_player',
          errorDetails: diagnosticCause(error),
          errorStack: stack,
        ),
      );
    }
  }

  Future<void> _command(
    String name, [
    Map<String, Object?> fields = const {},
  ]) => _channel.invokeMethod<void>(name, {'playerId': _id, ...fields});

  @override
  Widget surface() => PlatformViewLink(
    viewType: 'maokai/player',
    surfaceFactory: (context, controller) => AndroidViewSurface(
      controller: controller as AndroidViewController,
      gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
    ),
    onCreatePlatformView: (params) {
      final controller = PlatformViewsService.initSurfaceAndroidView(
        id: params.id,
        viewType: 'maokai/player',
        layoutDirection: TextDirection.ltr,
        creationParams: {'playerId': _id},
        creationParamsCodec: const StandardMessageCodec(),
        onFocus: () => params.onFocusChanged(true),
      );
      controller.addOnPlatformViewCreatedListener(params.onPlatformViewCreated);
      unawaited(controller.create());
      return controller;
    },
  );

  @override
  Future<Map<String, Object?>> capabilities() async =>
      await _channel.invokeMapMethod<String, Object?>('capabilities') ??
      const {};

  @override
  Future<void> open(PlayerOpen request) {
    _generation = request.generation;
    return _command('open', {
      'generation': request.generation,
      'exoMode': mode.name,
      'url': request.url.toString(),
      'route': request.route.toPlatformMap(),
      'headers': request.headers,
      'positionMs': request.position.inMilliseconds,
      'playWhenReady': request.playWhenReady,
      'mimeType': request.hls ? 'application/x-mpegURL' : null,
      'subtitles': request.subtitles.map((track) => track.toMap()).toList(),
      'subtitleStyle': androidSubtitleStyle(_subtitleStyle),
    });
  }

  @override
  Future<void> subtitleStyle(SubtitleStyle style) async {
    _subtitleStyle = style;
    // Before the first title, the open request carries the style.
    if (_generation < 0) return;
    await _command('subtitleStyle', {'style': androidSubtitleStyle(style)});
  }

  @override
  Future<void> play() => _command('play');
  @override
  Future<void> pause() => _command('pause');
  @override
  Future<bool> seek(Duration position) async =>
      await _channel.invokeMethod<bool>('seek', {
        'playerId': _id,
        'positionMs': position.inMilliseconds,
      }) ??
      false;
  @override
  Future<void> speed(double value) => _command('speed', {'speed': value});
  @override
  Future<void> volume(double value) =>
      _command('volume', {'volume': value.clamp(0.0, 1.0)});
  @override
  Set<VideoFit> get supportedFits => const {
    VideoFit.contain,
    VideoFit.cover,
    VideoFit.fill,
  };
  @override
  Future<void> fit(VideoFit value) => _command('fit', {'mode': value.name});
  @override
  Future<void> selectAudio(String id) => _command('audioTrack', {'id': id});
  @override
  Future<void> selectSubtitle(String? id) =>
      _command('subtitleTrack', {'id': id});
  @override
  Future<bool> pictureInPicture() async =>
      await _channel.invokeMethod<bool>('pictureInPicture', {
        'playerId': _id,
        'generation': _generation,
      }) ??
      false;
  @override
  Future<void> stop() => _command('close');
  @override
  Future<void> dispose() async {
    try {
      await stop();
    } finally {
      await _subscription.cancel();
      await _snapshots.close();
    }
  }
}
