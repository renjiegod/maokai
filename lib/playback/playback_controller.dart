import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import 'playback_plan.dart';
import 'player_engine.dart';
import 'session_reporter.dart';

class PlaybackController extends ChangeNotifier {
  PlaybackController({
    required this.api,
    required this.store,
    required this._account,
    required this.engine,
    required EmbyItem item,
    required List<EmbyItem> queue,
    required this.originalOnly,
    required this.bitrate,
    bool autoplay = true,
  }) : queue = _orderedQueue(item, queue),
       autoNext = autoplay,
       item = item {
    _subscription = engine.snapshots.listen(_onSnapshot);
  }

  final EmbyApi api;
  final EmbyStore store;
  final PlayerEngine engine;
  final List<EmbyItem> queue;
  final bool originalOnly;
  final int? bitrate;
  EmbyAccount _account;

  EmbyAccount get account => _account;

  EmbyItem item;
  PlaybackPlan? plan;
  PlayerSnapshot snapshot = const PlayerSnapshot();
  List<EmbyMediaSource> sources = const [];
  bool loading = true;
  bool autoNext;
  bool supportsPictureInPicture = false;
  AppDiagnostic? error;
  int? firstFrameMilliseconds;
  final _startupWatch = Stopwatch();
  double rate = 1;
  Duration subtitleOffset = Duration.zero;
  Duration _requestedPosition = Duration.zero;
  Duration _resumeOffset = Duration.zero;
  String? _sourceId;
  bool _playWhenReady = true;
  ({
    EmbyItem entry,
    Duration start,
    String? sourceId,
    bool forceTranscode,
    bool anchored,
    bool playWhenReady,
  })?
  _pendingLoad;
  Duration? _pendingSeek;
  SessionReporter? _reporter;
  SessionReporter? _releasingReporter;
  Timer? _heartbeat;
  Timer? _startup;
  CancelToken? _negotiation;
  late final StreamSubscription<PlayerSnapshot> _subscription;
  Future<void> _transition = Future.value();
  Future<void>? _closing;
  int _generation = 0;
  String? _diagnosticId;
  bool _closed = false;
  bool _finished = false;
  bool _hasMotion = false;
  bool _hasRetriedNetwork = false;
  bool _forced = false;
  bool _pendingSelections = false;
  bool _hasReportedStart = false;
  bool _showSubtitle = true;
  String? _preferredAudioLanguage;
  String? _preferredSubtitleLanguage;

  static List<EmbyItem> _orderedQueue(EmbyItem item, List<EmbyItem> queue) {
    final existing = queue.any((entry) => entry.id == item.id);
    return existing
        ? List.unmodifiable(queue)
        : List.unmodifiable([item, ...queue]);
  }

  int get index => queue.indexWhere((entry) => entry.id == item.id);
  bool get hasPrevious => index > 0;
  bool get hasNext => index >= 0 && index + 1 < queue.length;
  bool get supportsSubtitleDelay => engine.supportsSubtitleDelay;
  Duration? get introEnd {
    final chapters = item.mediaSegments;
    for (var i = 0; i + 1 < chapters.length; i++) {
      final chapter = chapters[i];
      if (!RegExp(
        r'^(intro|opening|片头|开场)(?:$|\s)',
        caseSensitive: false,
      ).hasMatch(chapter.name.trim())) {
        continue;
      }
      final end = fromTicks(chapters[i + 1].startTicks);
      if (position >= fromTicks(chapter.startTicks) && position < end) {
        return end;
      }
    }
    return null;
  }

  Duration get position =>
      _hasMotion ? snapshot.position + _resumeOffset : _requestedPosition;
  Duration get duration {
    final negotiated = fromTicks(
      plan?.source.runTimeTicks ?? item.runtimeTicks,
    );
    if (_resumeOffset > Duration.zero && negotiated > Duration.zero) {
      return negotiated;
    }
    final current = snapshot.duration + _resumeOffset;
    return current > Duration.zero ? current : negotiated;
  }

