import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../audio/mpv_audio.dart';
import '../diagnostics.dart';
import '../subtitles/subtitle_style.dart';
import 'anime4k.dart';
import 'anime4k_mpv.dart';
import 'desktop_media_source.dart';
import 'mpv_statistics.dart';
import 'player_engine.dart';
import 'subtitle_rendering.dart';

/// Platform settings for [MediaKitPlayer].
class MediaKitSetup {
  const MediaKitSetup({
    this.player = const PlayerConfiguration(),
    this.video = const VideoControllerConfiguration(),
    this.properties = _noProperties,
    this.capabilities = _desktopCapabilities,
    this.recoverableErrors,
    this.captureWarnings = false,
    this.unresponsiveMessage = '播放器暂时没有响应。可以稍后重试或退出播放。',
    this.shaderHwdec,
  });

  final PlayerConfiguration player;
  final VideoControllerConfiguration video;

  /// mpv properties set once before the first title opens.
  final Future<Map<String, String>> Function() properties;

  /// Reported to the Emby device profile; read again for every title.
  final FutureOr<Map<String, Object?>> Function() capabilities;

  /// mpv errors that playback recovers from by itself, such as a hardware
  /// decoder failing to start before mpv decodes in software.
  final RegExp? recoverableErrors;
  final bool captureWarnings;

  /// Shown when libmpv stops answering; see [MediaKitWatchdog].
  final String unresponsiveMessage;

  /// The `hwdec` while Anime4K runs, where the usual one may not run its
  /// shaders; see [anime4kHwdec]. Null keeps the usual one.
  final String? shaderHwdec;

  static Future<Map<String, String>> _noProperties() async => const {};

  static Map<String, Object?> _desktopCapabilities() => const {
    'hasHevc': true,
    'hasAv1': true,
    'hasAc3': true,
    'hasEac3': true,
    'hasDts': true,
    'ass': true,
    'pgs': true,
  };
}

/// Notices when libmpv stops answering, e.g. when a video decoder never
/// returns a frame. media_kit runs the commands of every player under one
/// shared lock, so a command that never finishes blocks all later players
/// too. Once one times out, later playback commands fail until the overdue
/// commands finish.
class MediaKitWatchdog {
  MediaKitWatchdog({DiagnosticLog? log}) : _log = log ?? DiagnosticLog.shared;

  /// The watchdog of this app run, shared like media_kit's lock.
  static final shared = MediaKitWatchdog();

  /// Whether any timed-out command is still pending in media_kit.
  bool get stuck => _overdue.isNotEmpty;
  final DiagnosticLog _log;
  final _overdue = <_MediaKitCommand>{};

  /// Runs [command], throwing [EngineUnresponsive] with [message] when it
  /// takes longer than [limit] or libmpv is already stuck.
  Future<T> run<T>(
    String name,
    Future<T> Function() command, {
    required Duration limit,
    required String message,
    String? diagnosticId,
    int? generation,
  }) async {
    if (_overdue.firstOrNull case final pending?) {
      throw EngineUnresponsive(
        message,
        diagnosticId: diagnosticId,
        diagnosticContext: {
          'nativeStage': name,
          'nativeCode': 'mpv_command_blocked',
          'nativeCause': pending.name,
        },
      );
    }
    final call = _MediaKitCommand(name, diagnosticId, generation);
    return command()
        .whenComplete(() {
          call.elapsed.stop();
          if (_overdue.remove(call)) {
            _record(call, 'mpv_command_returned', AppLogLevel.info);
          }
        })
        .timeout(
          limit,
          onTimeout: () {
            _overdue.add(call);
            _record(call, 'mpv_command_timeout', AppLogLevel.error);
            throw EngineUnresponsive(
              message,
              diagnosticId: call.diagnosticId,
              diagnosticContext: {
                'nativeStage': name,
                'nativeCode': 'mpv_command_timeout',
              },
            );
          },
        );
  }

