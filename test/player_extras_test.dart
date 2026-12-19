import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/audio/audio_sources.dart';
import 'package:maokai/audio/mpv_audio.dart';
import 'package:maokai/audio/online_audio_panel.dart';
import 'package:maokai/danmaku/dandanplay_client.dart';
import 'package:maokai/danmaku/danmaku_overlay.dart';
import 'package:maokai/danmaku/danmaku_panel.dart';
import 'package:maokai/danmaku/danmaku_settings.dart';
import 'package:maokai/danmaku/danmaku_settings_page.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/playback_controller.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/player_extras.dart';
import 'package:maokai/playback/player_page.dart';
import 'package:maokai/playback/player_panels.dart';
import 'package:maokai/subtitles/online_subtitle_panel.dart';
import 'package:maokai/subtitles/online_subtitles.dart';
import 'package:maokai/subtitles/subtitle_file.dart';
import 'package:maokai/subtitles/subtitle_library.dart';
import 'package:maokai/subtitles/subtitle_settings.dart';
import 'package:maokai/subtitles/web_client.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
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

EmbyItem episode(int number) => EmbyItem(
  id: 'episode-$number',
  name: '第$number集',
  type: 'Episode',
  seriesId: 'series',
  seriesName: '测试动画',
  seasonNumber: 1,
  episodeNumber: number,
  runtimeTicks: 24 * 600000000,
);

const onlineSrt =
    '1\n00:00:01,000 --> 00:00:03,000\n在线第一句\n\n'
    '2\n00:00:04,000 --> 00:00:06,000\n在线第二句\n';

class _Engine extends PlayerEngine {
  _Engine({this.adds = false, this.onlineAudio});

  @override
  final MpvAudio? onlineAudio;

  final bool adds;
  final events = StreamController<PlayerSnapshot>.broadcast();
  final opens = <PlayerOpen>[];
  final added = <PlayerSubtitle>[];
  final selections = <String?>[];
  final seeks = <Duration>[];

  void emit({
    EngineState state = EngineState.playing,
    Duration position = const Duration(seconds: 5),
    List<PlayerTrack> subtitles = const [],
  }) => events.add(
    PlayerSnapshot(
      generation: opens.last.generation,
      state: state,
      position: position,
      duration: const Duration(minutes: 24),
      seekable: true,
      firstFrame: true,
      subtitleTracks: subtitles,
    ),
  );

  @override
  bool get supportsAddingSubtitles => adds;
  @override
  Future<void> addSubtitle(PlayerSubtitle subtitle) async =>
      added.add(subtitle);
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
  Future<bool> seek(Duration position) async {
    seeks.add(position);
    return true;
  }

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
  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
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
  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;
  @override
  Future<void> saveWatchEntry(EmbyAccount account, WatchEntry entry) async {}

  @override
  Future<void> saveResumePoint(
    EmbyAccount account,
    String itemId,
    int positionTicks,
  ) async {}
  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => const [];
  @override
  Future<void> close() async {}
}

class _Web implements WebClient {
  _Web(this.routes);

  final Map<String, Object> routes;

  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async {
    final body = routes[url.path];
    return WebResponse(
      statusCode: body == null ? 404 : 200,
      url: url,
      body: Uint8List.fromList(utf8.encode(jsonEncode(body ?? {}))),
    );
  }
}

class _Provider extends OnlineSubtitleProvider {
  final searches = <String>[];

  @override
  String get id => 'fake';
  @override
  String get label => '测试源';

  @override
  Future<List<OnlineSubtitleResult>> search(String keyword) async {
    searches.add(keyword);
    return [
      OnlineSubtitleResult(
        provider: id,
        id: 'r1',
        title: '测试动画.S01E02.chs.srt',
        format: 'srt',
        url: Uri.parse('https://subs.example/r1.srt'),
      ),
    ];
  }

  @override
  Future<SubtitleFile> download(OnlineSubtitleResult result) async =>
      const SubtitleFile(
        name: '测试动画.S01E02.chs.srt',
        format: 'srt',
        text: onlineSrt,
      );
}

PlayerExtras extras({
  WebClient? web,
  OnlineSubtitleLibrary? library,
  List<OnlineSubtitleProvider> providers = const [],
}) => PlayerExtras(
  danmaku: DanmakuStore(
    preferences: MemoryPreferenceStore(),
    secrets: MemorySecretStore(),
  ),
  subtitleSettings: OnlineSubtitleSettingsStore(MemoryPreferenceStore()),
  // Without a library folder, saved subtitles never load.
  library:
      library ??
      OnlineSubtitleLibrary(root: () => Completer<Directory>().future),
  web: web ?? _Web(const {}),
  subtitleProviders: (_) => providers,
  autoDelay: Duration.zero,
);