  Future<void> begin({
    required bool resume,
    String? sourceId,
    Duration? start,
  }) async {
    if (start != null) {
      await _load(item, start, sourceId: sourceId);
      return;
    }
    final generation = _generation;
    final stored = resume && !item.userData.played
        ? await store.resumePoint(account, item.id).catchError((
            Object error,
            StackTrace stack,
          ) {
            recordFailure(error, stack, operation: '读取续播进度');
            return null;
          })
        : null;
    if (!_current(generation)) return;
    final server = resume ? item.userData.positionTicks : 0;
    final ticks = server > 0 ? server : stored;
    final requested = fromTicks(ticks);
    await _load(item, requested, sourceId: sourceId);
  }

  Future<void> changeVersion(String id) => _load(item, position, sourceId: id);

  Future<void> changeRoute(EmbyRoute route) {
    if (_closed || route.key == account.route.key) return Future.value();
    _account = account.withRoute(route);
    if (_generation == 0) {
      _update();
      return Future.value();
    }
    final releasing = _releasingReporter;
    if (releasing != null && releasing.account.route.key != route.key) {
      releasing.cancelPendingReports();
    }
    final pending = _pendingLoad;
    return _load(
      pending?.entry ?? item,
      pending?.start ?? position,
      sourceId: pending == null ? _sourceId : pending.sourceId,
      forceTranscode: pending?.forceTranscode ?? _forced,
      anchored: pending?.anchored ?? _resumeOffset > Duration.zero,
      playWhenReady: pending?.playWhenReady ?? _playWhenReady,
    );
  }

  Future<void> retry() =>
      _load(item, position, sourceId: _sourceId, playWhenReady: _playWhenReady);

  Future<void> moveEpisode(int delta) async {
    final next = index + delta;
    if (next < 0 || next >= queue.length) return;
    final entry = queue[next];
    await _load(entry, fromTicks(entry.userData.positionTicks));
  }