  void _record(_MediaKitCommand call, String code, AppLogLevel level) {
    _log.event(
      operation: 'mpv 播放命令',
      code: code,
      level: level,
      id: call.diagnosticId,
      context: {
        'nativeStage': call.name,
        'generation': ?call.generation,
        'elapsedMs': call.elapsed.elapsedMilliseconds,
      },
    );
  }

  /// Enqueues stop or disposal even while media_kit's lock is held. The
  /// caller can close the page and relay while native cleanup waits its turn.
  Future<void> cleanup(
    String name,
    Future<void> Function() command, {
    required Duration limit,
    required String message,
    String? diagnosticId,
    int? generation,
  }) async {
    if (stuck) {
      Future<void>.sync(command).ignore();
      return;
    }
    await run(
      name,
      command,
      limit: limit,
      message: message,
      diagnosticId: diagnosticId,
      generation: generation,
    );
  }
}

class _MediaKitCommand {
  _MediaKitCommand(this.name, this._diagnosticId, this.generation);

  final String name;
  final String? _diagnosticId;
  final int? generation;
  final elapsed = Stopwatch()..start();
  late final diagnosticId = _diagnosticId ?? DiagnosticLog.newId();
}

/// libmpv through media_kit: the desktop engine, and the mpv kernel on
/// Android with the settings from `mpv_player.dart`.
class MediaKitPlayer extends PlayerEngine {
  MediaKitPlayer({MediaKitSetup setup = const MediaKitSetup()})
    : _setup = setup,
      _player = _createPlayer(setup.player) {
    _controller = VideoController(_player, configuration: setup.video);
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
      _player.stream.width,
      _player.stream.height,
    ]) {
      _subscriptions.add(stream.listen((_) => _emit()));
    }
    _subscriptions.add(_player.stream.error.listen(_onError));
    if (setup.captureWarnings) {
      _subscriptions.add(_player.stream.log.listen(_onLog));
    }
    _anime4k = Anime4kRenderer(
      _player,
      _controller,
      _fit,
      shaderHwdec: setup.shaderHwdec,
    );
  }

  static final _macOSPlayers = <NativePlayer>{};
  static bool _macOSQuitting = false;

  static Player _createPlayer(PlayerConfiguration configuration) {
    if (_macOSQuitting) throw StateError('Maokai is quitting.');
    final player = Player(configuration: configuration);
    final native = player.platform;
    if (Platform.isMacOS && native is NativePlayer) {
      _macOSPlayers.add(native);
      // Initialization may have been queued behind another player's command.
      native.future?.then((_) {
        if (_macOSQuitting) _detachWakeupCallback(native);
      }).ignore();
    }
    return player;
  }

  static Future<void> installMacOSQuitHandler() async {
    const channel = MethodChannel('maokai/playback_quit');
    channel.setMethodCallHandler((call) async {
      if (call.method != 'prepareToQuit') throw MissingPluginException();
      _macOSQuitting = true;
      // mpv can still produce events during a stalled read or seek. Remove
      // its Dart callbacks while the VM is alive, without waiting for those
      // commands (or media_kit's shared command lock).
      for (final player in _macOSPlayers) {
        _detachWakeupCallback(player);
      }
      return true;
    });
    await channel.invokeMethod<void>('ready');
  }

  static void _detachWakeupCallback(NativePlayer player) {
    if (player.ctx != nullptr) {
      player.mpv.mpv_set_wakeup_callback(player.ctx, nullptr, nullptr);
    }
  }

  final MediaKitSetup _setup;
  final _watchdog = MediaKitWatchdog.shared;
  MpvStatistics? _statistics;
  String? _hardwareDecoder;
  int? _droppedFrames;
  final Player _player;
  late final VideoController _controller;
  final _snapshots = StreamController<PlayerSnapshot>.broadcast();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _fit = ValueNotifier(VideoFit.contain);
  final _subtitleStyle = ValueNotifier(const SubtitleStyle());
  late final Anime4kRenderer _anime4k;

  DesktopMediaSource? _source;
  MpvAudio? _audio;
  @override
  MpvAudio? get onlineAudio => _audio;

  MpvAudio _audioSession(NativePlayer platform) {
    final generation = _generation;
    void check() {
      if (!_active || generation != _generation) {
        throw StateError('inactive player');
      }
    }

    return MpvAudio(
      read: (name) {
        check();
        return platform.getProperty(name);
      },
      write: (name, value) {
        check();
        return _guard(
          'set_audio_delay',
          () => platform.setProperty(name, value),
        );
      },
      command: (args) {
        check();
        return _guard(
          'external_audio',
          () => platform.command(args),
          limit: const Duration(seconds: 45),
        );
      },
      select: (id) {
        check();
        final track =
            _player.state.tracks.audio.where((t) => t.id == id).firstOrNull ??
            AudioTrack(id, null, null);
        return _guard('set_audio_track', () => _player.setAudioTrack(track));
      },
    )..addListener(_emit);
  }

  List<PlayerSubtitle> _subtitles = const [];
  String? _external;
  int _generation = -1;
  String? _diagnosticId;
  final _loggedWarnings = <(String, String, String?, bool)>{};
  bool _configured = false;
  bool _active = false;
  bool _stopping = false;
  bool _firstFrame = false;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  // A large file can need several upstream range reads before its first frame.
  @override
  Duration get startupTimeout => const Duration(seconds: 60);

  @override
  Widget surface() {
    final video = _anime4k.viewport(_video());
    if (_setup.player.libass) return video;
    return Stack(
      fit: StackFit.expand,
      children: [
        video,
        SubtitleOverlay(
          lines: _player.stream.subtitle,
          current: () => _player.state.subtitle,
          style: _subtitleStyle,
        ),
      ],
    );
  }

  Widget _video() => ValueListenableBuilder<VideoFit>(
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
      // Without libass, SubtitleOverlay draws mpv's text in the user's
      // style instead of media_kit's fixed one.
      subtitleViewConfiguration: const SubtitleViewConfiguration(
        visible: false,
      ),
    ),
  );

  @override
  Set<VideoFit> get supportedFits => VideoFit.values.toSet();

  @override
  Future<void> fit(VideoFit value) async => _fit.value = value;

  @override
  Future<Map<String, Object?>> capabilities() async =>
      await _setup.capabilities();

  bool _displayTrack(String id) => id != 'auto' && id != 'no';

  static const _commandTimeout = Duration(seconds: 10);

  /// Runs a libmpv command that normally finishes quickly; see
  /// [MediaKitWatchdog].
  Future<T> _guard<T>(
    String name,
    Future<T> Function() command, {
    Duration limit = _commandTimeout,
    PlayerOpen? request,
  }) => _watchdog.run(
    name,
    command,
    limit: limit,
    message: _setup.unresponsiveMessage,
    diagnosticId: request?.diagnosticId ?? _diagnosticId,
    generation: request?.generation ?? _generation,
  );

  Future<void> _cleanup(String name, Future<void> Function() command) =>
      _watchdog.cleanup(
        name,
        command,
        limit: _commandTimeout,
        message: _setup.unresponsiveMessage,
        diagnosticId: _diagnosticId,
        generation: _generation,
      );

  void _emit({String? failure, int? status, Object? resource}) {
    if (!_active || _snapshots.isClosed) return;
    final state = _player.state;
    final videoReady =
        (state.width ?? 0) > 0 &&
        (state.height ?? 0) > 0 &&
        state.position > Duration.zero;
    if (!_firstFrame && videoReady) {
      _firstFrame = true;
      // Before video starts, hwdec-current can be "no" even on an active
      // hardware path. Collect statistics once mpv reports decoded video.
      final platform = _player.platform;
      if (_setup.captureWarnings && platform is NativePlayer) {
        _statistics = MpvStatistics.attach(platform, (decoder, drops) {
          _hardwareDecoder = decoder;
          _droppedFrames = drops;
          _emit();
        });
      }
    }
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
        errorDetails: {'resource': ?resource},
        videoWidth: (state.width ?? 0) > 0 ? state.width : null,
        videoHeight: (state.height ?? 0) > 0 ? state.height : null,
        videoCodec: state.track.video.codec,
        audioCodec: state.track.audio.codec,
        hardwareDecoder: _hardwareDecoder,
        droppedFrames: _droppedFrames,
        audioTracks: [
          for (final track in state.tracks.audio.where(
            (t) =>
                _displayTrack(t.id) &&
                !(_audio?.hidden('audio', t.id) ?? false),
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
            (t) =>
                _displayTrack(t.id) &&
                !t.uri &&
                !(_audio?.hidden('sub', t.id) ?? false),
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
    if (_audio?.handlesError(error) ?? false) return;
    if (_setup.recoverableErrors?.hasMatch(error) ?? false) return;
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
    _emit(
      failure: code,
      status: relay?.statusCode,
      resource: relay?.context['resource'],
    );
  }

  void _onLog(PlayerLog log) {
    if ((!_active && !_stopping) ||
        !const {'warn', 'error', 'fatal'}.contains(log.level)) {
      return;
    }
    final component = switch (log.prefix.split('/').first) {
      'vd' => 'video_decoder',
      'ad' => 'audio_decoder',
      'vo' => 'video_output',
      'ao' => 'audio_output',
      'ffmpeg' || 'lavf' || 'demux' => 'demuxer',
      'cplayer' => 'player',
      _ => 'other',
    };
    final message = log.text.toLowerCase();
    final reason = switch (message) {
      _ when message.contains('could not open codec') => 'codec_open',
      _ when message.contains('error while decoding frame') => 'frame_decode',
      _ when message.contains('timeout') || message.contains('timed out') =>
        'timeout',
      _ when message.contains('http error') => 'http_error',
      _
          when message.contains('seek failed') ||
              message.contains('error seeking') =>
        'seek_failed',
      _
          when message.contains('read error') ||
              message.contains('error reading') =>
        'read_error',
      _ when message.contains('invalid data found') => 'invalid_data',
      _
          when message.contains('end of file') ||
              message.contains('ended prematurely') =>
        'end_of_file',
      _ => null,
    };
    if (!_loggedWarnings.add((component, log.level, reason, _stopping))) return;
    DiagnosticLog.shared.event(
      id: _diagnosticId,
      operation: 'mpv 播放内核',
      code: 'mpv_${log.level}',
      level: log.level == 'warn' ? AppLogLevel.warning : AppLogLevel.error,
      context: {
        'engine': 'MpvPlayer',
        'generation': _generation,
        'component': component,
        'reason': ?reason,
        if (_stopping) 'nativeStage': 'stop',
      },
    );
  }

  @override
  Future<void> open(PlayerOpen request) async {
    await stop();
    await _guard(
      'configure',
      () async {
        final platform = _player.platform;
        if (platform is NativePlayer) {
          // Let the local relay finish its upstream connection and response
          // waits.
          await platform.setProperty('network-timeout', '35');
          await platform.setProperty('audio-delay', '0');
          // An external aid from the last file must not select a different
          // language or silence the next episode.
          await platform.setProperty('aid', 'auto');
          if (!_configured) {
            for (final property in (await _setup.properties()).entries) {
              await platform.setProperty(property.key, property.value);
            }
            _configured = true;
          }
          if (_setup.player.libass) {
            await _setSubtitleStyle(platform, _subtitleStyle.value);
          }
        }
        // Anime4K chosen before the first title, after the decoder settings.
        await _anime4k.apply(quiet: true);
      },
      limit: const Duration(seconds: 20),
      request: request,
    );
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
    _diagnosticId = request.diagnosticId;
    _loggedWarnings.clear();
    _active = true;
    if (_player.platform case final NativePlayer platform) {
      _audio = _audioSession(platform);
    }
    await _guard(
      'open',
      () => _player.open(
        Media(localUrl.toString(), start: request.position),
        play: request.playWhenReady,
      ),
      limit: const Duration(seconds: 20),
    );
    _emit();
  }

  @override
  Future<void> play() => _guard('play', _player.play);
  @override
  Future<void> pause() => _guard('pause', _player.pause);
  @override
  Future<bool> seek(Duration position) async {
    if (_player.state.duration <= Duration.zero) return false;
    await _guard('seek', () => _player.seek(position));
    return true;
  }

  @override
  Future<void> speed(double value) =>
      _guard('set_rate', () => _player.setRate(value));

  @override
  Future<void> volume(double value) => _guard(
    'set_volume',
    () => _player.setVolume(value.clamp(0.0, 1.0) * 100),
  );

  @override
  bool get supportsAnime4k => true;

  @override
  Future<void> anime4k(Anime4kPreset? preset) async {
    _anime4k.wanted = preset;
    if (_configured) await _guard('apply_anime4k', _anime4k.apply);
  }

  @override
  bool get supportsSubtitleDelay => true;

  @override
  Future<void> subtitleDelay(Duration offset) async {
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await _guard(
        'set_subtitle_delay',
        () => platform.setProperty(
          'sub-delay',
          (offset.inMilliseconds / 1000).toString(),
        ),
      );
    }
  }

  @override
  Future<void> subtitleStyle(SubtitleStyle style) async {
    _subtitleStyle.value = style;
    final platform = _player.platform;
    // Before mpv is configured, the next open sets the style.
    if (!_setup.player.libass || !_configured || platform is! NativePlayer) {
      return;
    }
    await _guard(
      'set_subtitle_style',
      () => _setSubtitleStyle(platform, style),
    );
  }

  Future<void> _setSubtitleStyle(
    NativePlayer platform,
    SubtitleStyle style,
  ) async {
    for (final property in mpvSubtitleProperties(style).entries) {
      await platform.setProperty(property.key, property.value);
    }
  }

  @override
  Future<void> selectAudio(String id) async {
    final audio = _audio;
    if (audio != null && audio.active != null) {
      await audio.restore(id: id);
      return;
    }
    final track = _player.state.tracks.audio
        .where((t) => t.id == id)
        .firstOrNull;
    if (track != null) {
      await _guard('set_audio_track', () => _player.setAudioTrack(track));
    }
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
      // sub-add waits for the file. Emby may have to extract the track first.
      await _guard(
        'add_subtitle',
        () => _player.setSubtitleTrack(
          SubtitleTrack.uri(
            address,
            title: external.label,
            language: external.language,
          ),
        ),
        limit: const Duration(minutes: 1),
      );
    } else {
      _external = null;
      final track = _player.state.tracks.subtitle
          .where((t) => t.id == id)
          .firstOrNull;
      await _guard(
        'set_subtitle_track',
        () => _player.setSubtitleTrack(track ?? SubtitleTrack.no()),
      );
    }
    _emit();
  }

  @override
  Future<void> stop() async {
    final wasActive = _active;
    _active = false;
    final audio = _audio;
    _audio = null;
    // Keep releasing the main player even if a share fails to close.
    final closingAudio = audio?.close().catchError((Object _) {});

    _statistics?.dispose();
    _statistics = null;
    _firstFrame = false;
    _hardwareDecoder = null;
    _droppedFrames = null;
    _external = null;
    _subtitles = const [];
    // An in-flight relay read can keep mpv.stop waiting for the upstream
    // timeout. Close both ends together before opening the next route.
    final source = _source;
    _source = null;
    await Future.wait<void>([
      ?source?.close(),
      ?closingAudio,
      if (wasActive)
        _cleanup('stop', () async {
          _stopping = true;
          try {
            await _player.stop();
          } finally {
            _stopping = false;
          }
        }),
    ]);
  }

  @override
  Future<void> dispose() async {
    try {
      await stop();
    } finally {
      _anime4k.dispose();
      for (final subscription in _subscriptions) {
        await subscription.cancel();
      }
      try {
        await _cleanup('dispose', _disposePlayer);
      } finally {
        await _snapshots.close();
        _fit.dispose();
        _subtitleStyle.dispose();
      }
    }
  }

  Future<void> _disposePlayer() async {
    await _player.dispose();
    // The watchdog can return with this disposal still queued. Keep the
    // handle tracked until media_kit has actually detached its callback.
    _macOSPlayers.remove(_player.platform);
  }
}

/// libmpv on macOS and Windows.
class DesktopPlayer extends MediaKitPlayer {
  DesktopPlayer();
}
