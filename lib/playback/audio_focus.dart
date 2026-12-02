import 'dart:async';

import 'package:flutter/services.dart';

import '../emby/models.dart' show recordFailure;
import 'playback_hold.dart';
import 'player_engine.dart';

/// How Android answered a request for audio focus.
enum AudioFocusGrant {
  granted,

  /// A call holds the audio; focus follows when it ends.
  delayed,
  denied,
}

/// What Android tells a player that holds or waits for audio focus.
enum AudioFocusChange {
  /// Another app started playing.
  loss,

  /// A call, an alarm or a voice assistant needs the audio for a while.
  transientLoss,

  /// A short sound, such as a notification, plays over ours.
  duck,

  /// Focus is back after a transient loss or a delayed request.
  gain,

  /// Headphones were unplugged or a Bluetooth headset disconnected.
  noisy,

  /// The app left the screen.
  background,
}

/// Android's audio focus, for players that do not request it themselves.
abstract interface class AudioFocusHost {
  /// Requests focus for [owner]. Android keeps it until every owner lets go.
  Future<AudioFocusGrant> request(String owner);

  /// Gives focus back for [owner].
  Future<void> abandon(String owner);

  Stream<AudioFocusChange> get changes;
}

class MethodChannelAudioFocusHost implements AudioFocusHost {
  const MethodChannelAudioFocusHost();

  static const _channel = MethodChannel('maokai/audio_focus');
  static final _changes = const EventChannel('maokai/audio_focus/events')
      .receiveBroadcastStream()
      .map((event) => AudioFocusChange.values.asNameMap()[event])
      .where((change) => change != null)
      .cast<AudioFocusChange>();

  @override
  Future<AudioFocusGrant> request(String owner) async =>
      AudioFocusGrant.values.asNameMap()[await _channel.invokeMethod<String>(
        'request',
        {'owner': owner},
      )] ??
      AudioFocusGrant.denied;

  @override
  Future<void> abandon(String owner) =>
      _channel.invokeMethod<void>('abandon', {'owner': owner});

  @override
  Stream<AudioFocusChange> get changes => _changes;
}

enum _Focus {
  /// Not requested: paused, stopped or never played.
  none,

  /// Held while playing.
  playing,

  /// Requested but paused for a call or another transient loss; playback
  /// continues on [AudioFocusChange.gain].
  waiting,
}

/// Requests audio focus while the engine plays and follows what Android asks,
/// the way ExoPlayer handles movies: another app starting to play, unplugged
/// headphones and the app leaving the screen pause playback; a call or voice
/// assistant pauses it until focus comes back, unless the app lock covers
/// the app by then; notifications play over a quieter player. Pausing,
/// stopping or disposing the engine gives focus back.
mixin AudioFocusControl on PlayerEngine {
  AudioFocusHost get audioFocus;

  /// Set while the app lock covers the app.
  PlaybackHold get playbackHold => PlaybackHold.instance;

  /// Volume while another app's sound plays over ours, as in ExoPlayer.
  static const duckVolume = 0.2;

  static var _players = 0;
  final _focusOwner = 'player-${++_players}';
  var _focus = _Focus.none;
  var _ducked = false;
  var _volume = 1.0;

  /// Counts play, pause and stop requests, so an answer from Android that
  /// arrives after a newer request is dropped.
  var _command = 0;
  StreamSubscription<AudioFocusChange>? _changes;
  StreamSubscription<PlayerSnapshot>? _ends;

  void _follow() {
    _changes ??= audioFocus.changes.listen(_onChange);
    _ends ??= snapshots.listen((snapshot) {
      if (_focus != _Focus.none &&
          (snapshot.state == EngineState.ended ||
              snapshot.state == EngineState.error)) {
        _command++;
        unawaited(_release());
      }
    });
  }

  Future<AudioFocusGrant> _request() async {
    try {
      return await audioFocus.request(_focusOwner);
    } catch (error, stack) {
      // Playback does not depend on focus; play as before.
      recordFailure(error, stack, operation: '请求音频焦点');
      return AudioFocusGrant.granted;
    }
  }

  /// Gives focus back and restores a lowered volume.
  Future<void> _release() async {
    _focus = _Focus.none;
    try {
      if (_ducked) {
        _ducked = false;
        await super.volume(_volume);
      }
      await audioFocus.abandon(_focusOwner);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '释放音频焦点');
    }
  }

  void _granted(AudioFocusGrant grant) => _focus = switch (grant) {
    AudioFocusGrant.granted => _Focus.playing,
    AudioFocusGrant.delayed => _Focus.waiting,
    AudioFocusGrant.denied => _Focus.none,
  };

  @override
  Future<void> open(PlayerOpen request) async {
    _follow();
    // Stops the previous title first, which gives its focus back.
    await super.open(request);
    if (!request.playWhenReady) return;
    final command = ++_command;
    final grant = await _request();
    if (command != _command) return;
    _granted(grant);
    // Another app keeps the audio, e.g. during a call: wait paused.
    if (grant != AudioFocusGrant.granted) await super.pause();
  }

  @override
  Future<void> play() async {
    final command = ++_command;
    final grant = await _request();
    if (command != _command) return;
    _granted(grant);
    if (grant == AudioFocusGrant.granted) await super.play();
  }

  @override
  Future<void> pause() async {
    _command++;
    try {
      await super.pause();
    } finally {
      await _release();
    }
  }

  @override
  Future<void> stop() async {
    _command++;
    try {
      await super.stop();
    } finally {
      await _release();
    }
  }

  @override
  Future<void> volume(double value) {
    _volume = value;
    return super.volume(_ducked ? value * duckVolume : value);
  }

  @override
  Future<void> dispose() async {
    try {
      await super.dispose();
    } finally {
      await _changes?.cancel();
      await _ends?.cancel();
    }
  }

  Future<void> _onChange(AudioFocusChange change) async {
    if (_focus == _Focus.none) return;
    try {
      switch (change) {
        case AudioFocusChange.loss ||
            AudioFocusChange.noisy ||
            AudioFocusChange.background:
          _command++;
          _focus = _Focus.none;
          await super.pause();
          await _release();
        case AudioFocusChange.transientLoss:
          if (_focus != _Focus.playing) return;
          _command++;
          _focus = _Focus.waiting;
          await super.pause();
        case AudioFocusChange.duck:
          if (_ducked) return;
          _ducked = true;
          await super.volume(_volume * duckVolume);
        case AudioFocusChange.gain:
          if (_ducked) {
            _ducked = false;
            await super.volume(_volume);
          }
          if (_focus != _Focus.waiting) return;
          _command++;
          if (playbackHold.held) {
            // Stays paused behind the lock screen, as if paused by hand.
            await _release();
            return;
          }
          _focus = _Focus.playing;
          await super.play();
      }
    } catch (error, stack) {
      recordFailure(error, stack, operation: '处理音频焦点');
    }
  }
}