  Future<void> _load(
    EmbyItem entry,
    Duration start, {
    String? sourceId,
    bool forceTranscode = false,
    bool retainRetry = false,
    bool anchored = false,
    bool playWhenReady = true,
  }) {
    if (_closed) return Future.value();
    final attemptAccount = account;
    final generation = ++_generation;
    final id = (retainRetry ? _diagnosticId : null) ?? DiagnosticLog.newId();
    _diagnosticId = id;
    _negotiation?.cancel();
    _startup?.cancel();
    _heartbeat?.cancel();
    _pendingLoad = (
      entry: entry,
      start: start,
      sourceId: sourceId,
      forceTranscode: forceTranscode,
      anchored: anchored,
      playWhenReady: playWhenReady,
    );
    loading = true;
    error = null;
    _update();
    final pending = _transition.then((_) async {
      if (!_current(generation)) return;
      await _releaseAttempt(nextRoute: attemptAccount.route);
      if (!_current(generation)) return;

      _pendingLoad = null;
      item = entry;
      snapshot = PlayerSnapshot(
        generation: generation,
        state: EngineState.buffering,
      );
      _requestedPosition = start;
      _resumeOffset = anchored ? start : Duration.zero;
      _sourceId = sourceId;
      _playWhenReady = playWhenReady;
      _pendingSeek = null;
      firstFrameMilliseconds = null;
      _startupWatch
        ..reset()
        ..start();
      _hasMotion = false;
      _hasReportedStart = false;
      _finished = false;
      _forced = forceTranscode;
      _pendingSelections = true;
      if (!retainRetry) _hasRetriedNetwork = false;
      final token = CancelToken();
      _negotiation = token;

      var stage = 'capabilities';
      try {
        final caps = await engine.capabilities();
        if (!_current(generation)) return;
        supportsPictureInPicture = caps['supportsPip'] == true;
        stage = 'playback_info';
        final info = await api.playbackInfo(
          attemptAccount,
          entry.id,
          deviceProfile: deviceProfile(caps, bitrate: bitrate),
          mediaSourceId: sourceId,
          positionTicks: anchored ? toTicks(start) : 0,
          maxStreamingBitrate: bitrate,
          directPlayOnly: originalOnly,
          forceTranscode: forceTranscode,
          subtitleStreamIndex: _showSubtitle ? null : -1,
          cancelToken: token,
          diagnosticId: id,
        );
        if (!_current(generation)) {
          if (info.playSessionId case final String sessionId) {
            unawaited(
              api
                  .stopEncodings(attemptAccount, sessionId, diagnosticId: id)
                  .catchError((Object _) {}),
            );
          }
          return;
        }
        stage = 'choose_source';
        final negotiated = PlaybackPlan.resolve(
          api: api,
          account: attemptAccount,
          item: entry,
          info: info,
          sourceId: sourceId,
          originalOnly: originalOnly,
          forceTranscode: forceTranscode,
          bitrate: bitrate,
          subtitleFormats: {
            'srt',
            'subrip',
            'vtt',
            'webvtt',
            if (caps['ass'] == true) ...['ass', 'ssa'],
          },
        );
        if (anchored && !negotiated.hls) {
          throw const EmbyException(EmbyErrorKind.server, '当前片源不支持服务端跳转。');
        }

        sources = {
          for (final source in entry.mediaSources) source.id: source,
          for (final source in info.mediaSources) source.id: source,
        }.values.toList();
        plan = negotiated;
        _sourceId = negotiated.source.id;
        _reporter = SessionReporter(
          api,
          attemptAccount,
          entry,
          negotiated,
          diagnosticId: id,
        );
        stage = 'open_engine';
        await engine.open(
          PlayerOpen(
            generation: generation,
            diagnosticId: id,
            url: negotiated.url,
            route: attemptAccount.route,
            headers: api.mediaHeaders(attemptAccount, negotiated.url),
            position: anchored ? Duration.zero : start,
            subtitles: negotiated.subtitles,
            hls: negotiated.hls,
            playWhenReady: playWhenReady,
          ),
        );
        if (!_current(generation)) return;
        stage = 'configure_engine';
        if (rate != 1) await engine.speed(rate);
        if (engine.supportsSubtitleDelay && subtitleOffset != Duration.zero) {
          await engine.subtitleDelay(subtitleOffset);
        }
        if (!loading || !_current(generation)) return;
        _startup = Timer(engine.startupTimeout, () {
          if (_current(generation) && loading) {
            _handleFailure('startup_timeout', stage: 'first_frame');
          }
        });
      } catch (failure, stack) {
        if (_current(generation)) {
          _showError(
            recordFailure(
              failure,
              stack,
              operation: '打开片源',
              message: '播放器无法打开这份片源。请重试或选择其他版本。',
              id: id,
              context: {..._playbackContext, 'stage': stage},
            ),
          );
        }
      }
    });
    _transition = pending.catchError((Object failure, StackTrace stack) {
      if (_current(generation)) {
        _showError(
          recordFailure(
            failure,
            stack,
            operation: '切换播放会话',
            message: '无法切换播放会话。请重试。',
            id: id,
            context: _playbackContext,
          ),
        );
      }
    });
    return _transition;
  }

  bool _current(int generation) => !_closed && generation == _generation;

