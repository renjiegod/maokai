import 'dart:async';

import 'package:flutter/foundation.dart';

import '../emby/emby.dart';
import '../playback/direct_media.dart';
import '../playback/playback_controller.dart';
import '../playback/playback_plan.dart';
import '../playback/player_engine.dart';
import '../ui/app_controller.dart';
import 'receiver_source.dart';
import 'renderer_service.dart';

/// Bridges a DLNA renderer playback session with [PlaybackController] and
/// [PlayerPage], surviving playback-kernel handoffs while keeping
/// [DlnaRendererService] attached.
class DlnaReceiverSession extends ChangeNotifier implements DlnaPlaybackTarget {
  DlnaReceiverSession(
    DlnaMedia initial, {
    DlnaRendererService? service,
    this.ownedController,
    AppController? controller,
    this.openCast,
  }) : controller = controller ?? ownedController,
       _service = service ?? DlnaRendererService.instance,
       _media = initial {
    _currentItem = _register(initial);
  }

  final DlnaRendererService _service;
  final AppController? ownedController;
  final AppController? controller;
  final OpenCastReference? openCast;
  final _entries = <String, DlnaMedia>{};
  int _sequence = 0;

  DlnaMedia _media;
  late EmbyItem _currentItem;
  PlaybackController? _player;
  Future<void> Function()? _close;
  Timer? _endTimer;
  double? _desiredVolume;
  EngineState? _lastState;
  bool _hadError = false;
  bool _attachedToService = false;
  bool _closed = false;

  /// Direct-playback adapter feeding cast URLs to [PlaybackController].
  late final DirectPlayback direct = _DlnaDirectPlayback(this);

  /// The non-Emby placeholder account used so [PlayerPage] hides Emby-only
  /// controls such as route switching and re-casting.
  EmbyAccount get account => EmbyAccount(
    serverId: 'dlna',
    userId: 'dlna',
    serverName: 'DLNA 投屏',
    userName: 'DLNA',
    token: '',
    route: EmbyRoute(baseUri: Uri.parse('http://localhost/')),
    deviceId: 'dlna',
  );

  /// The cast media currently active on screen.
  DlnaMedia get media => _media;

  double? get mutedVolume =>
      _service.muted && _service.volume > 0 ? _service.volume / 100 : null;

  /// The player item representing [media].
  EmbyItem get currentItem => _currentItem;

  EmbyItem _register(DlnaMedia media) {
    final id = 'dlna:${++_sequence}';
    _entries[id] = media;
    if (_entries.length > 8) {
      _entries.remove(_entries.keys.first);
    }
    final duration = media.item?.duration;
    return EmbyItem(
      id: id,
      name: media.title,
      type: 'Video',
      runtimeTicks: duration == null ? 0 : toTicks(duration),
    );
  }

  /// Connects [player] to this DLNA session; called by [PlayerPage] on start
  /// and again after a kernel switch.
  void attachPlayer(
    PlaybackController player, {
    required Future<void> Function() close,
  }) {
    if (_closed) return;
    if (_player != null && !identical(_player, player)) {
      _player!.removeListener(_onPlayerChanged);
    }
    _endTimer?.cancel();
    _player = player;
    _close = close;
    _lastState = null;
    _hadError = false;
    player.addListener(_onPlayerChanged);
    if (!_attachedToService) {
      _attachedToService = true;
      _service.attach(this);
    } else if (_desiredVolume case final double volume) {
      unawaited(player.setVolume(volume));
    }
    if (player.item.id != _currentItem.id) {
      unawaited(player.replace(_currentItem, start: Duration.zero));
    }
  }

  /// Disconnects [player]. When [handOff] is true (switching playback kernel),
  /// the session stays attached to [DlnaRendererService] for the next page.
  void detachPlayer(PlaybackController player, {required bool handOff}) {
    if (identical(_player, player)) {
      player.removeListener(_onPlayerChanged);
      _player = null;
      _close = null;
    }
    if (!handOff) closeSession();
  }

  /// Ends the DLNA session and detaches from [DlnaRendererService].
  void closeSession() {
    if (_closed) return;
    _closed = true;
    _endTimer?.cancel();
    _endTimer = null;
    if (_player case final PlaybackController player) {
      player.removeListener(_onPlayerChanged);
      _player = null;
    }
    _close = null;
    if (_attachedToService) {
      _attachedToService = false;
      _service.detach(this);
    }
    ownedController?.dispose();
    dispose();
  }

  void _onPlayerChanged() {
    final player = _player;
    if (player == null || _closed) return;
    if (player.volume != _desiredVolume) {
      _desiredVolume = player.volume;
      _service.reportVolume(this, player.volume);
    }
    final duration = player.duration > Duration.zero
        ? player.duration
        : (_media.item?.duration ?? Duration.zero);
    if (player.error != null) {
      _endTimer?.cancel();
      if (!_hadError) {
        _hadError = true;
        _service.report(DlnaTransport.stopped, Duration.zero, duration);
      }
      return;
    }
    _hadError = false;
    final state = player.loading
        ? EngineState.buffering
        : player.snapshot.state;
    final before = _lastState;
    _lastState = state;
    switch (state) {
      case EngineState.playing:
        _endTimer?.cancel();
        _service.report(DlnaTransport.playing, player.position, duration);
      case EngineState.paused:
        _endTimer?.cancel();
        _service.report(DlnaTransport.paused, player.position, duration);
      case EngineState.buffering || EngineState.idle:
        _endTimer?.cancel();
        _service.report(DlnaTransport.transitioning, player.position, duration);
      case EngineState.ended:
        _service.report(DlnaTransport.stopped, player.position, duration);
        if (before != EngineState.ended && !player.sleepPaused) {
          _endTimer?.cancel();
          // Leave the finished title like a TV does; controllers may send more.
          _endTimer = Timer(const Duration(seconds: 2), () {
            if (!_closed &&
                _player?.snapshot.state == EngineState.ended &&
                !(_player?.sleepPaused ?? false)) {
              unawaited(stop());
            }
          });
        }
      case EngineState.error:
        _endTimer?.cancel();
        _service.report(DlnaTransport.stopped, Duration.zero, duration);
    }
  }

  @override
  Future<void> load(DlnaMedia media) async {
    if (_closed) return;
    _endTimer?.cancel();
    _media = media;
    _currentItem = _register(media);
    notifyListeners();
    await _player?.replace(_currentItem, start: Duration.zero);
  }

  @override
  Future<void> play() async {
    if (_closed) return;
    _endTimer?.cancel();
    await _player?.play();
  }

  @override
  Future<void> pause() async {
    if (_closed) return;
    await _player?.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_closed) return;
    _endTimer?.cancel();
    await _player?.seek(position);
  }

  @override
  Future<void> setVolume(double value) async {
    if (_closed) return;
    final clamped = value.clamp(0.0, 1.0);
    _desiredVolume = clamped;
    await _player?.setVolume(clamped);
  }

  @override
  Future<void> stop() async {
    if (_closed) return;
    _endTimer?.cancel();
    final close = _close;
    if (close != null) await close();
  }
}

class _DlnaDirectPlayback extends DirectPlayback {
  const _DlnaDirectPlayback(this._session);

  final DlnaReceiverSession _session;

  @override
  bool get persistResume => false;

  @override
  Future<DirectMedia?> mediaFor(EmbyItem item) async {
    final media = _session._entries[item.id] ?? _session.media;
    return resolveDlnaSource(
      media,
      udn: _session._service.udn,
      controller: _session.controller,
      openCast: _session.openCast,
    );
  }
}
