import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'desktop_media_source.dart';
import 'player_engine.dart';

class DesktopPlayer extends PlayerEngine {
  DesktopPlayer() {
    _controller = VideoController(_player);
    for (final stream in [
      _player.stream.playing,
      _player.stream.buffering,
      _player.stream.completed,
      _player.stream.position,
      _player.stream.buffer,
      _player.stream.duration,
      _player.stream.tracks,
      _player.stream.track,
      _player.stream.rate,
    ]) {
      _subscriptions.add(stream.listen((_) => _emit()));
    }
    _subscriptions.add(_player.stream.error.listen(_onError));
  }

  final _player = Player();
  late final VideoController _controller;
  final _snapshots = StreamController<PlayerSnapshot>.broadcast();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _fit = ValueNotifier(VideoFit.contain);

  DesktopMediaSource? _source;
  List<PlayerSubtitle> _subtitles = const [];
  String? _external;
  int _generation = -1;
  bool _active = false;
  bool _firstFrame = false;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  // A large file can need several upstream range reads before its first frame.
  @override
  Duration get startupTimeout => const Duration(seconds: 60);

  @override
  Widget surface() => ValueListenableBuilder<VideoFit>(
    valueListenable: _fit,
    // A new key rebuilds the view: media_kit keeps a forced aspect ratio
    // when the widget later passes none.
    builder: (context, fit, _) => Video(
      key: ValueKey(fit),
      controller: _controller,
      controls: NoVideoControls,
      fit: switch (fit) {
        VideoFit.cover => BoxFit.cover,
        VideoFit.fill => BoxFit.fill,
        _ => BoxFit.contain,
      },
      aspectRatio: fit.aspectRatio,
    ),
  );

  @override
  Set<VideoFit> get supportedFits => VideoFit.values.toSet();

  @override
  Future<void> fit(VideoFit value) async => _fit.value = value;

  @override
  Future<Map<String, Object?>> capabilities() async => const {
    'hasHevc': true,
    'hasAv1': true,
    'hasAc3': true,
    'hasEac3': true,
    'hasDts': true,
    'ass': true,
    'pgs': true,
  };

  bool _displayTrack(String id) => id != 'auto' && id != 'no';

  void _emit({String? failure, int? status}) {
    if (!_active || _snapshots.isClosed) return;
    final state = _player.state;
    _firstFrame |=
        (state.width ?? 0) > 0 &&
        (state.height ?? 0) > 0 &&
        state.position > Duration.zero;
    final EngineState phase;
    if (failure != null) {
      phase = EngineState.error;
    } else if (state.completed) {
      phase = EngineState.ended;
    } else if (state.buffering ||
        (!_firstFrame && state.duration == Duration.zero)) {
      phase = EngineState.buffering;
    } else if (state.playing) {
      phase = EngineState.playing;
    } else {
      phase = EngineState.paused;
    }
    _snapshots.add(
      PlayerSnapshot(
        generation: _generation,
        state: phase,
        position: state.position,
        duration: state.duration,
        buffered: state.buffer,
        firstFrame: _firstFrame,
        seekable: state.duration > Duration.zero,
        speed: state.rate,
        errorCode: failure,
        errorStatus: status,
        videoCodec: state.track.video.codec,
        audioCodec: state.track.audio.codec,
        audioTracks: [
          for (final track in state.tracks.audio.where(
            (t) => _displayTrack(t.id),
          ))
            PlayerTrack(
              id: track.id,
              label: track.title ?? track.language ?? '音轨 ${track.id}',
              language: track.language,
              format: track.codec,
              selected: state.track.audio.id == track.id,
            ),
        ],
        subtitleTracks: [
          for (final track in state.tracks.subtitle.where(
            (t) => _displayTrack(t.id) && !t.uri,
          ))
            PlayerTrack(
              id: track.id,
              label: track.title ?? track.language ?? '字幕 ${track.id}',
              language: track.language,
              format: track.codec,
              selected:
                  _external == null && state.track.subtitle.id == track.id,
            ),
          for (final track in _subtitles)
            PlayerTrack(
              id: track.id,
              label: track.label,
              language: track.language,
              streamIndex: track.index,
              selected: _external == track.id,
            ),
        ],
      ),
    );
  }

