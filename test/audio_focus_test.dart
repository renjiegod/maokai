import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/audio_focus.dart';
import 'package:maokai/playback/playback_hold.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:material_ui/material_ui.dart';

PlayerOpen _title({bool play = true}) => PlayerOpen(
  generation: 1,
  diagnosticId: 'diagnostic',
  url: Uri.parse('https://emby.example/emby/Videos/1/stream'),
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
  headers: const {},
  position: Duration.zero,
  subtitles: const [],
  playWhenReady: play,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Host host;
  late _Player player;

  setUp(() {
    host = _Host();
    player = _Player(host);
  });

  tearDown(() => player.dispose());

  test(
    'playing requests audio focus; pausing and stopping give it back',
    () async {
      await player.open(_title());
      expect(player.playing, isTrue);
      expect(host.requests, hasLength(1));
      expect(host.holders, {player.owner});

      await player.pause();
      expect(player.playing, isFalse);
      expect(host.holders, isEmpty);

      await player.play();
      expect(player.playing, isTrue);
      expect(host.holders, {player.owner});

      await player.stop();
      expect(host.holders, isEmpty);

      // A title opened paused does not ask for focus.
      await player.open(_title(play: false));
      expect(host.requests, hasLength(2));
      expect(host.holders, isEmpty);
    },
  );

  test('a call pauses playback until focus comes back, unless the viewer '
      'paused meanwhile', () async {
    await player.open(_title());
    await host.send(AudioFocusChange.transientLoss);
    expect(player.playing, isFalse);
    expect(host.holders, {player.owner});

    await host.send(AudioFocusChange.gain);
    expect(player.playing, isTrue);

    await host.send(AudioFocusChange.transientLoss);
    await player.pause();
    expect(host.holders, isEmpty);
    await host.send(AudioFocusChange.gain);
    expect(player.playing, isFalse);
  });

  test(
    'a call that ends behind the lock screen leaves playback paused',
    () async {
      await player.open(_title());
      await host.send(AudioFocusChange.transientLoss);
      player.playbackHold.held = true;
      await host.send(AudioFocusChange.gain);
      expect(player.playing, isFalse);
      expect(host.holders, isEmpty);

      // Unlocking does not resume either; playing asks for focus again.
      player.playbackHold.held = false;
      await host.send(AudioFocusChange.gain);
      expect(player.playing, isFalse);
      await player.play();
      expect(player.playing, isTrue);
      expect(host.holders, {player.owner});
    },
  );

  for (final change in [
    AudioFocusChange.loss,
    AudioFocusChange.noisy,
    AudioFocusChange.background,
  ]) {
    test('${change.name} pauses for good', () async {
      await player.open(_title());
      await host.send(change);
      expect(player.playing, isFalse);
      expect(host.holders, isEmpty);
      await host.send(AudioFocusChange.gain);
      expect(player.playing, isFalse);
    });
  }

  test('unplugging headphones during a call keeps playback paused', () async {
    await player.open(_title());
    await host.send(AudioFocusChange.transientLoss);
    await host.send(AudioFocusChange.noisy);
    expect(host.holders, isEmpty);
    await host.send(AudioFocusChange.gain);
    expect(player.playing, isFalse);
  });

  test('sounds over ours lower the volume until focus comes back', () async {
    await player.open(_title());
    await player.volume(0.8);
    await host.send(AudioFocusChange.duck);
    expect(player.volumes.last, closeTo(0.16, 1e-9));
    expect(player.playing, isTrue);

    // The viewer's volume still applies, lowered.
    await player.volume(0.5);
    expect(player.volumes.last, closeTo(0.1, 1e-9));
    await host.send(AudioFocusChange.gain);
    expect(player.volumes.last, 0.5);

    // Pausing gives focus back at full volume.
    await host.send(AudioFocusChange.duck);
    await player.pause();
    expect(player.volumes.last, 0.5);
    expect(host.holders, isEmpty);
  });

  test('a delayed grant starts playback once the call ends; a denied one '
      'stays paused', () async {
    host.grant = AudioFocusGrant.delayed;
    await player.open(_title());
    expect(player.playing, isFalse);
    await host.send(AudioFocusChange.gain);
    expect(player.playing, isTrue);

    await player.pause();
    host.grant = AudioFocusGrant.denied;
    await player.play();
    expect(player.playing, isFalse);
    expect(host.holders, isEmpty);
    await host.send(AudioFocusChange.gain);
    expect(player.playing, isFalse);
  });

  test('the end of a title or an error gives focus back', () async {
    for (final state in [EngineState.ended, EngineState.error]) {
      await player.play();
      expect(host.holders, {player.owner});
      await player.open(_title());
      player.emit(state);
      await pumpEventQueue();
      expect(host.holders, isEmpty, reason: state.name);
      await host.send(AudioFocusChange.transientLoss);
      expect(player.pauses, 0, reason: state.name);
    }
  });

  test('an answer that comes after a pause does not start playback', () async {
    final answer = Completer<AudioFocusGrant>();
    host.pending = answer;
    final playing = player.play();
    await player.pause();
    answer.complete(AudioFocusGrant.granted);
    await playing;
    expect(player.playing, isFalse);
  });

  test('the method channel host speaks to the Android bridge', () async {
    const channel = MethodChannel('maokai/audio_focus');
    const events = EventChannel('maokai/audio_focus/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'request' ? 'delayed' : null;
    });
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (_, sink) {
          sink.success('transientLoss');
          sink.success('unknown');
          sink.success('gain');
        },
      ),
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockStreamHandler(events, null);
    });

    const android = MethodChannelAudioFocusHost();
    expect(await android.request('player-a'), AudioFocusGrant.delayed);
    await android.abandon('player-a');
    expect(calls.map((call) => call.method), ['request', 'abandon']);
    expect(calls.map((call) => call.arguments), [
      {'owner': 'player-a'},
      {'owner': 'player-a'},
    ]);
    expect(await android.changes.take(2).toList(), [
      AudioFocusChange.transientLoss,
      AudioFocusChange.gain,
    ]);
  });
}

