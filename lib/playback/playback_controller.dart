import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import '../emby/uhd.dart';
import '../emby/uhd_account.dart';
import '../emby/uhd_usage.dart';
import '../network/global_proxy.dart';
import 'decoder_recovery.dart';
import 'direct_media.dart';
import 'external_player.dart';
import 'playback_plan.dart';
import 'playback_routes.dart';
import 'player_engine.dart';
import 'session_reporter.dart';
import 'sleep_timer.dart';
import 'subtitle_cues.dart';
import 'uhd_routes.dart';

class PlaybackController extends ChangeNotifier {
  PlaybackController({
    required this.api,
    required this.store,
    required this._account,
    required PlayerEngine engine,
    required EmbyItem item,
    required List<EmbyItem> queue,
    required this.originalOnly,
    required this.bitrate,
    bool autoplay = true,
    this._autoRoute = true,
    this._nextDismissed = false,
    DateTime Function()? clock,
    GlobalProxySettings? proxy,
    this.direct,
    this._originalRetryItemId,
    this._originalRetryCode = 'mpv_software_decode',
    this.decoderMemory,
    this.uhdRoutes,
    this.checkUhdBudget,
    this.createDecoder,
    this.onDecoderChanged,
  }) : _engine = engine,
       _clock = clock ?? DateTime.now,
       queue = _orderedQueue(item, queue),
       autoNext = autoplay,
       _proxy = proxy ?? globalProxy,
       item = item {
    _subscription = engine.snapshots.listen(_onSnapshot);
    sleep = SleepTimer(onExpire: _sleepExpired, now: clock)
      ..addListener(_update);
    _effectiveProxy = _proxy.active;
    _proxyConnection = _proxy.connection.value;
    _proxy.addListener(_onProxySettingsChanged);
    _proxy.connection.addListener(_onProxyConnectionChanged);
  }

  /// Seconds the next-episode card counts down before it plays.
  static const nextCountdown = 10;
  static const _compatibilityBitrate = 8000000;

  final EmbyApi api;
  final EmbyStore store;
  PlayerEngine _engine;
  PlayerEngine get engine => _engine;
  final List<EmbyItem> queue;
  final DecoderMemory? decoderMemory;
  final UhdRoutes? uhdRoutes;
  final Future<bool> Function(
    EmbyAccount,
    UhdEstimate,
    UhdQuota,
    bool Function(),
  )?
  checkUhdBudget;
  (String, String, DeliveryMode)? _budgetChecked;
  bool _choosingInitial = false;
  bool get choosingInitial => _choosingInitial;
  final PlayerEngine Function(DecoderRecoveryMode?)? createDecoder;
  final void Function(PlayerEngine)? onDecoderChanged;
  final DateTime Function() _clock;
  final _stablePlayback = StablePlayback();
  final _attemptedModes = <DecoderRecoveryMode?>{};
  DecoderRecoveryMode? _mode;
  DecoderRecoveryMode? get recoveryMode => _mode;
  DecoderRecoveryMode? get requestedRecovery =>
      _pendingLoad?.recoveryMode ?? _mode;
  DecoderRecoveryMode? _remembered;
  bool _learningComplete = false;
  bool get canTrySoftware =>
      createDecoder != null &&
      _mode != DecoderRecoveryMode.software &&
      (_attemptedModes.contains(DecoderRecoveryMode.compatible) ||
          _originalMediaFailure != null);
  final bool originalOnly;
  final int? bitrate;

  /// A software retry uses the original stream for this title.
  final String? _originalRetryItemId;
  final String _originalRetryCode;
  final GlobalProxySettings _proxy;
  EmbyProxy? _effectiveProxy;
  late ProxyConnection _proxyConnection;
  bool _proxyRecoveredDuringAttempt = false;
  DateTime? _bufferingSince;
  final _routes = PlaybackRoutes();
  bool _autoRoute;
  bool get autoRoute => _autoRoute;
  Timer? _bufferTimer;
  CancelToken? _routeProbe;
  String? _routeFailureCode;
  bool get checkingRoutes => _routeProbe != null;
  bool _switchingAutomatically = false;
  bool get switchingAutomatically => loading && _switchingAutomatically;
  Duration? _failurePosition;

  /// Plays downloaded or network-storage titles without the Emby server.
  final DirectPlayback? direct;
  EmbyAccount _account;

  EmbyAccount get account => _account;

  /// The selected source, including during a retry that failed to open it.
  String? get currentSourceId => _sourceId;

  String? get externalSourceId {
    if (_closed || loading || direct != null || account.token.isEmpty) {
      return null;
    }
    return _sourceId ?? item.mediaSources.singleOrNull?.id;
  }

  Future<bool> openExternal(ExternalPlayer external, String target) async {
    final source = externalSourceId;
    if (source == null || source.isEmpty) return false;
    final generation = _generation;
    if (error == null) await pause();
    if (!_current(generation)) return false;
    return external.launch(
      target: target,
      api: api,
      account: account,
      route: _proxy.routeFor(account.route),
      itemId: item.id,
      sourceId: source,
      position: position,
      stillCurrent: () => _current(generation),
    );
  }

  EmbyItem item;
  PlaybackPlan? plan;

