import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/danmaku/danmaku_settings.dart';
import 'package:maokai/dlna/dlna_player_page.dart';
import 'package:maokai/dlna/renderer_client.dart';
import 'package:maokai/dlna/renderer_service.dart';
import 'package:maokai/dlna/upnp.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/anime4k.dart';
import 'package:maokai/playback/engine_factory.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/player_extras.dart';
import 'package:maokai/subtitles/subtitle_library.dart';
import 'package:maokai/subtitles/subtitle_settings.dart';
import 'package:maokai/subtitles/subtitle_style.dart';
import 'package:maokai/subtitles/web_client.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:material_ui/material_ui.dart';

PlayerExtras _testExtras() {
  final preferences = MemoryPreferenceStore();
  return PlayerExtras(
    danmaku: DanmakuStore(preferences: preferences),
    subtitleSettings: OnlineSubtitleSettingsStore(preferences),
    subtitleStyle: SubtitleStyleStore(preferences),
    library: OnlineSubtitleLibrary(),
    web: _SilentWebClient(),
    subtitleProviders: (_) => const [],
    anime4k: Anime4kStore(preferences),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DlnaPlayerPage', () {
    testWidgets(
      'reuses full PlayerPage controls, hides Emby-only actions, and opens HLS without relay',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final engine = _FakeEngine();
        final store = _RecordingStore();
        final controller = AppController(EmbyApi(), store)
          ..playerKernel = PlayerKernel.mpv;
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: DlnaPlayerPage(
              controller: controller,
              media: DlnaMedia(
                uri: Uri.parse('http://192.168.1.20:8080/live/index.m3u8'),
                metadata: didlVideo(
                  id: '1',
                  title: '投屏电影',
                  uri: Uri.parse('http://192.168.1.20:8080/live/index.m3u8'),
                  mimeType: 'application/vnd.apple.mpegurl',
                  duration: const Duration(minutes: 45),
                ),
                item: DidlItem.parse(
                  didlVideo(
                    id: '1',
                    title: '投屏电影',
                    uri: Uri.parse('http://192.168.1.20:8080/live/index.m3u8'),
                    mimeType: 'application/vnd.apple.mpegurl',
                    duration: const Duration(minutes: 45),
                  ),
                ),
              ),
              engine: engine,
              engines: PlayerEngines(android: true, build: (_) => engine),
              extras: _testExtras(),
            ),
          ),
        );
        await tester.pump();

        expect(engine.opens, hasLength(1));
        expect(engine.opens.single.hls, isTrue);
        expect(engine.opens.single.relay, isFalse);

        engine.emit(
          EngineState.playing,
          position: const Duration(seconds: 12),
          duration: const Duration(minutes: 45),
          audioTracks: const [
            PlayerTrack(id: 'a1', label: '国语', selected: true),
            PlayerTrack(id: 'a2', label: '英语'),
          ],
          subtitleTracks: const [
            PlayerTrack(id: 's1', label: '简体中文', selected: true),
          ],
        );
        await tester.pump();

        // Top bar shows title, DLNA badge, playback info, but no Emby-only actions.
        expect(find.text('投屏电影'), findsOneWidget);
        expect(find.text('DLNA 投屏'), findsOneWidget);
        expect(find.text('原画'), findsOneWidget);
        expect(find.text('线路'), findsNothing);
        expect(find.byTooltip('投放'), findsNothing);

        // Full PlayerPage toolbar features are present.
        expect(find.byTooltip('音轨'), findsOneWidget);
        expect(find.byTooltip('字幕'), findsOneWidget);
        expect(find.byTooltip('在线字幕'), findsOneWidget);
        expect(find.byTooltip('字幕时间偏移'), findsOneWidget);
        expect(find.byTooltip('开启弹幕'), findsOneWidget);
        expect(find.byTooltip('弹幕设置'), findsOneWidget);
        expect(find.text('1.0×'), findsOneWidget);
        expect(find.byTooltip('睡眠定时'), findsOneWidget);
        expect(find.byTooltip('画面比例'), findsOneWidget);
        expect(find.byTooltip('Anime4K 超分'), findsOneWidget);
        expect(find.byTooltip('播放内核'), findsOneWidget);

        if (Platform.isMacOS) {
          expect(find.byTooltip('进入全屏'), findsOneWidget);
          const right = Offset(960, 320);
          await tester.tapAt(right, kind: PointerDeviceKind.mouse);
          await tester.pump(const Duration(milliseconds: 80));
          await tester.tapAt(right, kind: PointerDeviceKind.mouse);
          await tester.pump();
          expect(engine.seeks.last, const Duration(seconds: 22));
          await tester.dragFrom(
            right,
            const Offset(0, 120),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          expect(engine.volumes.last, inExclusiveRange(0, 1));
          await tester.dragFrom(
            right,
            const Offset(0, -170),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          expect(engine.volumes.last, 1);
        }

        // Speed menu works and reaches the engine.
        await tester.tap(find.text('1.0×'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('1.5×'));
        await tester.pumpAndSettle();
        expect(engine.speeds, [1.5]);
        expect(find.text('1.5×'), findsOneWidget);

        // Fit menu works and reaches the engine.
        await tester.tap(find.byTooltip('画面比例'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(VideoFit.cover.label));
        await tester.pumpAndSettle();
        expect(engine.fits, [VideoFit.cover]);

        // Unmounting does not write DLNA resume points to the Emby store.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(store.savedResumePoints, isEmpty);
      },
    );

    testWidgets(
      'handles DLNA SOAP commands, switches cast media, and closes on Stop',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final previousHttp = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousHttp);

        final service = DlnaRendererService.instance;
        await tester.runAsync(
          () => service.start(
            name: 'Maokai 测试电视',
            udn: 'uuid:test-dlna-player',
            advertise: false,
          ),
        );
        final location = Uri.parse(
          'http://127.0.0.1:${service.port}/dlna/description.xml',
        );
        final desc = (await tester.runAsync(() async {
          final http = HttpClient();
          final req = await http.getUrl(location);
          final res = await req.close();
          final body = await res.transform(utf8.decoder).join();
          http.close();
          return body;
        }))!;
        final client = DlnaRendererClient(
          parseDeviceDescription(desc, location),
        );
        addTearDown(() async {
          client.close();
          await service.stop();
        });

        final engine = _FakeEngine();
        final controller = AppController(EmbyApi(), _RecordingStore())
          ..account = EmbyAccount(
            serverId: 'server',
            userId: 'user',
            userName: 'viewer',
            serverName: 'Emby',
            token: 'tv-secret',
            deviceId: 'tv',
            route: EmbyRoute(
              baseUri: Uri.parse('https://movies.invalid/'),
              proxy: const EmbyProxy(host: 'tv-proxy.invalid', port: 8888),
            ),
          );
        addTearDown(controller.dispose);
        final firstUri = Uri.parse('https://movies.invalid/first.mp4');
        final secondUri = Uri.parse('http://192.168.1.20:8080/song.mp3');

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => DlnaPlayerPage(
                        controller: controller,
                        media: DlnaMedia(
                          uri: firstUri,
                          metadata: '',
                          item: DidlItem(
                            title: '第一部片',
                            uri: firstUri,
                            mimeType: 'video/mp4',
                            upnpClass: 'object.item.videoItem',
                            duration: const Duration(minutes: 10),
                          ),
                        ),
                        engine: engine,
                        extras: _testExtras(),
                      ),
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('第一部片'), findsOneWidget);
        expect(engine.opens, hasLength(1));

        expect(engine.opens.single.route.proxy?.host, 'tv-proxy.invalid');
        expect(engine.opens.single.headers, isEmpty);
        expect(engine.opens.single.relay, isTrue);

        // Report playing and verify SOAP GetTransportInfo & GetPositionInfo.
        engine.emit(
          EngineState.playing,
          position: const Duration(seconds: 35),
          duration: const Duration(minutes: 10),
        );
        await tester.pump();
        expect(
          await tester.runAsync(client.transportState),
          RendererTransport.playing,
        );
        final info = await tester.runAsync(client.positionInfo);
        expect(info!.position, const Duration(seconds: 35));
        expect(info.duration, const Duration(minutes: 10));

        // Idempotent Play while already playing does not pause.
        await tester.runAsync(client.play);
        expect(engine.pauses, 0);

        // Pause, Seek, SetVolume via SOAP.
        await tester.runAsync(client.pause);
        expect(engine.pauses, 1);
        engine.emit(
          EngineState.paused,
          position: const Duration(seconds: 35),
          duration: const Duration(minutes: 10),
        );
        await tester.pump();
        expect(
          await tester.runAsync(client.transportState),
          RendererTransport.paused,
        );

        await tester.runAsync(() => client.seek(const Duration(minutes: 2)));
        expect(engine.seeks, [const Duration(minutes: 2)]);

        await tester.runAsync(() => client.setVolume(45));
        expect(engine.volumes.last, closeTo(0.45, 0.001));
        await tester.runAsync(() => client.setMuted(true));
        await tester.pump();
        expect(engine.volumes.last, 0);
        await tester.tap(find.byTooltip('取消静音'));
        await tester.pump();
        expect(engine.volumes.last, closeTo(0.45, 0.001));
        expect(await tester.runAsync(client.muted), isFalse);
        expect(await tester.runAsync(client.volume), 45);
        await tester.tap(find.byTooltip('静音'));
        await tester.pump();
        expect(await tester.runAsync(client.volume), 0);
        await tester.tap(find.byTooltip('取消静音'));
        await tester.pump();
        expect(await tester.runAsync(client.volume), 45);

        // Casting a new audio URI replaces playback in place and shows music icon.
        const audioMetadata =
            '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
            'xmlns:dc="http://purl.org/dc/elements/1.1/" '
            'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
            '<item id="2" parentID="0" restricted="1">'
            '<dc:title>测试音频</dc:title>'
            '<upnp:class>object.item.audioItem.musicTrack</upnp:class>'
            '<res protocolInfo="http-get:*:audio/mpeg:*">http://192.168.1.20:8080/song.mp3</res>'
            '</item></DIDL-Lite>';
        await tester.runAsync(() => client.setUri(secondUri, audioMetadata));
        // Flush FakeAsync -> root zone microtasks across the HTTP/controller boundary.
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        expect(engine.opens, hasLength(2));
        expect(engine.opens.last.url, secondUri);
        expect(engine.opens.last.route.proxy, isNull);
        expect(engine.opens.last.relay, isFalse);
        expect(find.text('测试音频'), findsOneWidget);
        expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);

        // Stop closes the player route and returns to the launcher page.
        await tester.runAsync(client.stop);
        await tester.pumpAndSettle();
        expect(find.text('打开'), findsOneWidget);
        expect(find.text('测试音频'), findsNothing);
      },
    );

    testWidgets(
      'keeps DLNA service attached across playback kernel switch and routes commands to new engine',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final previousHttp = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousHttp);

        final service = DlnaRendererService.instance;
        await tester.runAsync(
          () => service.start(
            name: 'Maokai Kernel Test',
            udn: 'uuid:test-dlna-kernel',
            advertise: false,
          ),
        );
        final location = Uri.parse(
          'http://127.0.0.1:${service.port}/dlna/description.xml',
        );
        final desc = (await tester.runAsync(() async {
          final http = HttpClient();
          final req = await http.getUrl(location);
          final res = await req.close();
          final body = await res.transform(utf8.decoder).join();
          http.close();
          return body;
        }))!;
        final client = DlnaRendererClient(
          parseDeviceDescription(desc, location),
        );
        addTearDown(() async {
          client.close();
          await service.stop();
        });

        final created = <(PlayerKernel?, _FakeEngine)>[];
        final engines = PlayerEngines(
          android: true,
          build: (kernel) {
            final engine = _FakeEngine();
            created.add((kernel, engine));
            return engine;
          },
        );
        final controller = AppController(EmbyApi(), _RecordingStore())
          ..playerKernel = PlayerKernel.exoplayer;
        addTearDown(controller.dispose);

        final uri = Uri.parse('http://192.168.1.20:8080/movie.mkv');
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => DlnaPlayerPage(
                        controller: controller,
                        media: DlnaMedia(uri: uri, metadata: ''),
                        engines: engines,
                        extras: _testExtras(),
                      ),
                    ),
                  ),
                  child: const Text('首页'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('首页'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(created, hasLength(1));
        expect(created.first.$1, PlayerKernel.exoplayer);
        final first = created.first.$2;

        first.emit(
          EngineState.playing,
          position: const Duration(seconds: 75),
          duration: const Duration(minutes: 20),
        );
        await tester.pump();
        expect(
          await tester.runAsync(client.transportState),
          RendererTransport.playing,
        );

        // Switch kernel to mpv via toolbar.
        await tester.tap(find.byTooltip('播放内核'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('mpv'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(created, hasLength(2));
        expect(created.last.$1, PlayerKernel.mpv);
        final second = created.last.$2;
        expect(second.opens.single.url, uri);
        expect(second.opens.single.position, const Duration(seconds: 75));

        second.emit(
          EngineState.playing,
          position: const Duration(seconds: 76),
          duration: const Duration(minutes: 20),
        );
        await tester.pump();

        // Remote SOAP commands now control the new mpv engine.
        await tester.runAsync(client.pause);
        expect(second.pauses, 1);
        await tester.runAsync(() => client.seek(const Duration(minutes: 5)));
        expect(second.seeks, [const Duration(minutes: 5)]);

        await tester.runAsync(client.stop);
        await tester.pumpAndSettle();
        expect(find.text('首页'), findsOneWidget);
      },
    );

    testWidgets('auto-closes two seconds after playback ends', (tester) async {
      final engine = _FakeEngine();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => DlnaPlayerPage(
                      media: DlnaMedia(
                        uri: Uri.parse('http://192.168.1.20:8080/short.mp4'),
                        metadata: '',
                      ),
                      engine: engine,
                      extras: _testExtras(),
                    ),
                  ),
                ),
                child: const Text('主页面'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('主页面'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      engine.emit(
        EngineState.playing,
        position: const Duration(seconds: 58),
        duration: const Duration(minutes: 1),
      );
      await tester.pump();
      engine.emit(
        EngineState.ended,
        position: const Duration(minutes: 1),
        duration: const Duration(minutes: 1),
      );
      await tester.pump();
      expect(find.text('DLNA 投屏'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('主页面'), findsOneWidget);
      expect(find.text('DLNA 投屏'), findsNothing);
    });

    testWidgets(
      'a new cast URI arriving before auto-close keeps the player open',
      (tester) async {
        final previousHttp = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousHttp);

        final service = DlnaRendererService.instance;
        await tester.runAsync(
          () => service.start(
            name: 'Maokai Next Test',
            udn: 'uuid:test-dlna-next',
            advertise: false,
          ),
        );
        final location = Uri.parse(
          'http://127.0.0.1:${service.port}/dlna/description.xml',
        );
        final desc = (await tester.runAsync(() async {
          final http = HttpClient();
          final req = await http.getUrl(location);
          final res = await req.close();
          final body = await res.transform(utf8.decoder).join();
          http.close();
          return body;
        }))!;
        final client = DlnaRendererClient(
          parseDeviceDescription(desc, location),
        );
        addTearDown(() async {
          client.close();
          await service.stop();
        });

        final engine = _FakeEngine();
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => DlnaPlayerPage(
                        media: DlnaMedia(
                          uri: Uri.parse('http://192.168.1.20:8080/ep1.mp4'),
                          metadata: '',
                        ),
                        engine: engine,
                        extras: _testExtras(),
                      ),
                    ),
                  ),
                  child: const Text('入口'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('入口'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        engine.emit(
          EngineState.playing,
          position: const Duration(seconds: 59),
          duration: const Duration(minutes: 1),
        );
        await tester.pump();
        engine.emit(
          EngineState.ended,
          position: const Duration(minutes: 1),
          duration: const Duration(minutes: 1),
        );
        await tester.pump();

        // Cast the next episode after 1 second, before the 2-second close fires.
        await tester.pump(const Duration(seconds: 1));
        final ep2 = Uri.parse('http://192.168.1.20:8080/ep2.mp4');
        await tester.runAsync(
          () => client.setUri(
            ep2,
            didlVideo(
              id: '2',
              title: '第二集',
              uri: ep2,
              mimeType: 'video/mp4',
              duration: const Duration(minutes: 1),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        engine.emit(
          EngineState.playing,
          position: Duration.zero,
          duration: const Duration(minutes: 1),
        );
        await tester.pump(const Duration(seconds: 3));

        expect(engine.opens, hasLength(2));
        expect(engine.opens.last.url, ep2);
        expect(find.text('第二集'), findsOneWidget);

        await tester.runAsync(client.stop);
        await tester.pumpAndSettle();
        expect(find.text('入口'), findsOneWidget);
      },
    );
  });
}

class _FakeEngine extends PlayerEngine {
  final _events = StreamController<PlayerSnapshot>.broadcast();
  final opens = <PlayerOpen>[];
  final speeds = <double>[];
  final fits = <VideoFit>[];
  final seeks = <Duration>[];
  final volumes = <double>[];
  int plays = 0;
  int pauses = 0;

  void emit(
    EngineState state, {
    Duration position = Duration.zero,
    Duration duration = const Duration(minutes: 10),
    List<PlayerTrack> audioTracks = const [],
    List<PlayerTrack> subtitleTracks = const [],
  }) {
    _events.add(
      PlayerSnapshot(
        generation: opens.last.generation,
        state: state,
        position: position,
        duration: duration,
        seekable: true,
        firstFrame: true,
        audioTracks: audioTracks,
        subtitleTracks: subtitleTracks,
      ),
    );
  }

  @override
  bool get supportsSubtitleDelay => true;

  @override
  Set<VideoFit> get supportedFits => const {
    VideoFit.contain,
    VideoFit.cover,
    VideoFit.fill,
  };

  @override
  Stream<PlayerSnapshot> get snapshots => _events.stream;

  @override
  Widget surface() => const SizedBox.expand();

  @override
  Future<Map<String, Object?>> capabilities() async => const {};

  @override
  Future<void> open(PlayerOpen request) async => opens.add(request);

  @override
  Future<void> play() async => plays++;

  @override
  Future<void> pause() async => pauses++;

  @override
  Future<bool> seek(Duration position) async {
    seeks.add(position);
    return true;
  }

  @override
  Future<void> speed(double value) async => speeds.add(value);

  @override
  Future<void> fit(VideoFit value) async => fits.add(value);

  @override
  Future<void> volume(double value) async => volumes.add(value);

  @override
  Future<void> selectAudio(String id) async {}

  @override
  Future<void> selectSubtitle(String? id) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() => _events.close();
}

class _RecordingStore implements EmbyStore {
  final savedResumePoints = <String, int>{};

  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async =>
      savedResumePoints[itemId];

  @override
  Future<void> saveResumePoint(
    EmbyAccount account,
    String itemId,
    int positionTicks,
  ) async {
    savedResumePoints[itemId] = positionTicks;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _SilentWebClient implements WebClient {
  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async => WebResponse(statusCode: 404, url: url, body: Uint8List(0));
}