class _Host implements AudioFocusHost {
  AudioFocusGrant grant = AudioFocusGrant.granted;
  Completer<AudioFocusGrant>? pending;
  final requests = <String>[];
  final holders = <String>{};
  final _changes = StreamController<AudioFocusChange>.broadcast(sync: true);

  @override
  Future<AudioFocusGrant> request(String owner) async {
    requests.add(owner);
    final answer = pending;
    pending = null;
    final result = answer == null ? grant : await answer.future;
    if (result != AudioFocusGrant.denied) holders.add(owner);
    return result;
  }

  @override
  Future<void> abandon(String owner) async => holders.remove(owner);

  @override
  Stream<AudioFocusChange> get changes => _changes.stream;

  Future<void> send(AudioFocusChange change) async {
    _changes.add(change);
    await pumpEventQueue();
  }
}

/// Records what reaches the engine underneath the focus handling. Opening
/// stops the previous title first, as the media_kit engine does.
class _Engine extends PlayerEngine {
  final _snapshots = StreamController<PlayerSnapshot>.broadcast(sync: true);
  final volumes = <double>[];
  bool playing = false;
  int pauses = 0;

  void emit(EngineState state) =>
      _snapshots.add(PlayerSnapshot(generation: 1, state: state));

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;
  @override
  Widget surface() => const SizedBox.expand();
  @override
  Future<Map<String, Object?>> capabilities() async => const {};
  @override
  Future<void> open(PlayerOpen request) async {
    await stop();
    pauses = 0;
    playing = request.playWhenReady;
  }

  @override
  Future<void> play() async => playing = true;
  @override
  Future<void> pause() async {
    pauses++;
    playing = false;
  }

  @override
  Future<bool> seek(Duration position) async => true;
  @override
  Future<void> speed(double value) async {}
  @override
  Future<void> volume(double value) async => volumes.add(value);
  @override
  Future<void> selectAudio(String id) async {}
  @override
  Future<void> selectSubtitle(String? id) async {}
  @override
  Future<void> stop() async => playing = false;
  @override
  Future<void> dispose() async {
    await stop();
    await _snapshots.close();
  }
}

class _Player extends _Engine with AudioFocusControl {
  _Player(this.audioFocus);

  @override
  final AudioFocusHost audioFocus;

  @override
  final playbackHold = PlaybackHold(android: false);

  String get owner => (audioFocus as _Host).requests.first;
}