  void _onSnapshot(PlayerSnapshot next) {
    if (!_current(next.generation) || plan == null || _finished) return;
    final before = snapshot.state;
    snapshot = next;
    if (next.firstFrame || next.state == EngineState.ended) {
      if (!_hasMotion && next.firstFrame) {
        _startupWatch.stop();
        firstFrameMilliseconds = _startupWatch.elapsedMilliseconds;
      }
      _hasMotion = true;
      loading = false;
      _startup?.cancel();
    }
    if (next.state == EngineState.error) {
      _handleFailure(
        next.errorCode ?? 'playback',
        stage: 'engine_event',
        status: next.errorStatus,
        context: next.errorDetails,
        stack: next.errorStack,
      );
      return;
    }
    if (next.state == EngineState.playing) {
      _playWhenReady = true;
    } else if (next.state == EngineState.paused) {
      if (_hasMotion) _playWhenReady = false;
      if (!_playWhenReady && next.duration > Duration.zero) {
        // Some engines report readiness before rendering a paused frame.
        loading = false;
        _startup?.cancel();
      }
    }
    if (_pendingSelections &&
        (next.audioTracks.isNotEmpty || next.subtitleTracks.isNotEmpty)) {
      _pendingSelections = false;
      unawaited(_applyTrackPreferences());
    }
    final reporter = _reporter;
    if (_hasMotion && reporter != null) {
      if (!_hasReportedStart && next.state != EngineState.ended) {
        _hasReportedStart = true;
        reporter.start(_payload(reporter));
        _heartbeat = Timer.periodic(const Duration(seconds: 10), (_) {
          if (snapshot.state == EngineState.playing) {
            _reportProgress('TimeUpdate');
          }
        });
      } else if (next.state == EngineState.paused &&
          before == EngineState.playing) {
        _reportProgress('Pause');
      } else if (next.state == EngineState.playing &&
          before == EngineState.paused) {
        _reportProgress('Unpause');
      }
      if (_pendingSeek case final Duration desired) {
        if ((position - desired).abs() <= const Duration(milliseconds: 1500)) {
          _pendingSeek = null;
          _reportProgress('TimeUpdate');
        }
      }
    }
    if (next.state == EngineState.ended) {
      _finished = true;
      _heartbeat?.cancel();
      if (autoNext && hasNext) {
        unawaited(moveEpisode(1));
      } else {
        unawaited(_releaseAttempt(keepDisplay: true));
      }
    }
    _update();
  }

  Map<String, Object?> get _playbackContext => {
    ...account.route.diagnosticContext,
    'engine': engine.runtimeType.toString(),
    'generation': _generation,
    'delivery': ?plan?.mode.name,
    'positionMs': position.inMilliseconds,
    'elapsedMs': _startupWatch.elapsedMilliseconds,
  };

  void _handleFailure(
    String code, {
    required String stage,
    int? status,
    Map<String, Object?> context = const {},
    StackTrace? stack,
  }) {
    if (_closed || error != null) return;
    final active = plan;
    final start = position;
    final retryNetwork =
        !_hasRetriedNetwork &&
        const {'network', 'network_timeout'}.contains(code);
    final retryTranscode =
        !originalOnly &&
        !_forced &&
        active?.mode != DeliveryMode.transcode &&
        const {
          'unsupported_format',
          'decode',
          'startup_timeout',
        }.contains(code);
    final failure = DiagnosticLog.shared.record(
      id: _diagnosticId,
      operation: '播放媒体',
      code: code,
      message: switch (code) {
        'proxy_unreachable' => '连不到电脑上的 Clash。请检查电脑、代理端口和局域网。',
        'proxy_auth' => 'Clash 代理认证失败，请检查代理账号和密码。',
        'proxy_tunnel' => 'Clash 未能连接 Emby。请检查出站规则和服务器地址。',
        'tls' => 'Emby 的 HTTPS 证书校验失败。',
        'http_401' => 'Emby 登录已失效。请重新登录后再播放。',
        'http_403' => '当前账号没有播放此片源的权限。',
        'http_404' => 'Emby 找不到当前片源。',
        'http_error' => 'Emby 媒体请求失败。',
        'network' => '播放时媒体连接中断。请检查网络后重试。',
        'network_timeout' => '媒体线路超时。请检查网络后重试。',
        'unsupported_format' || 'decode' => '设备无法解码当前片源。可以换版本或降低画质。',
        'startup_timeout' => '等待视频首帧超时。',
        'external_resource_auth' => '媒体资源要求独立授权。',
        _ => '播放失败。请重试或选择其他版本。',
      },
      statusCode: status,
      stackTrace: stack,
      context: {
        ..._playbackContext,
        ...context,
        'stage': stage,
        if (retryNetwork) 'recovery': 'retry_network',
        if (retryTranscode) 'recovery': 'force_transcode',
      },
    );
    if (retryNetwork) {
      _hasRetriedNetwork = true;
      unawaited(
        _load(
          item,
          start,
          sourceId: _sourceId,
          forceTranscode: _forced,
          retainRetry: true,
          anchored: _resumeOffset > Duration.zero,
          playWhenReady: _playWhenReady,
        ),
      );
      return;
    }
    if (retryTranscode) {
      unawaited(
        _load(
          item,
          start,
          sourceId: _sourceId,
          forceTranscode: true,
          retainRetry: true,
          playWhenReady: _playWhenReady,
        ),
      );
      return;
    }
    _showError(failure);
  }