  /// The media of the title on screen when it plays directly, else null.
  DirectMedia? directMedia;
  DirectMedia? _directAttempt;
  PlayerSnapshot snapshot = const PlayerSnapshot();
  List<EmbyMediaSource> sources = const [];
  bool loading = true;
  bool autoNext;
  bool supportsPictureInPicture = false;
  AppDiagnostic? error;
  int? firstFrameMilliseconds;
  // Kept if the automatic transcode attempt also fails.
  AppDiagnostic? get originalMediaFailure => _originalMediaFailure;
  AppDiagnostic? _originalMediaFailure;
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
    DecoderRecoveryMode? recoveryMode,
    bool anchored,
    bool playWhenReady,
  })?
  _pendingLoad;
  Duration? _pendingSeek;
  SessionReporter? _reporter;
  SessionReporter? _releasingReporter;
  Timer? _heartbeat;
  Timer? _startup;
  Timer? _stall;
  CancelToken? _negotiation;
  late StreamSubscription<PlayerSnapshot> _subscription;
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

  /// Pauses playback after a while or at the end of the current title.
  late final SleepTimer sleep;

  /// Whether the sleep timer paused playback, until it plays again.
  bool sleepPaused = false;
  VideoFit fit = VideoFit.contain;

  /// Whether a long press temporarily plays at [boostRate].
  bool boosted = false;
  static const boostRate = 2.0;
  double volume = 1;
  final _chapterLookups = <String>{};
  bool _nextShown = false;

  /// The load that opens paused because the sleep timer ran out while it was
  /// still starting, such as the next episode after the credits.
  int? _sleepHold;
  bool _nextDismissed;
  int _nextLeft = 0;
  Timer? _nextTicker;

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

  /// Where the closing credits start: a chapter named like 片尾 or Credits
  /// in the second half, else 30 seconds before the end.
  Duration? get creditsStart {
    final total = duration;
    final chapters = item.mediaSegments;
    for (var i = chapters.length - 1; i > 0; i--) {
      if (!RegExp(
        r'^(credits?|end\s*credits|ending|outro|ed|片尾曲?|结尾)(?:$|\s)',
        caseSensitive: false,
      ).hasMatch(chapters[i].name.trim())) {
        continue;
      }
      final start = fromTicks(chapters[i].startTicks);
      if (total > Duration.zero && start > total * 0.5 && start < total) {
        return start;
      }
    }
    if (total < const Duration(minutes: 3)) return null;
    return total - const Duration(seconds: 30);
  }

  EmbyItem? get nextItem => hasNext ? queue[index + 1] : null;

  /// Whether the viewer stopped automatic advance for this playback.
  bool get nextDismissed => _nextDismissed;

  bool get _canAutoAdvance => autoNext && !_nextDismissed;

  /// The next episode while the closing credits run, with the seconds left
  /// before it starts when it will start by itself.
  ({EmbyItem item, int? secondsLeft})? get nextPrompt {
    final next = nextItem;
    if (next == null || !_nextShown || _nextDismissed) return null;
    return (item: next, secondsLeft: _nextTicker == null ? null : _nextLeft);
  }

  /// The chapter that contains the playback position, or -1.
  int get chapterIndex {
    final chapters = item.mediaSegments;
    final now = position;
    var found = -1;
    for (var i = 0; i < chapters.length; i++) {
      if (fromTicks(chapters[i].startTicks) <= now) found = i;
    }
    return found;
  }

  /// Indexes from here on mark subtitle files attached while playing, such
  /// as downloaded online subtitles, apart from Emby's own streams.
  static const attachedSubtitleBase = 100000;

  List<PlayerSubtitle> _attached = const [];
  String? _attachedItem;
  int? _attachedShown;
  int? _pendingSubtitle;

  /// Subtitle files attached to the title on screen; they are side-loaded
  /// again whenever it reopens.
  List<PlayerSubtitle> get attachedSubtitles =>
      _attachedItem == item.id ? _attached : const [];

  /// The index of the attached subtitle on screen, if one is.
  int? get attachedSubtitleShown =>
      _attachedItem == item.id ? _attachedShown : null;

  /// Adds a subtitle file to the title on screen and shows it. Engines that
  /// cannot add one while playing reopen the title where it is.
  Future<void> attachSubtitle(PlayerSubtitle subtitle) async {
    if (_closed || plan == null) return;
    if (_attachedItem != item.id) {
      _attached = const [];
      _attachedItem = item.id;
    }
    _attached = [
      for (final attached in _attached)
        if (attached.index != subtitle.index) attached,
      subtitle,
    ];
    _attachedShown = subtitle.index;
    _showSubtitle = true;
    _preferredSubtitleLanguage = null;
    if (engine.supportsAddingSubtitles) {
      await _control('加载字幕', () => engine.addSubtitle(subtitle));
      _update();
      return;
    }
    await _load(
      item,
      position,
      sourceId: _sourceId,
      forceTranscode: _forced,
      recoveryMode: _mode,
      anchored: _resumeOffset > Duration.zero,
      playWhenReady: _playWhenReady,
    );
  }

  /// Forgets an attached subtitle, hiding it if it is on screen. Engines
  /// keep the track until the title reopens.
  Future<void> detachSubtitle(int index) async {
    _attached = [
      for (final attached in _attached)
        if (attached.index != index) attached,
    ];
    if (_attachedShown == index) {
      _attachedShown = null;
      _showSubtitle = false;
      await _control('切换字幕', () => engine.selectSubtitle(null));
    }
    _update();
  }

  /// Subtitle streams of the playing version that Emby can serve as text.
  List<EmbyMediaStream> get textSubtitles => [
    for (final stream in plan?.source.streams ?? const <EmbyMediaStream>[])
      if (stream.type == 'Subtitle' && isTextSubtitleCodec(stream.codec))
        stream,
  ];

  /// Whether the playing version has any subtitle stream, text or image.
  bool get hasSubtitleStreams =>
      (plan?.source.streams.any((stream) => stream.type == 'Subtitle') ??
          false) ||
      attachedSubtitles.isNotEmpty;

  /// The Emby index of the subtitle on screen, matching embedded tracks by
  /// order when the engine does not report the index.
  int? get subtitleStreamIndex {
    if (!_showSubtitle) return null;
    final tracks = snapshot.subtitleTracks;
    final direct = _streamIndex(tracks, 'subtitle');
    if (direct != null) return direct;
    final selected = tracks.where((track) => track.selected).firstOrNull;
    if (selected == null) return null;
    final embedded = tracks.where((track) => track.streamIndex == null);
    final ordinal = embedded.toList().indexOf(selected);
    final streams = plan?.source.streams
        .where((stream) => stream.type == 'Subtitle' && !stream.isExternal)
        .toList();
    if (ordinal < 0 || streams == null || ordinal >= streams.length) {
      return null;
    }
    return streams[ordinal].index;
  }

  bool get hasServerOffset => _resumeOffset != Duration.zero;

  Duration get position =>
      _failurePosition ??
      (_hasMotion ? snapshot.position + _resumeOffset : _requestedPosition);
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
    if (_autoRoute &&
        direct == null &&
        uhdRoutes != null &&
        supportsUhdAccount(account.route.baseUri)) {
      final generation = _generation;
      final probe = _routeProbe = CancelToken();
      _choosingInitial = true;
      _update();
      final best = await uhdRoutes!.preferred(
        account,
        store,
        api,
        _proxy,
        probe,
      );
      _choosingInitial = false;
      if (identical(probe, _routeProbe)) _routeProbe = null;
      if (!_current(generation)) return;
      if (_autoRoute && best != null) _account = account.withRoute(best);
    }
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
    if (_closed) return Future.value();
    setAutoRoute(false);
    if (route.key == account.route.key) return Future.value();
    _account = account.withRoute(route);
    if (_generation == 0) {
      _update();
      return Future.value();
    }
    final releasing = _releasingReporter;
    if (releasing != null && releasing.account.route.key != route.key) {
      releasing.cancelPendingReports();
    }
    return _reloadOnNetworkChange();
  }

  void setAutoRoute(bool enabled) {
    if (_closed || enabled == _autoRoute) return;
    _autoRoute = enabled;
    _routes.reset();
    _cancelRouteCheck();
    if (enabled) _watchBuffering();
    _update();
  }

  bool get _canSwitchAutomatically =>
      _autoRoute &&
      _playingEmby &&
      account.token.isNotEmpty &&
      _playWhenReady &&
      error == null &&
      _proxyConnection != ProxyConnection.reconnecting;

  void _cancelRouteCheck() {
    _bufferTimer?.cancel();
    _bufferTimer = null;
    _routeProbe?.cancel();
  }

  void _watchBuffering() {
    if (!_canSwitchAutomatically ||
        !_hasMotion ||
        snapshot.state != EngineState.buffering) {
      _bufferTimer?.cancel();
      _bufferTimer = null;
      if (_routeFailureCode == null) _routeProbe?.cancel();
      return;
    }
    // Keep the expired timer until buffering ends. Repeated engine snapshots
    // must not restart the deadline or continuously poll offline routes.
    _bufferTimer ??= Timer(_routes.bufferThreshold(_clock()), () {
      if (_canSwitchAutomatically && !checkingRoutes) {
        unawaited(_findRoute('buffering'));
      }
    });
  }

  bool _uhdVideoRejected(int? status, Object? resource) {
    final active = plan;
    return status == 401 &&
        (resource == null || resource == 'media') &&
        active != null &&
        active.mode == DeliveryMode.original &&
        isUhdStream(active.url);
  }

  bool _routeFailure(AppDiagnostic failure) => switch (failure.code) {
    'external_resource_auth' => _uhdVideoRejected(
      failure.statusCode,
      failure.context['resource'],
    ),
    'network' ||
    'network_timeout' ||
    'timeout' ||
    'proxy_unreachable' ||
    'proxyUnreachable' ||
    'proxy_tunnel' => true,
    'server' ||
    'http_error' => const {408, 502, 503, 504}.contains(failure.statusCode),
    'startup_timeout' =>
      snapshot.buffered <= snapshot.position + const Duration(seconds: 1),
    'playback_stalled' =>
      !const {
            'stuck_playing_no_progress',
            'stuck_playing_not_ending',
            'stuck_suppressed',
          }.contains(failure.context['reason']) &&
          snapshot.buffered <= snapshot.position + const Duration(seconds: 1),
    _ => false,
  };

  Future<void> _findRoute(String reason, {VoidCallback? fallback}) async {
    final generation = _generation;
    _routeProbe?.cancel();
    final token = _routeProbe = CancelToken();
    _routeFailureCode = fallback == null ? null : reason;
    _update();
    final route = await _routes.bestAlternative(
      itemId: item.id,
      plan: plan,
      uhdGatewayRejected: reason == 'external_resource_auth',
      uhdRoutes: uhdRoutes,
      account: account,
      store: store,
      api: api,
      proxy: _proxy,
      token: token,
    );
    if (!_current(generation) || !identical(token, _routeProbe)) return;
    _routeProbe = null;
    _routeFailureCode = null;
    if (_finished || error != null) return;
    if (route == null ||
        !_canSwitchAutomatically ||
        (fallback == null && snapshot.state != EngineState.buffering)) {
      if (fallback == null) {
        _update();
      } else {
        fallback();
      }
      return;
    }
    uhdRoutes?.record(account, _proxy.routeFor(account.route));
    _routes.markFailed(_proxy.routeFor(account.route));
    _playbackEvent(
      'playback_route_switch',
      context: {
        'reason': reason,
        'recovery': 'auto_route',
        if (reason == 'external_resource_auth')
          'nextServer': diagnosticOrigin(route.baseUri),
      },
    );
    // Keep the selection local to this player and its episode queue.
    _account = account.withRoute(route);
    unawaited(_reloadOnNetworkChange(retainRetry: true, automatic: true));
  }

  Future<void> _reloadOnNetworkChange({
    bool retainRetry = false,
    bool automatic = false,
  }) {
    final pending = _pendingLoad;
    return _load(
      pending?.entry ?? item,
      pending?.start ?? _pendingSeek ?? position,
      sourceId: pending == null ? _sourceId : pending.sourceId,
      forceTranscode: pending?.forceTranscode ?? _forced,
      recoveryMode: pending == null ? _mode : pending.recoveryMode,
      anchored: pending?.anchored ?? _resumeOffset > Duration.zero,
      playWhenReady:
          _sleepHold != _generation &&
          (pending?.playWhenReady ?? _playWhenReady),
      retainRetry: retainRetry,
      networkChange: true,
      automaticRoute: automatic,
    );
  }

  bool get _playingEmby =>
      direct == null && !_closed && !_finished && _generation > 0;

  void _onProxySettingsChanged() {
    final previous = _effectiveProxy;
    _effectiveProxy = _proxy.active;
    if (!identical(previous, _effectiveProxy) && _playingEmby) {
      unawaited(_reloadOnNetworkChange());
    }
  }

  void _onProxyConnectionChanged() {
    final previous = _proxyConnection;
    _proxyConnection = _proxy.connection.value;
    if (previous != ProxyConnection.reconnecting ||
        _proxyConnection != ProxyConnection.reachable ||
        !_playingEmby) {
      return;
    }
    _proxyRecoveredDuringAttempt = true;
    if (_isProxyFailure(error) ||
        (error == null &&
            _pendingLoad == null &&
            _playWhenReady &&
            snapshot.state == EngineState.buffering)) {
      _resumeAfterProxy();
    }
  }

  void _resumeAfterProxy() {
    _proxyRecoveredDuringAttempt = false;
    _playbackEvent(
      'playback_proxy_retry',
      context: {'recovery': 'proxy_restored'},
    );
    unawaited(_reloadOnNetworkChange(retainRetry: true));
  }

  Future<void> retry() =>
      _load(item, position, sourceId: _sourceId, playWhenReady: _playWhenReady);

  Future<void> retrySoftware() => _load(
    item,
    position,
    sourceId: _sourceId,
    recoveryMode: DecoderRecoveryMode.software,
    playWhenReady: _playWhenReady,
  );

  Future<DecoderRecoveryMode?> _recallDecoder(
    EmbyAccount account,
    EmbyItem entry,
    String sourceId,
  ) async {
    try {
      final mode = await decoderMemory?.read(account, entry.id, sourceId);
      return originalOnly && mode == DecoderRecoveryMode.transcode
          ? null
          : mode;
    } catch (error, stack) {
      recordFailure(error, stack, operation: '读取播放解码记录');
      return null;
    }
  }

  void _forgetDecoder(DecoderRecoveryMode mode) {
    _remembered = null;
    if (_sourceId case final source?) {
      decoderMemory?.forget(account, item.id, source, mode).ignore();
    }
  }

  void _replaceDecoder(DecoderRecoveryMode? mode) {
    final create = createDecoder;
    if (mode == _mode || create == null) return;
    final next = create(mode);
    final previous = _engine;
    _subscription.cancel().ignore();
    _engine = next;
    _mode = mode;
    _subscription = next.snapshots.listen(_onSnapshot);
    onDecoderChanged?.call(next);
    previous.dispose().ignore();
  }

  Future<void> moveEpisode(int delta) async {
    final next = index + delta;
    if (next < 0 || next >= queue.length) return;
    final entry = queue[next];
    await _load(entry, fromTicks(entry.userData.positionTicks));
  }

  /// Plays another title of the queue, e.g. one chosen in the episode list.
  Future<void> jumpTo(EmbyItem entry) async {
    if (entry.id == item.id && error == null) return;
    final known = queue.where((candidate) => candidate.id == entry.id);
    final target = known.firstOrNull ?? entry;
    await _load(target, fromTicks(target.userData.positionTicks));
  }

  /// Replaces the playing title with [entry], e.g. a new DLNA cast URI.
  Future<void> replace(EmbyItem entry, {Duration start = Duration.zero}) =>
      _load(entry, start);

  /// Plays the next episode now, from the next-episode card.
  Future<void> playNext() => moveEpisode(1);

  /// Hides the card and lets this episode finish without advancing.
  void dismissNext() {
    _nextDismissed = true;
    _stopNextCountdown();
    _update();
  }

  Future<void> _load(
    EmbyItem entry,
    Duration start, {
    String? sourceId,
    bool forceTranscode = false,
    DecoderRecoveryMode? recoveryMode,
    bool retainRetry = false,
    bool anchored = false,
    bool playWhenReady = true,
    bool networkChange = false,
    bool automaticRoute = false,
  }) {
    if (_closed) return Future.value();
    _cancelRouteCheck();
    _routeProbe = null;
    _routeFailureCode = null;
    _switchingAutomatically = automaticRoute;
    _routes.resetBuffering();
    if (entry.id != item.id) _routes.reset();
    final attemptAccount = account;
    final generation = ++_generation;
    final id = (retainRetry ? _diagnosticId : null) ?? DiagnosticLog.newId();
    _diagnosticId = id;
    _proxyRecoveredDuringAttempt = false;
    _negotiation?.cancel();
    _startup?.cancel();
    _stall?.cancel();
    _heartbeat?.cancel();
    _pendingLoad = (
      entry: entry,
      start: start,
      sourceId: sourceId,
      forceTranscode: forceTranscode,
      recoveryMode: recoveryMode,
      anchored: anchored,
      playWhenReady: playWhenReady,
    );
    loading = true;
    error = null;
    _update();
    final pending = _transition.then((_) async {
      if (!_current(generation)) return;
      await _releaseAttempt(
        nextRoute: attemptAccount.route,
        networkChange: networkChange,
      );
      if (!_current(generation)) return;

      if (!retainRetry) {
        _attemptedModes.clear();
        _remembered = null;
      }
      final lookup =
          createDecoder != null &&
          direct == null &&
          !retainRetry &&
          recoveryMode == null &&
          !forceTranscode;
      final knownSource =
          sourceId ??
          entry.mediaSources
              .where((source) => source.id.isNotEmpty)
              .singleOrNull
              ?.id;
      var mode = recoveryMode;
      if (lookup && knownSource != null) {
        mode = _remembered = await _recallDecoder(
          attemptAccount,
          entry,
          knownSource,
        );
        if (!_current(generation)) return;
      }
      final selectedSource = mode != null && lookup ? knownSource : sourceId;
      final retryOriginal =
          entry.id == _originalRetryItemId || mode?.usesOriginal == true;
      final originalOnly = this.originalOnly || retryOriginal;
      final compatibilityTranscode = mode == DecoderRecoveryMode.transcode;
      final bitrate = retryOriginal
          ? null
          : compatibilityTranscode
          ? math.min(
              this.bitrate ?? _compatibilityBitrate,
              _compatibilityBitrate,
            )
          : this.bitrate;
      final transcode = forceTranscode || compatibilityTranscode;

      _pendingLoad = null;
      if (entry.id != item.id) _nextDismissed = false;
      item = entry;
      if (_attachedItem != entry.id) {
        _attached = const [];
        _attachedItem = null;
        _attachedShown = null;
      }
      _pendingSubtitle = _attachedShown;
      directMedia = null;
      boosted = false;
      _nextShown = false;
      _stopNextCountdown();
      snapshot = PlayerSnapshot(
        generation: generation,
        state: EngineState.buffering,
      );
      _failurePosition = null;
      _requestedPosition = start;
      _resumeOffset = anchored ? start : Duration.zero;
      _sourceId = selectedSource;
      _playWhenReady = playWhenReady;
      _stablePlayback.reset();
      _learningComplete = false;
      _pendingSeek = null;
      firstFrameMilliseconds = null;
      _startupWatch
        ..reset()
        ..start();
      _hasMotion = false;
      _bufferingSince = null;
      _hasReportedStart = false;
      _finished = false;
      _forced = transcode;
      _attemptedModes.add(mode);
      _pendingSelections = true;
      if (!retainRetry) {
        _hasRetriedNetwork = false;
        _originalMediaFailure = null;
      }
      _update();
      final token = CancelToken();
      _negotiation = token;
      var stage = 'create_decoder';
      try {
        _replaceDecoder(mode);
        stage = 'capabilities';
        _playbackEvent(
          'playback_start',
          context: {
            'stage': 'capabilities',
            if (mode != null)
              'recovery': mode.diagnosticCode
            else if (retryOriginal)
              'recovery': _originalRetryCode,
          },
        );
        final caps = await engine.capabilities();
        if (!_current(generation)) return;
        supportsPictureInPicture = caps['supportsPip'] == true;
        stage = 'direct_media';
        final media = await direct?.mediaFor(entry);
        if (!_current(generation)) return;
        final PlaybackPlan negotiated;
        if (media == null) {
          stage = 'playback_info';
          // Fetch the optional allowance alongside negotiation. Do not time
          // a user's decision as part of first-frame performance.
          final quota =
              checkUhdBudget != null &&
                  !retainRetry &&
                  !anchored &&
                  supportsUhdAccount(attemptAccount.route.baseUri)
              ? readUhdQuota(api, store, attemptAccount)
              : null;
          final info = await api.playbackInfo(
            attemptAccount,
            entry.id,
            deviceProfile: deviceProfile(
              caps,
              bitrate: bitrate,
              compatibilityTranscode: compatibilityTranscode,
            ),
            mediaSourceId: selectedSource,
            positionTicks: anchored ? toTicks(start) : 0,
            maxStreamingBitrate: bitrate,
            directPlayOnly: originalOnly,
            forceTranscode: transcode,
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
          negotiated = PlaybackPlan.resolve(
            api: api,
            account: attemptAccount,
            item: entry,
            info: info,
            sourceId: selectedSource,
            originalOnly: originalOnly,
            forceTranscode: transcode,
            bitrate: bitrate,
            subtitleFormats: {
              'srt',
              'subrip',
              'vtt',
              'webvtt',
              if (caps['ass'] == true) ...['ass', 'ssa'],
            },
          );
          if (lookup && knownSource == null) {
            final recalled = await _recallDecoder(
              attemptAccount,
              entry,
              negotiated.source.id,
            );
            if (!_current(generation) || recalled != null) {
              if (info.playSessionId case final sessionId?) {
                api
                    .stopEncodings(attemptAccount, sessionId, diagnosticId: id)
                    .ignore();
              }
              if (_current(generation)) {
                _remembered = recalled;
                unawaited(
                  _load(
                    entry,
                    start,
                    sourceId: negotiated.source.id,
                    recoveryMode: recalled,
                    retainRetry: true,
                    playWhenReady: _playWhenReady,
                  ),
                );
              }
              return;
            }
          }
          if (anchored && !negotiated.hls) {
            throw const EmbyException(EmbyErrorKind.server, '当前片源不支持服务端跳转。');
          }
          final budgetKey = (entry.id, negotiated.source.id, negotiated.mode);
          if (quota != null && _budgetChecked != budgetKey) {
            _startupWatch.stop();
            final estimate = UhdEstimate.media(
              entry,
              source: negotiated.source,
              startTicks: toTicks(start),
              transcode: negotiated.mode == DeliveryMode.transcode,
              bitrate: bitrate,
            );
            final allowance = await quota;
            final proceed =
                _current(generation) &&
                await checkUhdBudget!(
                  attemptAccount,
                  estimate,
                  allowance,
                  () => _current(generation),
                );
            if (!_current(generation) || !proceed) {
              if (info.playSessionId case final idToStop?) {
                api
                    .stopEncodings(attemptAccount, idToStop, diagnosticId: id)
                    .ignore();
              }
              if (_current(generation)) {
                loading = false;
                _update();
              }
              return;
            }
            _budgetChecked = budgetKey;
            _startupWatch.start();
          }
          sources = {
            for (final source in entry.mediaSources) source.id: source,
            for (final source in info.mediaSources) source.id: source,
          }.values.toList();
        } else {
          // Direct files seek themselves; there is no server-side offset.
          _resumeOffset = Duration.zero;
          if (media.defaultSubtitleIndex case final int defaultIndex
              when _showSubtitle && _pendingSubtitle == null) {
            final preferred = media.subtitles
                .where(
                  (track) =>
                      track.language != null &&
                      track.language == _preferredSubtitleLanguage,
                )
                .firstOrNull;
            _pendingSubtitle = preferred?.index ?? defaultIndex;
          }
          negotiated = PlaybackPlan(
            source:
                media.source ??
                EmbyMediaSource(
                  id: 'direct',
                  name: media.label,
                  supportsDirectPlay: true,
                  runTimeTicks: entry.runtimeTicks,
                ),
            url: media.url,
            playSessionId: '',
            mode: DeliveryMode.original,
            hls: media.hls,
            subtitles: media.subtitles,
          );
          sources = const [];
        }
        directMedia = media;
        _directAttempt = media;
        plan = negotiated;
        _sourceId = negotiated.source.id;
        _reporter = media == null
            ? SessionReporter(
                api,
                attemptAccount,
                entry,
                negotiated,
                diagnosticId: id,
              )
            : null;
        stage = 'open_engine';
        _playbackEvent('playback_open', context: {'stage': stage});
        final play = _playWhenReady && _sleepHold != generation;
        if (!play) _playWhenReady = false;
        await engine.open(
          PlayerOpen(
            generation: generation,
            diagnosticId: id,
            url: negotiated.url,
            route: media == null
                ? _proxy.routeFor(attemptAccount.route)
                : media.route ?? EmbyRoute(baseUri: media.url),
            headers:
                media?.headers ??
                api.mediaHeaders(attemptAccount, negotiated.url),
            position: anchored && media == null ? Duration.zero : start,
            subtitles: [...negotiated.subtitles, ...attachedSubtitles],
            hls: negotiated.hls,
            playWhenReady: play,
            // Local files open as they are; addresses go through the relay
            // unless the direct source opts out (e.g. DLNA streams).
            relay: media == null || media.useRelay,
          ),
        );
        if (!_current(generation)) return;
        stage = 'configure_engine';
        if (rate != 1) await engine.speed(rate);
        if (fit != VideoFit.contain) await _applyFit(fit);
        if (volume != 1) await engine.volume(volume);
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
          final error = _recordEngineFailure(
            failure,
            stack,
            operation: '打开片源',
            message: '播放器无法打开这份片源。请重试或选择其他版本。',
            id: id,
            context: {..._playbackContext, 'stage': stage},
          );
          if (_canSwitchAutomatically && _routeFailure(error)) {
            unawaited(
              _findRoute(error.code, fallback: () => _showError(error)),
            );
          } else if (!_recoverDecoder(error, requested: mode)) {
            _showError(error);
          }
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
    if (_routeFailureCode != null && snapshot.state == EngineState.error) {
      return;
    }
    if ((_routeFailureCode == 'startup_timeout' && next.firstFrame) ||
        (_routeFailureCode == 'playback_stalled' &&
            (next.position != snapshot.position ||
                next.state != EngineState.playing))) {
      // The engine recovered during a watchdog probe. Discard its fallback too.
      _cancelRouteCheck();
      _routeProbe = null;
      _routeFailureCode = null;
    }
    if (next.state == EngineState.error) {
      // Some engines reset their position to zero when a stream breaks.
      _failurePosition =
          _pendingSeek ??
          (next.position == Duration.zero || !_hasMotion
              ? position
              : next.position + _resumeOffset);
    }
    _watchForStall(next);
    final before = snapshot.state;
    final previous = snapshot;
    snapshot = next;
    if ((next.hardwareDecoder != null &&
            next.hardwareDecoder != previous.hardwareDecoder) ||
        (next.audioDecoder != null &&
            next.audioDecoder != previous.audioDecoder) ||
        (next.decoderRetry != null &&
            next.decoderRetry != previous.decoderRetry)) {
      _playbackEvent(
        'playback_decoder',
        context: {'nativeCode': ?next.hardwareDecoder},
      );
    }
    if (next.state == EngineState.buffering && _hasMotion && _playWhenReady) {
      _bufferingSince ??= DateTime.now();
    } else if (_bufferingSince case final began?) {
      _bufferingSince = null;
      final elapsed = DateTime.now().difference(began).inMilliseconds;
      if (elapsed >= 3000) {
        _playbackEvent('playback_buffering', context: {'elapsedMs': elapsed});
      }
    }
    if (next.firstFrame || next.state == EngineState.ended) {
      if (!_hasMotion && next.firstFrame) {
        _startupWatch.stop();
        firstFrameMilliseconds = _startupWatch.elapsedMilliseconds;
        if (direct == null) {
          uhdRoutes?.record(
            account,
            _proxy.routeFor(account.route),
            firstFrameMs: firstFrameMilliseconds,
          );
        }
        _playbackEvent(
          'playback_first_frame',
          context: {'stage': 'first_frame'},
        );
        _lookUpChapters();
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
      sleepPaused = false;
    } else if (next.state == EngineState.paused) {
      _routes.resetBuffering();
      if (_hasMotion) _playWhenReady = false;
      if (!_playWhenReady && next.duration > Duration.zero) {
        // Some engines report readiness before rendering a paused frame.
        loading = false;
        _startup?.cancel();
      }
    }
    if (_mode == DecoderRecoveryMode.compatible &&
        next.firstFrame &&
        next.hardwareDecoder == 'no') {
      _handleFailure(
        'decode',
        stage: 'engine_event',
        context: {'reason': 'copy_decoder_unavailable'},
      );
      return;
    }
    if (next.state == EngineState.playing &&
        next.position > previous.position) {
      _routes.observeProgress(_clock());
    } else if (next.state != EngineState.playing) {
      _routes.interrupt();
    }
    _trackWatchHistory(previous, next);
    _watchBuffering();
    _observeDecoderStability(next);
    if (_pendingSelections &&
        (next.audioTracks.isNotEmpty || next.subtitleTracks.isNotEmpty)) {
      _pendingSelections = false;
      unawaited(_applyTrackPreferences());
    }
    if (_pendingSubtitle case final int wanted when !_pendingSelections) {
      final track = next.subtitleTracks
          .where((track) => track.supported && track.streamIndex == wanted)
          .firstOrNull;
      if (track != null) {
        _pendingSubtitle = null;
        if (!track.selected) {
          unawaited(_control('切换字幕', () => engine.selectSubtitle(track.id)));
        }
      }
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
    if (_hasMotion && reporter == null && _directAttempt != null) {
      if (!_hasReportedStart && next.state != EngineState.ended) {
        _hasReportedStart = true;
        _heartbeat = Timer.periodic(const Duration(seconds: 10), (_) {
          if (snapshot.state == EngineState.playing) {
            unawaited(_saveDirect(item, finished: false));
          }
        });
      } else if (next.state == EngineState.paused &&
          before == EngineState.playing) {
        unawaited(_saveDirect(item, finished: false));
      }
    }
    if (next.state == EngineState.ended) {
      _playbackEvent('playback_ended');
      _finished = true;
      _heartbeat?.cancel();
      _stopNextCountdown();
      if (sleep.consumeEndOfItem()) {
        sleepPaused = true;
        unawaited(_releaseAttempt(keepDisplay: true));
      } else if (_canAutoAdvance && hasNext) {
        unawaited(moveEpisode(1));
      } else {
        unawaited(_releaseAttempt(keepDisplay: true));
      }
    } else {
      _updateNextPrompt();
    }
    _update();
  }

  void _watchForStall(PlayerSnapshot next) {
    final timeout = engine.stallTimeout;
    if (timeout == null ||
        error != null ||
        !next.firstFrame ||
        next.state != EngineState.playing) {
      _stall?.cancel();
      return;
    }
    if (_stall?.isActive == true && next.position == snapshot.position) return;
    _stall?.cancel();
    _stall = Timer(timeout, () {
      if (_current(next.generation) && _playWhenReady) {
        _handleFailure(
          'playback_stalled',
          stage: 'engine_event',
          context: {'elapsedMs': timeout.inMilliseconds},
        );
      }
    });
  }

  void _updateNextPrompt() {
    final start = creditsStart;
    final now = position;
    final inCredits =
        nextItem != null &&
        start != null &&
        _hasMotion &&
        error == null &&
        now >= start &&
        now < duration;
    if (!inCredits) {
      _nextShown = false;
      _stopNextCountdown();
      return;
    }
    _nextShown = true;
    final counting = _canAutoAdvance && sleep.mode != SleepMode.endOfItem;
    if (!counting) {
      _stopNextCountdown();
    } else if (_nextTicker == null && snapshot.state == EngineState.playing) {
      final left = (duration - now).inSeconds;
      _nextLeft = left.clamp(1, nextCountdown);
      _nextTicker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_closed || snapshot.state != EngineState.playing) return;
        _nextLeft--;
        if (_nextLeft <= 0) {
          _stopNextCountdown();
          unawaited(moveEpisode(1));
        }
        _update();
      });
    }
  }

  void _stopNextCountdown() {
    _nextTicker?.cancel();
    _nextTicker = null;
  }

  /// Fetches the full item once when the queue entry came from a list
  /// without chapters, so chapters, intro skipping and credits work.
  void _lookUpChapters() {
    final entry = item;
    if (directMedia != null ||
        entry.mediaSegments.isNotEmpty ||
        !_chapterLookups.add(entry.id)) {
      return;
    }
    final generation = _generation;
    unawaited(
      api
          .detail(account, entry.id)
          .then((detail) {
            if (!_current(generation) ||
                item.id != detail.id ||
                detail.mediaSegments.isEmpty) {
              return;
            }
            item = detail;
            _update();
          })
          .catchError((Object _) {}),
    );
  }

  void _sleepExpired() {
    final opening = loading;
    if (_closed || (!opening && (plan == null || _finished))) return;
    sleepPaused = true;
    _playWhenReady = false;
    _cancelRouteCheck();
    // A title that is still starting opens paused instead.
    if (opening) _sleepHold = _generation;
    if (plan != null && !_finished) {
      unawaited(_control('定时暂停', engine.pause));
    }
    _update();
  }

  Map<String, Object?> get _playbackContext => {
    if (direct == null) ..._proxy.routeFor(account.route).diagnosticContext,
    if (directMedia?.route case final route?)
      'route': route.proxy == null ? 'direct' : 'http_proxy',
    'engine': engine.runtimeType.toString(),
    'generation': _generation,
    'delivery': ?plan?.mode.name,
    'positionMs': position.inMilliseconds,
    'elapsedMs': _startupWatch.elapsedMilliseconds,
    'bufferedMs': snapshot.buffered.inMilliseconds,
    'videoCodec': ?snapshot.videoCodec,
    'audioCodec': ?snapshot.audioCodec,
    'audioDecoder': ?snapshot.audioDecoder,
    'videoDecoder': ?snapshot.hardwareDecoder,
    'decoderRetry': ?snapshot.decoderRetry,
    if (snapshot.tunneling case final enabled?) 'tunneling': enabled ? 1 : 0,
    'droppedFrames': ?snapshot.droppedFrames,
  };

  void _playbackEvent(String code, {Map<String, Object?> context = const {}}) {
    final uhdSwitch =
        code == 'playback_route_switch' &&
        context['reason'] == 'external_resource_auth';
    if (!Platform.isAndroid && !uhdSwitch) return;
    DiagnosticLog.shared.event(
      id: _diagnosticId,
      operation: '播放媒体',
      code: code,
      level: AppLogLevel.info,
      context: {..._playbackContext, ...context},
    );
  }

  void _observeDecoderStability(PlayerSnapshot frame) {
    final mode = _mode;
    final source = _sourceId;
    if (_learningComplete ||
        mode == null ||
        source == null ||
        (mode == DecoderRecoveryMode.transcode
            ? plan?.mode != DeliveryMode.transcode
            : frame.hardwareDecoder != mode.decoder)) {
      _stablePlayback.reset();
      return;
    }
    if (!_stablePlayback.observe(frame, _clock())) return;
    _learningComplete = true;
    _remembered = mode;
    decoderMemory?.remember(account, item.id, source, mode).ignore();
    _playbackEvent(
      'playback_decoder_stable',
      context: {'recovery': mode.diagnosticCode},
    );
  }

  bool _isProxyFailure(AppDiagnostic? failure) => const {
    'proxy_unreachable',
    'proxyUnreachable',
    'proxy_auth',
    'proxyAuth',
    'proxy_tunnel',
    'network',
    'timeout',
    'network_timeout',
    'startup_timeout',
  }.contains(failure?.code);

  bool get _autoRecoveryAvailable =>
      createDecoder != null &&
      direct == null &&
      _proxyConnection != ProxyConnection.reconnecting;

  static bool _isPlayingStuck(String code, Map<String, Object?> context) =>
      code == 'playback_stalled' &&
      const {
        'stuck_playing_no_progress',
        'stuck_playing_not_ending',
      }.contains(context['reason']);

  bool _tryCompatible(String code, [Map<String, Object?> context = const {}]) =>
      _autoRecoveryAvailable &&
      _mode == null &&
      (const {'decode', 'unsupported_format'}.contains(code) ||
          _isPlayingStuck(code, context)) &&
      !_forced &&
      plan != null &&
      plan?.mode != DeliveryMode.transcode &&
      !_attemptedModes.contains(DecoderRecoveryMode.compatible);

  bool _recoverDecoder(
    AppDiagnostic failure, {
    DecoderRecoveryMode? requested,
  }) {
    if (!_autoRecoveryAvailable) return false;
    final mode = requested ?? _mode;
    final stage = failure.context['stage'];
    final failedMode =
        stage == 'create_decoder' ||
        const {
          'decode',
          'unsupported_format',
          'startup_timeout',
          'engine_unresponsive',
          'playback_stalled',
        }.contains(failure.code) ||
        (failure.code == 'server' &&
            (stage == 'choose_source' ||
                const {
                  'NoCompatibleStream',
                  'NotAllowed',
                }.contains(failure.context['serverErrorCode'])));
    final compatibleFailed =
        mode == DecoderRecoveryMode.compatible &&
        (failedMode || failure.code == 'playback');
    final preferredMpvStalled =
        mode == null &&
        engine.stallTimeout != null &&
        const {
          'engine_unresponsive',
          'playback_stalled',
        }.contains(failure.code);
    final cachedFailed =
        mode != null && _remembered == mode && (failedMode || compatibleFailed);
    if (cachedFailed) _forgetDecoder(mode);
    if (_tryCompatible(failure.code, failure.context)) {
      _originalMediaFailure ??= failure;
      _retryDecoder(DecoderRecoveryMode.compatible);
      return true;
    }
    if ((compatibleFailed || preferredMpvStalled) &&
        !_forced &&
        !originalOnly &&
        !_attemptedModes.contains(DecoderRecoveryMode.transcode)) {
      _originalMediaFailure ??= failure;
      _retryDecoder(DecoderRecoveryMode.transcode);
      return true;
    }
    if (cachedFailed && !_attemptedModes.contains(null)) {
      _retryDecoder(null);
      return true;
    }
    return false;
  }

  void _retryDecoder(DecoderRecoveryMode? mode) {
    _playbackEvent(
      'playback_decoder_retry',
      context: {'recovery': mode?.diagnosticCode ?? 'default_decoder'},
    );
    unawaited(
      _load(
        item,
        position,
        sourceId: _sourceId,
        recoveryMode: mode,
        retainRetry: true,
        playWhenReady: _playWhenReady,
      ),
    );
  }

  void _handleFailure(
    String code, {
    required String stage,
    int? status,
    Map<String, Object?> context = const {},
    StackTrace? stack,
  }) {
    if (_closed || error != null) return;
    final active = plan;
    final start = _pendingSeek ?? position;
    final retryNetwork =
        !_hasRetriedNetwork &&
        const {'network', 'network_timeout'}.contains(code);
    final retryTranscode =
        !originalOnly &&
        !_tryCompatible(code, context) &&
        !_attemptedModes.contains(DecoderRecoveryMode.transcode) &&
        _mode?.usesOriginal != true &&
        item.id != _originalRetryItemId &&
        _proxyConnection != ProxyConnection.reconnecting &&
        _directAttempt == null &&
        !_forced &&
        active?.mode != DeliveryMode.transcode &&
        (const {
              'unsupported_format',
              'decode',
              'startup_timeout',
            }.contains(code) ||
            _isPlayingStuck(code, context));
    final directSource = _directAttempt != null;
    final failure = DiagnosticLog.shared.record(
      id: _diagnosticId,
      operation: '播放媒体',
      code: code,
      message: switch (code) {
        'proxy_unreachable' => '连不到电脑上的 Clash。请检查电脑、代理端口和局域网。',
        'proxy_auth' => 'Clash 代理认证失败，请检查代理账号和密码。',
        'proxy_tunnel' => 'Clash 未能连接 Emby。请检查出站规则和服务器地址。',
        'tls' => directSource ? '视频地址的 HTTPS 证书无效。' : 'Emby 的 HTTPS 证书校验失败。',
        'http_401' => directSource ? '视频地址需要授权，无法播放。' : 'Emby 登录已失效。请重新登录后再播放。',
        'http_403' => directSource ? '视频地址需要授权，无法播放。' : '当前账号没有播放此片源的权限。',
        'http_404' => directSource ? '视频地址已失效。' : 'Emby 找不到当前片源。',
        'http_error' => directSource ? '媒体请求失败。' : 'Emby 媒体请求失败。',
        'network' => '播放时媒体连接中断。请检查网络后重试。',
        'network_timeout' => '媒体线路超时。请检查网络后重试。',
        'unsupported_format' || 'decode' => '设备无法解码当前片源。可以换版本或降低画质。',
        'startup_timeout' => '等待视频首帧超时。',
        'playback_stalled' => '播放进度长时间没有变化。可以切换播放器或重试。',
        'media_redirect_blocked' => '已阻止不安全或无效的媒体跳转。请切换线路或联系服务器管理员。',
        'media_redirect_limit' => '媒体跳转次数过多。请切换线路或联系服务器管理员。',
        'external_resource_auth'
            when _uhdVideoRejected(status, context['resource']) =>
          'UHD 播放节点拒绝了视频请求。请切换线路或稍后重试。',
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
    void recover() {
      if (_recoverDecoder(failure)) return;
      if (retryNetwork) {
        _hasRetriedNetwork = true;
        unawaited(
          _load(
            item,
            start,
            sourceId: _sourceId,
            forceTranscode: _forced,
            recoveryMode: _mode,
            retainRetry: true,
            anchored: _resumeOffset > Duration.zero,
            playWhenReady: _playWhenReady,
          ),
        );
        return;
      }
      if (retryTranscode) {
        if (code != 'startup_timeout') _originalMediaFailure = failure;
        unawaited(
          _load(
            item,
            start,
            sourceId: _sourceId,
            forceTranscode: true,
            recoveryMode: createDecoder == null
                ? null
                : DecoderRecoveryMode.transcode,
            retainRetry: true,
            playWhenReady: _playWhenReady,
          ),
        );
        return;
      }
      _showError(failure);
    }

    if (_canSwitchAutomatically && _routeFailure(failure)) {
      _startup?.cancel();
      unawaited(_findRoute(code, fallback: recover));
    } else {
      recover();
    }
  }

  void _showError(AppDiagnostic failure) {
    _cancelRouteCheck();
    if (direct == null && _routeFailure(failure)) {
      uhdRoutes?.record(account, _proxy.routeFor(account.route));
    }
    error = failure;
    loading = false;
    _startup?.cancel();
    _stall?.cancel();
    _heartbeat?.cancel();
    if (_playingEmby && _proxy.active != null && _isProxyFailure(failure)) {
      if (_proxyRecoveredDuringAttempt) {
        _resumeAfterProxy();
        return;
      }
      _proxy.checkAfterFailure();
    }
    _update();
  }

  Map<String, Object?> _payload(SessionReporter reporter) => reporter.payload(
    position: position,
    paused: snapshot.state != EngineState.playing,
    canSeek: snapshot.seekable,
    speed: rate,
    subtitleOffset: subtitleOffset.inMilliseconds / 1000,
    audioIndex: _streamIndex(snapshot.audioTracks, 'audio'),
    subtitleIndex: _showSubtitle ? _reportedSubtitleIndex : -1,
  );

  /// The subtitle stream reported to Emby; attached files are not Emby's.
  int? get _reportedSubtitleIndex {
    final index = _streamIndex(snapshot.subtitleTracks, 'subtitle');
    return index != null && index >= attachedSubtitleBase ? null : index;
  }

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
    final generation = _generation;
    final hasPendingSubtitle = _pendingSubtitle != null;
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
    if (_current(generation) &&
        !hasPendingSubtitle &&
        (!_showSubtitle || subtitle != null)) {
      await _control(
        '切换字幕',
        () => engine.selectSubtitle(_showSubtitle ? subtitle?.id : null),
      );
    }
  }

  WatchEntry? _pendingWatch;
  DateTime? _lastWatchWrite;

  /// Only advancing, rendered video counts. A paused player may stay open
  /// overnight. Flush at its last playback time, never at disposal time.
  void _trackWatchHistory(PlayerSnapshot previous, PlayerSnapshot next) {
    if (account.token.isEmpty ||
        !item.isPlayable ||
        (_directAttempt != null && direct?.persistResume == false)) {
      return;
    }
    final playing = next.state == EngineState.playing;
    final ended = next.state == EngineState.ended;
    if (!playing && !ended && next.state != EngineState.paused) return;
    final last = _pendingWatch;
    if (playing) {
      if (!_hasMotion || next.position <= previous.position) return;
    } else if (last == null ||
        (!ended && previous.state == EngineState.paused)) {
      return;
    }
    final at = playing ? _clock().toLocal() : last!.watchedAt;
    if (last != null &&
        (at.day != last.watchedAt.day ||
            at.month != last.watchedAt.month ||
            at.year != last.watchedAt.year)) {
      _flushWatchHistory();
      _lastWatchWrite = null;
    }
    final storageId = _directAttempt == null ? null : direct?.storageId;
    _pendingWatch = WatchEntry(
      item: item,
      watchedAt: at,
      positionTicks: ended && duration > Duration.zero
          ? toTicks(duration)
          : toTicks(position),
      runtimeTicks: toTicks(duration),
      finished: ended,
      storageId: storageId,
      downloaded: _directAttempt != null && storageId == null,
    );
    if (ended) return; // _releaseAttempt flushes before advancing the queue.
    if (!playing ||
        _lastWatchWrite == null ||
        at.difference(_lastWatchWrite!).abs() >= const Duration(seconds: 10)) {
      _flushWatchHistory();
    }
  }

  void _flushWatchHistory() {
    final entry = _pendingWatch;
    if (entry == null) return;
    _lastWatchWrite = entry.watchedAt;
    unawaited(_saveWatchHistory(entry));
  }

  Future<void> _saveWatchHistory(WatchEntry entry) async {
    try {
      await store.saveWatchEntry(account, entry);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '保存观看历史', id: _diagnosticId);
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

  /// Keeps how far a direct title played, like session reports do for
  /// streamed titles: a local resume point plus [DirectPlayback.saveProgress].
  Future<void> _saveDirect(EmbyItem entry, {required bool finished}) async {
    final playback = direct;
    if (playback == null) return;
    final at = position;
    try {
      if (playback.persistResume) {
        await store.saveResumePoint(
          account,
          entry.id,
          finished ? 0 : toTicks(at),
        );
      }
      await playback.saveProgress(entry, at, finished: finished);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '保存播放进度', id: _diagnosticId);
    }
  }

  Future<void> _releaseAttempt({
    bool keepDisplay = false,
    EmbyRoute? nextRoute,
    bool networkChange = false,
  }) async {
    _flushWatchHistory();
    _pendingWatch = null;
    _lastWatchWrite = null;
    _heartbeat?.cancel();
    _startup?.cancel();
    _stall?.cancel();
    final reporter = _reporter;
    _reporter = null;
    final directAttempt = _directAttempt;
    _directAttempt = null;
    if (directAttempt != null && _hasMotion) {
      unawaited(_saveDirect(item, finished: _finished));
    }
    Future<void>? stopped;
    if (reporter != null) {
      _releasingReporter = reporter;
      final switching =
          networkChange ||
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
          _recordEngineFailure(
            failure,
            stack,
            operation: '停止播放器',
            message: '播放器未能停止。',
            id: reporter?.diagnosticId ?? _diagnosticId,
            context: {
              'engine': engine.runtimeType.toString(),
              'stage': 'stop_engine',
            },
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
      final failure = _recordEngineFailure(
        error,
        stack,
        operation: operation,
        message: '播放器未能完成操作。请重试。',
        id: id,
        context: context,
      );
      if (_current(generation) && !_recoverDecoder(failure)) {
        _showError(failure);
      }
    }
  }

  AppDiagnostic _recordEngineFailure(
    Object error,
    StackTrace stack, {
    required String operation,
    required String message,
    required String? id,
    required Map<String, Object?> context,
  }) {
    if (error is EngineUnresponsive) {
      return DiagnosticLog.shared.record(
        id: error.diagnosticId ?? id,
        operation: operation,
        code: 'engine_unresponsive',
        message: error.message,
        stackTrace: stack,
        context: {...context, ...error.diagnosticContext},
      );
    }
    return recordFailure(
      error,
      stack,
      operation: operation,
      message: message,
      id: id,
      context: context,
    );
  }

  Future<void> toggle() async {
    if (_finished) {
      _nextDismissed = false;
      await _reopen(Duration.zero, play: true);
    } else {
      final playing = snapshot.state == EngineState.playing;
      _playWhenReady = !playing;
      if (playing) _cancelRouteCheck();
      await _control(
        playing ? '暂停播放' : '继续播放',
        playing ? engine.pause : engine.play,
      );
    }
  }

  Future<void> play() async {
    if (_closed) return;
    if (error != null) {
      await retry();
      return;
    }
    if (_finished) {
      _nextDismissed = false;
      await _reopen(Duration.zero, play: true);
      return;
    }
    _playWhenReady = true;
    if (plan != null && snapshot.state != EngineState.playing) {
      await _control('继续播放', engine.play);
    }
  }

  Future<void> pause() async {
    if (_closed) return;
    _playWhenReady = false;
    _cancelRouteCheck();
    if (plan != null && !_finished && snapshot.state != EngineState.paused) {
      await _control('暂停播放', engine.pause);
    }
  }

  /// Opens the title that played to its end again at [start]. Its session
  /// with Emby ended with it, so it starts a new one.
  Future<void> _reopen(Duration start, {required bool play}) => _load(
    item,
    start,
    sourceId: plan?.source.id,
    forceTranscode: _forced,
    recoveryMode: _mode,
    playWhenReady: play,
  );

  Future<void> seek(Duration target) async {
    if (plan == null) return;
    _cancelRouteCheck();
    _routes.resetBuffering();
    _stablePlayback.reset();
    final bound = duration;
    final ms = target.inMilliseconds.clamp(
      0,
      bound > Duration.zero ? bound.inMilliseconds : 1 << 52,
    );
    final desired = Duration(milliseconds: ms);
    if (_finished) {
      // After the end the player waits like a paused one, and a seek while
      // paused stays paused: the title opens at [desired] until play.
      if (bound <= Duration.zero || desired < bound) {
        await _reopen(desired, play: false);
      }
      return;
    }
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
        recoveryMode: _mode,
        anchored: true,
        playWhenReady: _playWhenReady,
      );
    }
  }

  Future<void> setSpeed(double value) async {
    rate = value;
    boosted = false;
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
    final shown = track?.streamIndex;
    _attachedShown =
        shown != null && attachedSubtitles.any((file) => file.index == shown)
        ? shown
        : null;
    _pendingSubtitle = null;
    _showSubtitle = track != null;
    _preferredSubtitleLanguage = track?.language;
    await _control('切换字幕', () => engine.selectSubtitle(track?.id));
    _reportProgress('SubtitleTrackChange');
    _update();
  }

  void toggleAutoNext() {
    autoNext = !autoNext;
    if (!autoNext) _stopNextCountdown();
    _update();
  }

  Future<void> setFit(VideoFit value) async {
    fit = value;
    _update();
    await _applyFit(value);
  }

  /// Video fit is cosmetic, so a refusal is logged without stopping playback.
  Future<void> _applyFit(VideoFit value) async {
    try {
      await engine.fit(value);
    } catch (failure, stack) {
      recordFailure(failure, stack, operation: '调整画面比例', id: _diagnosticId);
    }
  }

  /// Plays at [boostRate] while a long press lasts, then restores [rate].
  Future<void> setBoost(bool value) async {
    if (boosted == value || plan == null) return;
    boosted = value;
    _update();
    await _control(
      value ? '临时倍速' : '恢复播放速度',
      () => engine.speed(value ? boostRate : rate),
    );
  }

  Future<void> setVolume(double value) async {
    volume = value.clamp(0.0, 1.0);
    _update();
    await _control('调整音量', () => engine.volume(volume));
  }

  Future<bool> pictureInPicture() => engine.pictureInPicture();

  void _update() {
    if (!_closed) notifyListeners();
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    if (_generation > 0 && !_finished) _playbackEvent('playback_closed');
    _closed = true;
    _cancelRouteCheck();
    _proxy.removeListener(_onProxySettingsChanged);
    _proxy.connection.removeListener(_onProxyConnectionChanged);
    _stopNextCountdown();
    sleep.cancel();
    _negotiation?.cancel();
    _startup?.cancel();
    _stall?.cancel();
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
          _recordEngineFailure(
            failure,
            stack,
            operation: '关闭播放器',
            message: '播放器未能关闭。',
            id: _diagnosticId,
            context: {
              'engine': engine.runtimeType.toString(),
              'stage': 'dispose_engine',
            },
          );
        });
    return _closing!;
  }

  @override
  void dispose() {
    unawaited(close());
    sleep.dispose();
    super.dispose();
  }
}
