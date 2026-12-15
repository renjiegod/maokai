import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/direct_media.dart';
import 'package:maokai/playback/playback_controller.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:material_ui/material_ui.dart';

final account = EmbyAccount(
  serverId: 'test-server',
  userId: 'user',
  serverName: 'Emby Test',
  userName: 'Viewer',
  token: 'test-only-token',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
  deviceId: 'test-device',
);

const _minute = 600000000;

EmbyItem episode(int number) => EmbyItem(
  id: 'episode-$number',
  name: '第$number集',
  type: 'Episode',
  seasonNumber: 1,
  episodeNumber: number,
  runtimeTicks: 24 * _minute,
);

void main() {
  test(
    'only rendered playback advances history and midnight splits a stream',
    () async {
      var now = DateTime(2026, 1, 31, 23, 59, 55);
      final harness = _Harness(
        item: episode(1),
        queue: [episode(1)],
        clock: () => now,
      );
      addTearDown(harness.close);
      await harness.controller.begin(resume: false);
      harness.emit(EngineState.buffering);
      harness.emit(EngineState.paused, position: const Duration(seconds: 2));
      await pumpEventQueue();
      expect(harness.store.history, isEmpty);
      harness.emit(EngineState.playing, position: const Duration(seconds: 3));
      harness.emit(EngineState.playing, position: const Duration(seconds: 5));
      await pumpEventQueue();
      final history = harness.store.history;
      expect(history.values.single.positionTicks, 30000000);
      now = DateTime(2026, 2, 1, 0, 0, 1);
      harness.emit(EngineState.playing, position: const Duration(seconds: 6));
      harness.emit(EngineState.paused, position: const Duration(seconds: 7));
      await pumpEventQueue();
      expect(history['2026-01-31/episode-1']!.positionTicks, 50000000);
      expect(history['2026-02-01/episode-1']!.positionTicks, 70000000);
      now = DateTime(2026, 2, 2);
      await harness.close();
      expect(history.length, 2, reason: 'closing after a night on pause');
    },
  );

  test('a direct title opens its own file without asking Emby', () async {
    final direct = _Direct({
      'episode-1': DirectMedia(
        url: Uri.file('/downloads/episode-1.mkv'),
        subtitles: [
          PlayerSubtitle(
            Uri.file('/downloads/episode-1.zh.srt'),
            1,
            'application/x-subrip',
            '简体中文',
            'chi',
          ),
        ],
        label: '离线',
      ),
    });
    final harness = _Harness(
      item: episode(1),
      queue: [episode(1), episode(2)],
      direct: direct,
    );
    addTearDown(harness.close);

    await harness.controller.begin(resume: false);
    final open = harness.engine.opens.single;
    expect(open.url, Uri.file('/downloads/episode-1.mkv'));
    expect(open.relay, isFalse);
    expect(open.headers, isEmpty);
    expect(open.subtitles.single.label, '简体中文');
    expect(harness.controller.directMedia?.label, '离线');
    expect(harness.controller.sources, isEmpty);
    expect(
      harness.transport.paths.where((path) => path.contains('PlaybackInfo')),
      isEmpty,
    );

    harness.emit(EngineState.playing, position: const Duration(minutes: 3));
    await pumpEventQueue();
    harness.emit(EngineState.paused, position: const Duration(minutes: 4));
    await pumpEventQueue();
    expect(direct.saved.last, (
      id: 'episode-1',
      position: const Duration(minutes: 4),
      finished: false,
    ));
    expect(harness.store.saved['episode-1'], 4 * _minute);
    expect(
      harness.transport.paths.where((path) => path.contains('Sessions')),
      isEmpty,
      reason: 'direct titles do not report Emby sessions',
    );
  });

  test(
    'a share selects its sidecar when it arrives and honors subtitles off',
    () async {
      final media = DirectMedia(
        url: Uri.parse('http://127.0.0.1:8080/video.mp4'),
        subtitles: [
          PlayerSubtitle(
            Uri.parse('http://127.0.0.1:8080/video.chs.srt'),
            0,
            'application/x-subrip',
            '简体中文',
            'zh',
          ),
        ],
        defaultSubtitleIndex: 0,
      );
      final harness = _Harness(
        item: episode(1),
        queue: [episode(1), episode(2)],
        direct: _Direct({'episode-1': media, 'episode-2': media}),
      );
      addTearDown(harness.close);
      const subtitle = PlayerTrack(
        id: 'sidecar',
        label: '简体中文',
        streamIndex: 0,
      );

      await harness.controller.begin(resume: false);
      harness.emit(EngineState.playing);
      await pumpEventQueue();
      expect(harness.engine.selections, isEmpty);
      harness.emit(EngineState.playing, subtitles: [subtitle]);
      await pumpEventQueue();
      expect(harness.engine.selections, ['sidecar']);

      await harness.controller.subtitle(null);
      await harness.controller.moveEpisode(1);
      harness.emit(EngineState.playing, subtitles: [subtitle]);
      await pumpEventQueue();
      expect(harness.engine.selections, ['sidecar', null, null]);
    },
  );

  test('a direct title records the end and the next one streams', () async {
    final direct = _Direct({
      'episode-1': DirectMedia(
        url: Uri.parse('https://storage.example/dav/episode-1.mkv'),
        headers: const {'Authorization': 'Basic dGVzdDp0ZXN0'},
        label: '家里的 NAS',
      ),
    });
    final harness = _Harness(
      item: episode(1),
      queue: [episode(1), episode(2)],
      direct: direct,
    );
    addTearDown(harness.close);

    await harness.controller.begin(resume: false);
    final first = harness.engine.opens.single;
    expect(first.relay, isTrue, reason: 'addresses go through the relay');
    expect(first.headers['Authorization'], 'Basic dGVzdDp0ZXN0');
    expect(first.route.baseUri.host, 'storage.example');

    harness.emit(EngineState.playing, position: const Duration(minutes: 3));
    await pumpEventQueue();
    harness.emit(EngineState.ended, position: const Duration(minutes: 24));
    await pumpEventQueue();

    expect(direct.saved.last.finished, isTrue);
    expect(harness.store.history.values.single.finished, isTrue);
    expect(harness.store.history.values.single.downloaded, isTrue);
    harness.emit(EngineState.playing, position: const Duration(minutes: 2));
    await pumpEventQueue();
    expect(harness.store.history.values.last.item.id, 'episode-2');
    expect(harness.store.history.values.last.downloaded, isFalse);
    expect(harness.store.saved['episode-1'], 0);
    expect(harness.controller.item.id, 'episode-2');
    expect(harness.engine.opens, hasLength(2));
    expect(harness.controller.directMedia, isNull);
    expect(
      harness.transport.paths.where((path) => path.contains('PlaybackInfo')),
      hasLength(1),
      reason: 'the second episode is not downloaded and streams from Emby',
    );
    expect(harness.engine.opens.last.url.host, 'emby.example');
  });

  test('closing a direct title saves where it stopped', () async {
    final direct = _Direct({
      'episode-1': DirectMedia(url: Uri.file('/downloads/episode-1.mkv')),
    });
    final harness = _Harness(
      item: episode(1),
      queue: [episode(1)],
      direct: direct,
    );
    await harness.controller.begin(resume: false);
    harness.emit(EngineState.playing, position: const Duration(minutes: 7));
    await pumpEventQueue();

    await harness.close();
    expect(direct.saved.last, (
      id: 'episode-1',
      position: const Duration(minutes: 7),
      finished: false,
    ));
  });
}