  void _showError(AppDiagnostic failure) {
    error = failure;
    loading = false;
    _startup?.cancel();
    _heartbeat?.cancel();
    _update();
  }

  Map<String, Object?> _payload(SessionReporter reporter) => reporter.payload(
    position: position,
    paused: snapshot.state != EngineState.playing,
    canSeek: snapshot.seekable,
    speed: rate,
    subtitleOffset: subtitleOffset.inMilliseconds / 1000,
    audioIndex: _streamIndex(snapshot.audioTracks, 'audio'),
    subtitleIndex: _showSubtitle
        ? _streamIndex(snapshot.subtitleTracks, 'subtitle')
        : -1,
  );

  int? _streamIndex(List<PlayerTrack> tracks, String type) {
    final selected = tracks.where((track) => track.selected).firstOrNull;
    if (selected == null) return null;
    if (selected.streamIndex case final int index) return index;
    final matching = plan?.source.streams.where(
      (stream) =>
          stream.type.toLowerCase() == type &&
          (selected.language == null || stream.language == selected.language),
    );
    return matching?.length == 1 ? matching!.first.index : null;
  }

  Future<void> _applyTrackPreferences() async {
    final audio = snapshot.audioTracks
        .where(
          (t) =>
              t.supported &&
              t.language != null &&
              t.language == _preferredAudioLanguage,
        )
        .firstOrNull;
    final subtitle = snapshot.subtitleTracks
        .where(
          (t) =>
              t.supported &&
              t.language != null &&
              t.language == _preferredSubtitleLanguage,
        )
        .firstOrNull;
    if (audio != null) {
      await _control('切换音轨', () => engine.selectAudio(audio.id));
    }
    if (!_showSubtitle || subtitle != null) {
      await _control(
        '切换字幕',
        () => engine.selectSubtitle(_showSubtitle ? subtitle?.id : null),
      );
    }
  }

  void _reportProgress(String event) {
    final reporter = _reporter;
    if (reporter == null) return;
    reporter.progress(_payload(reporter), event);
    if (_hasMotion) {
      unawaited(_saveResume(reporter, toTicks(position)));
    }
  }

  Future<void> _saveResume(SessionReporter reporter, int ticks) async {
    try {
      await store.saveResumePoint(reporter.account, reporter.item.id, ticks);
    } catch (error, stack) {
      recordFailure(
        error,
        stack,
        operation: '保存续播进度',
        id: reporter.diagnosticId,
      );
    }
  }

  Future<void> _releaseAttempt({
    bool keepDisplay = false,
    EmbyRoute? nextRoute,
  }) async {
    _heartbeat?.cancel();
    _startup?.cancel();
    final reporter = _reporter;
    _reporter = null;
    Future<void>? stopped;
    if (reporter != null) {
      _releasingReporter = reporter;
      final switching =
          nextRoute != null && nextRoute.key != reporter.account.route.key;
      stopped = reporter.stop(
        _payload(reporter),
        timeout: switching ? const Duration(seconds: 2) : null,
      );
      if (_hasMotion) {
        final ticks = _finished ? 0 : toTicks(position);
        unawaited(_saveResume(reporter, ticks));
      }
    }
    try {
      if (!keepDisplay && plan != null) {
        plan = null;
        try {
          await engine.stop();
        } catch (failure, stack) {
          recordFailure(
            failure,
            stack,
            operation: '停止播放器',
            id: reporter?.diagnosticId ?? _diagnosticId,
          );
        }
      }
      await stopped;
    } finally {
      if (identical(_releasingReporter, reporter)) _releasingReporter = null;
    }
  }