Future<_Engine> _openPlayer(
  WidgetTester tester,
  PlayerExtras services, {
  _Engine? engine,
  bool television = false,
}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final player = engine ?? _Engine();
  final app = AppController(EmbyApi(transport: _Transport()), _Store())
    ..account = account
    ..accounts = [account];
  addTearDown(app.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: PlayerPage(
        television: television,
        controller: app,
        account: account,
        item: episode(2),
        queue: [episode(1), episode(2), episode(3)],
        originalOnly: true,
        resume: false,
        engine: player,
        extras: services,
      ),
    ),
  );
  await tester.pump();
  player.emit(state: EngineState.paused);
  await tester.pump();
  return player;
}

/// Lets real file operations finish between frames.
Future<void> settle(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(done(), isTrue);
}

void main() {
  group('attaching subtitles while playing', () {
    PlaybackController controller(_Engine engine) => PlaybackController(
      api: EmbyApi(transport: _Transport()),
      store: _Store(),
      account: account,
      engine: engine,
      item: episode(1),
      queue: [episode(1), episode(2)],
      originalOnly: true,
      bitrate: null,
    );

    final file = PlayerSubtitle(
      Uri.file('/data/online.srt'),
      PlaybackController.attachedSubtitleBase,
      'application/x-subrip',
      '在线 · online',
      null,
    );

    test('reopens where it was on engines that cannot add tracks', () async {
      final engine = _Engine();
      final player = controller(engine);
      addTearDown(() async {
        await player.close();
        player.dispose();
      });
      await player.begin(resume: false);
      engine.emit(position: const Duration(minutes: 5));
      await pumpEventQueue();

      await player.attachSubtitle(file);
      expect(engine.opens, hasLength(2));
      expect(engine.opens.last.position, const Duration(minutes: 5));
      expect(engine.opens.last.playWhenReady, isTrue);
      expect(engine.opens.last.subtitles.single.url, file.url);
      expect(player.hasSubtitleStreams, isTrue);

      // Once the side-loaded track shows up it is selected, whatever the
      // language preference says.
      engine.emit(
        subtitles: [
          const PlayerTrack(id: 'g0-t0', label: 'English', language: 'eng'),
          PlayerTrack(
            id: 'g1-t0',
            label: '在线 · online',
            streamIndex: PlaybackController.attachedSubtitleBase,
          ),
        ],
      );
      await pumpEventQueue();
      expect(engine.selections, ['g1-t0']);
      expect(
        player.attachedSubtitleShown,
        PlaybackController.attachedSubtitleBase,
      );

      await player.retry();
      expect(engine.opens.last.subtitles.single.url, file.url);
      await player.jumpTo(episode(2));
      expect(engine.opens.last.subtitles, isEmpty);
      expect(player.attachedSubtitles, isEmpty);
    });

    test('adds the track in place where the engine can', () async {
      final engine = _Engine(adds: true);
      final player = controller(engine);
      addTearDown(() async {
        await player.close();
        player.dispose();
      });
      await player.begin(resume: false);
      engine.emit();
      await pumpEventQueue();
      await player.attachSubtitle(file);
      expect(engine.opens, hasLength(1));
      expect(engine.added.single.id, 'external:${file.index}');
      await player.detachSubtitle(file.index);
      expect(engine.selections.last, isNull);
      expect(player.attachedSubtitles, isEmpty);
    });
  });

  testWidgets('UHD address is masked, restored and used for playback', (
    tester,
  ) async {
    const address = '${uhdDanmakuRoot}test-personal-key/';
    const prefix = '/api/v1/danmu/test-personal-key/api/v2';
    final preferences = MemoryPreferenceStore();
    final secrets = MemorySecretStore();
    DanmakuStore create() =>
        DanmakuStore(preferences: preferences, secrets: secrets);
    final store = create();
    await tester.pumpWidget(
      MaterialApp(home: DanmakuSettingsPage(store: store)),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField).first;
    await tester.enterText(field, uhdDanmakuRoot);
    await tester.pumpAndSettle();
    expect(find.textContaining('请粘贴完整'), findsOneWidget);
    await tester.enterText(field, address);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    expect(find.text('AppSecret'), findsNothing);
    await tester.tap(find.text('播放时显示弹幕'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(
      preferences.values.values.join(),
      isNot(contains('test-personal-key')),
    );
    expect(secrets.values.values, contains(address));

    final restored = create();
    final services = PlayerExtras(
      danmaku: restored,
      subtitleSettings: OnlineSubtitleSettingsStore(MemoryPreferenceStore()),
      web: _Web(const {
        '$prefix/search/anime': {
          'animes': [
            {'animeId': 9, 'animeTitle': '测试动画(2024)【动漫】from qq', 'type': '动漫'},
          ],
        },
        '$prefix/bangumi/9': {
          'bangumi': {
            'episodes': [
              {
                'episodeId': 92,
                'episodeNumber': '2',
                'episodeTitle': '【qq】 第2集',
              },
            ],
          },
        },
        '$prefix/comment/92': {
          'comments': [
            {'p': '6,1,16777215,[qq]', 'm': '测试'},
          ],
        },
      }),
    );
    await _openPlayer(tester, services);
    await tester.pumpAndSettle();
    expect(find.byType(DanmakuOverlay), findsOneWidget);
    await tester.tap(find.byTooltip('弹幕设置'));
    await tester.pumpAndSettle();
    expect(find.text('1 条弹幕 · 自动匹配'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());

    await tester.pumpWidget(
      MaterialApp(home: DanmakuSettingsPage(store: restored)),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.tap(find.byTooltip('清空弹幕服务器地址'));
    await tester.pumpAndSettle();
    expect(find.text('AppSecret'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(restored.settings.server, defaultDanmakuServer);
    expect(secrets.values, isEmpty);
  });

  testWidgets('the danmaku toggle matches, loads and shows comments', (
    tester,
  ) async {
    Map<String, Object> comments(String text, int count) => {
      'count': count,
      'comments': [
        for (var i = 0; i < count; i++)
          {'cid': i, 'p': '${i + 1}.0,1,16777215,u', 'm': '$text$i'},
      ],
    };
    final services = extras(
      web: _Web({
        '/api/v2/search/anime': {
          'success': true,
          'animes': [
            {
              'animeId': 77,
              'animeTitle': '测试动画',
              'type': 'tvseries',
              'typeDescription': 'TV动画',
              'episodeCount': 12,
            },
            {
              'animeId': 78,
              'animeTitle': '测试动画 第二季',
              'type': 'tvseries',
              'typeDescription': 'TV动画',
              'episodeCount': 12,
            },
          ],
        },
        '/api/v2/bangumi/77': {
          'bangumi': {
            'episodes': [
              for (var i = 1; i <= 3; i++)
                {
                  'episodeId': 770000 + i,
                  'episodeTitle': '第$i话',
                  'episodeNumber': '$i',
                },
            ],
          },
        },
        '/api/v2/bangumi/78': {
          'bangumi': {
            'episodes': [
              {
                'episodeId': 780001,
                'episodeTitle': '第1话 新的开始',
                'episodeNumber': '1',
              },
            ],
          },
        },
        '/api/v2/comment/770002': comments('自动', 3),
        '/api/v2/comment/780001': comments('手动', 5),
      }),
    );
    final engine = await _openPlayer(tester, services, television: true);
    expect(find.byType(DanmakuOverlay), findsNothing);

    await tester.tap(find.byTooltip('开启弹幕'));
    await tester.pump();
    await tester.pump();
    expect(services.danmaku.settings.enabled, isTrue);
    expect(find.byType(DanmakuOverlay), findsOneWidget);

    await tester.tap(find.byTooltip('弹幕设置'));
    await tester.pumpAndSettle();
    expect(find.byType(DanmakuPanel), findsOneWidget);
    expect(find.text('测试动画 · 第2话'), findsOneWidget);
    expect(find.text('3 条弹幕 · 自动匹配'), findsOneWidget);

    // Navigate past the offset and opacity sliders without changing either.
    final before = services.danmaku.settings;
    for (var i = 0; i < 5; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    final focusedSlider = FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<Slider>();
    expect(focusedSlider?.value, before.fontScale);
    expect(services.danmaku.settings.opacity, before.opacity);

    // The offset can be kept for the series.
    tester.widget<Slider>(find.byType(Slider).first).onChanged!(2);
    await tester.pump();
    expect(find.text('时间偏移 · 延后 2.0 秒'), findsOneWidget);
    await tester.tap(find.text('保存为本剧默认'));
    await tester.pump();
    expect(
      services.danmaku.seriesOffset('series:series'),
      const Duration(seconds: 2),
    );

    // Manual matching: search, title, episode.
    await tester.tap(find.text('手动匹配'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '测试动画'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    final field = tester.state<EditableTextState>(find.byType(EditableText));
    expect(field.widget.focusNode.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(field.widget.focusNode.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('测试动画 第二季'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第1话 新的开始'));
    await tester.pumpAndSettle();
    expect(find.text('测试动画 第二季 · 第1话 新的开始'), findsOneWidget);
    expect(find.text('5 条弹幕 · 手动匹配'), findsOneWidget);
    final pick = services.danmaku.pick('series:series');
    expect(pick?.animeId, 78);
    expect(pick?.episodeDelta, -1);

    // Playing moves the comments; the overlay keeps up without errors.
    engine.emit(position: const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    engine.emit(
      state: EngineState.paused,
      position: const Duration(seconds: 2),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭弹幕'));
    await tester.pump();
    expect(find.byType(DanmakuOverlay), findsNothing);
    expect(services.danmaku.settings.enabled, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'online audio menu opens with no embedded tracks, adjusts timing and restores',
    (tester) async {
      var id = '1';
      var delay = '';
      final local = Uri.parse('http://127.0.0.1/track.mka');
      final audio = MpvAudio(
        read: (key) async => switch (key) {
          'aid' => id,
          'track-list/count' => '1',
          'track-list/0/external' => 'yes',
          'track-list/0/external-filename' => local.toString(),
          'track-list/0/type' => 'audio',
          'track-list/0/id' => '2',
          _ => '',
        },
        write: (key, value) async {
          delay = value;
        },
        command: (_) async {},
        select: (value) async {
          id = value;
        },
      );
      addTearDown(audio.close);
      await _openPlayer(tester, extras(), engine: _Engine(onlineAudio: audio));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('音轨'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('在线音轨…'));
      await tester.pumpAndSettle();
      expect(find.byType(OnlineAudioPanel), findsOneWidget);
      expect(find.text('Emby 其他版本'), findsOneWidget);
      await audio.use(
        AudioChoice(
          label: '国语配音',
          source: 'NAS',
          open: () async => AudioInput(local, () async {}),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('国语配音'), findsOneWidget);
      await tester.tap(find.byTooltip('提前 100 毫秒'));
      await tester.pumpAndSettle();
      expect(delay, '-0.1');
      await tester.tap(find.text('恢复原声'));
      await tester.pumpAndSettle();
      expect(delay, '0.0');
      expect(id, '1');
      await tester.tap(find.text('互联网'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, '测试动画 S01E02'), findsOneWidget);
      expect(find.text('SubHD'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('online subtitles download, attach and show in the timeline', (
    tester,
  ) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('maokai-online'),
    ))!;
    addTearDown(() => root.deleteSync(recursive: true));
    final provider = _Provider();
    final services = extras(
      library: OnlineSubtitleLibrary(root: () async => root),
      providers: [provider],
    );
    final engine = await _openPlayer(
      tester,
      services,
      engine: _Engine(adds: true),
      television: true,
    );
    await tester.pumpAndSettle();

    // The subtitle menu leads to the online panel.
    await tester.tap(find.byTooltip('字幕'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('在线字幕…'));
    await tester.pumpAndSettle();
    expect(find.byType(OnlineSubtitlePanel), findsOneWidget);
    expect(find.widgetWithText(TextField, '测试动画 S01E02'), findsOneWidget);
    expect(find.widgetWithText(FilterChip, '测试源'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    final field = tester.state<EditableTextState>(find.byType(EditableText));
    expect(field.widget.focusNode.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('测试源'))).hasFocus, isTrue);

    await tester.tap(find.byTooltip('搜索字幕'));
    await tester.pumpAndSettle();
    expect(provider.searches, ['测试动画 S01E02']);
    expect(find.text('测试动画.S01E02.chs.srt'), findsOneWidget);

    await tester.tap(find.text('测试动画.S01E02.chs.srt'));
    await settle(tester, () => engine.added.isNotEmpty);
    final attached = engine.added.single;
    expect(attached.url.scheme, 'file');
    expect(attached.index, PlaybackController.attachedSubtitleBase);
    expect(File.fromUri(attached.url).readAsStringSync(), onlineSrt);
    await tester.pump();
    expect(find.textContaining('正在显示'), findsOneWidget);

    // Desktop engines then list it as the selected subtitle.
    engine.emit(
      state: EngineState.paused,
      subtitles: [
        PlayerTrack(
          id: attached.id,
          label: attached.label,
          streamIndex: attached.index,
          selected: true,
        ),
      ],
    );
    await tester.pump();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('字幕时间线'));
    await tester.pump();
    expect(find.byType(SubtitleTimelinePanel), findsOneWidget);
    await settle(tester, () => find.text('在线第二句').evaluate().isNotEmpty);
    await tester.tap(find.text('在线第二句'));
    await tester.pump();
    expect(engine.seeks.last, const Duration(seconds: 4));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SubtitleTimelinePanel), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