class _Direct extends DirectPlayback {
  _Direct(this.media);

  final Map<String, DirectMedia> media;
  final saved = <({String id, Duration position, bool finished})>[];

  @override
  Future<DirectMedia?> mediaFor(EmbyItem item) async => media[item.id];

  @override
  Future<void> saveProgress(
    EmbyItem item,
    Duration position, {
    required bool finished,
  }) async {
    saved.add((id: item.id, position: position, finished: finished));
  }
}

class _Harness {
  _Harness({
    required EmbyItem item,
    required List<EmbyItem> queue,
    DateTime Function()? clock,
    DirectPlayback? direct,
  }) : transport = _Transport() {
    api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());
    controller = PlaybackController(
      api: api,
      store: store,
      account: account,
      engine: engine,
      item: item,
      queue: queue,
      originalOnly: true,
      bitrate: null,
      clock: clock,
      direct: direct,
    );
  }

  final _Transport transport;
  late final EmbyApi api;
  final engine = _Engine();
  final store = _Store();
  late final PlaybackController controller;
  bool _closed = false;

  void emit(
    EngineState state, {
    Duration position = Duration.zero,
    List<PlayerTrack> subtitles = const [],
  }) {
    engine.events.add(
      PlayerSnapshot(
        generation: engine.opens.last.generation,
        state: state,
        position: position,
        duration: const Duration(minutes: 24),
        seekable: true,
        firstFrame: true,
        subtitleTracks: subtitles,
      ),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await controller.close();
    controller.dispose();
    api.close();
  }
}

class _Engine extends PlayerEngine {
  final events = StreamController<PlayerSnapshot>.broadcast();
  final opens = <PlayerOpen>[];
  final selections = <String?>[];

  @override
  Stream<PlayerSnapshot> get snapshots => events.stream;
  @override
  Widget surface() => const SizedBox.expand();
  @override
  Future<Map<String, Object?>> capabilities() async => const {};
  @override
  Future<void> open(PlayerOpen request) async => opens.add(request);
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<bool> seek(Duration position) async => true;
  @override
  Future<void> speed(double value) async {}
  @override
  Future<void> selectAudio(String id) async {}
  @override
  Future<void> selectSubtitle(String? id) async => selections.add(id);
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async => events.close();
}

class _Transport implements EmbyTransport {
  final paths = <String>[];

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    paths.add(uri.path);
    if (uri.path.endsWith('/PlaybackInfo')) {
      return EmbyTransportResponse(
        statusCode: 200,
        headers: const {
          'Content-Type': ['application/json'],
        },
        body: Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'PlaySessionId': 'session',
              'MediaSources': [
                {'Id': 'source', 'SupportsDirectPlay': true},
              ],
            }),
          ),
        ),
      );
    }
    return EmbyTransportResponse(
      statusCode: 204,
      headers: const {},
      body: Uint8List(0),
    );
  }

  @override
  void close() {}
}

class _Store extends Fake implements EmbyStore {
  final saved = <String, int>{};
  final history = <String, WatchEntry>{};

  @override
  Future<void> saveWatchEntry(EmbyAccount account, WatchEntry entry) async {
    history['${entry.day}/${entry.item.id}'] = entry;
  }

  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> saveResumePoint(
    EmbyAccount account,
    String itemId,
    int positionTicks,
  ) async => saved[itemId] = positionTicks;

  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => const [];

  @override
  Future<void> close() async {}
}