  Future<void> _control(
    String operation,
    Future<void> Function() command,
  ) async {
    if (_closed || plan == null) return;
    final generation = _generation;
    final id = _diagnosticId;
    final context = _playbackContext;
    try {
      await command();
    } catch (error, stack) {
      final failure = recordFailure(
        error,
        stack,
        operation: operation,
        message: '播放器未能完成操作。请重试。',
        id: id,
        context: context,
      );
      if (_current(generation)) _showError(failure);
    }
  }

  Future<void> toggle() async {
    if (_finished) {
      await _load(item, Duration.zero, sourceId: plan?.source.id);
    } else {
      final playing = snapshot.state == EngineState.playing;
      _playWhenReady = !playing;
      await _control(
        playing ? '暂停播放' : '继续播放',
        playing ? engine.pause : engine.play,
      );
    }
  }

  Future<void> seek(Duration target) async {
    if (plan == null || _finished) return;
    final bound = duration;
    final ms = target.inMilliseconds.clamp(
      0,
      bound > Duration.zero ? bound.inMilliseconds : 1 << 52,
    );
    final desired = Duration(milliseconds: ms);
    final relative = desired - _resumeOffset;
    if (snapshot.seekable && relative >= Duration.zero) {
      _pendingSeek = desired;
      var applied = false;
      await _control('跳转进度', () async => applied = await engine.seek(relative));
      if (error != null) {
        _pendingSeek = null;
        return;
      }
      if (applied) return;
      _pendingSeek = null;
    }
    if (plan?.hls == true) {
      await _load(
        item,
        desired,
        sourceId: plan!.source.id,
        forceTranscode: _forced,
        anchored: true,
        playWhenReady: _playWhenReady,
      );
    }
  }

  Future<void> setSpeed(double value) async {
    rate = value;
    await _control('调整播放速度', () => engine.speed(value));
    _reportProgress('PlaybackRateChange');
    _update();
  }

  Future<void> setSubtitleOffset(Duration value) async {
    if (!engine.supportsSubtitleDelay) return;
    await _control('调整字幕延迟', () => engine.subtitleDelay(value));
    subtitleOffset = value;
    _reportProgress('SubtitleOffsetChange');
    _update();
  }

  Future<void> audio(PlayerTrack track) async {
    _preferredAudioLanguage = track.language;
    await _control('切换音轨', () => engine.selectAudio(track.id));
    _reportProgress('AudioTrackChange');
  }

  Future<void> subtitle(PlayerTrack? track) async {
    _showSubtitle = track != null;
    _preferredSubtitleLanguage = track?.language;
    await _control('切换字幕', () => engine.selectSubtitle(track?.id));
    _reportProgress('SubtitleTrackChange');
    _update();
  }

  void toggleAutoNext() {
    autoNext = !autoNext;
    _update();
  }

  Future<bool> pictureInPicture() => engine.pictureInPicture();

  void _update() {
    if (!_closed) notifyListeners();
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    _closed = true;
    _negotiation?.cancel();
    _startup?.cancel();
    _heartbeat?.cancel();
    _closing = _transition
        .then((_) async {
          await _subscription.cancel();
          final reporting = _releaseAttempt();
          try {
            await reporting;
          } finally {
            await engine.dispose();
          }
        })
        .catchError((Object failure, StackTrace stack) {
          recordFailure(failure, stack, operation: '关闭播放器', id: _diagnosticId);
        });
    return _closing!;
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}