  void _onError(String error) {
    final relay = _source?.recentFailure;
    final value = error.toLowerCase();
    final code =
        relay?.code ??
        switch (value) {
          _ when value.contains('401') => 'http_401',
          _ when value.contains('403') => 'http_403',
          _ when value.contains('404') => 'http_404',
          _ when value.contains('timed out') || value.contains('timeout') =>
            'network_timeout',
          _ when value.contains('502') || value.contains('connect') =>
            'network',
          _ when value.contains('format') || value.contains('decoder') =>
            'unsupported_format',
          _ => 'playback',
        };
    _emit(failure: code, status: relay?.statusCode);
  }

  @override
  Future<void> open(PlayerOpen request) async {
    await stop();
    final platform = _player.platform;
    if (platform is NativePlayer) {
      // Let the local relay finish its upstream connection and response waits.
      await platform.setProperty('network-timeout', '35');
    }
    Uri localUrl = request.url;
    if (request.relay) {
      final source = DesktopMediaSource(
        route: request.route,
        headers: request.headers,
        diagnosticId: request.diagnosticId,
      );
      _source = source;
      await source.start();
      localUrl = source.expose(request.url, hls: request.hls);
    }
    _subtitles = request.subtitles;
    _generation = request.generation;
    _active = true;
    await _player.open(
      Media(localUrl.toString(), start: request.position),
      play: request.playWhenReady,
    );
    _emit();
  }

  @override
  Future<void> play() => _player.play();
  @override
  Future<void> pause() => _player.pause();
  @override
  Future<bool> seek(Duration position) async {
    if (_player.state.duration <= Duration.zero) return false;
    await _player.seek(position);
    return true;
  }

  @override
  Future<void> speed(double value) => _player.setRate(value);

  @override
  Future<void> volume(double value) =>
      _player.setVolume(value.clamp(0.0, 1.0) * 100);

  @override
  bool get supportsSubtitleDelay => true;

  @override
  Future<void> subtitleDelay(Duration offset) async {
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await platform.setProperty(
        'sub-delay',
        (offset.inMilliseconds / 1000).toString(),
      );
    }
  }

  @override
  Future<void> selectAudio(String id) async {
    final track = _player.state.tracks.audio
        .where((t) => t.id == id)
        .firstOrNull;
    if (track != null) await _player.setAudioTrack(track);
  }

  @override
  bool get supportsAddingSubtitles => true;

  @override
  Future<void> addSubtitle(PlayerSubtitle subtitle) async {
    _subtitles = [
      for (final track in _subtitles)
        if (track.id != subtitle.id) track,
      subtitle,
    ];
    await selectSubtitle(subtitle.id);
  }

  @override
  Future<void> selectSubtitle(String? id) async {
    final external = _subtitles.where((t) => t.id == id).firstOrNull;
    // Files on this device load directly; addresses go through the relay.
    final address = external == null
        ? null
        : external.url.scheme == 'file'
        ? external.url.toFilePath()
        : _source?.expose(external.url).toString();
    if (external != null && address != null) {
      _external = id;
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(
          address,
          title: external.label,
          language: external.language,
        ),
      );
    } else {
      _external = null;
      final track = _player.state.tracks.subtitle
          .where((t) => t.id == id)
          .firstOrNull;
      await _player.setSubtitleTrack(track ?? SubtitleTrack.no());
    }
    _emit();
  }

  @override
  Future<void> stop() async {
    final wasActive = _active;
    _active = false;
    _firstFrame = false;
    _external = null;
    _subtitles = const [];
    final source = _source;
    _source = null;
    try {
      if (wasActive) await _player.stop();
    } finally {
      await source?.close();
    }
  }

  @override
  Future<void> dispose() async {
    try {
      await stop();
    } finally {
      for (final subscription in _subscriptions) {
        await subscription.cancel();
      }
      await _player.dispose();
      await _snapshots.close();
      _fit.dispose();
    }
  }
}
