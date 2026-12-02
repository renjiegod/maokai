import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/danmaku/danmaku_settings.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/anime4k.dart';
import 'package:maokai/playback/anime4k_mpv.dart';
import 'package:maokai/playback/anime4k_view.dart';
import 'package:maokai/playback/engine_factory.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/player_extras.dart';
import 'package:maokai/playback/player_page.dart';
import 'package:maokai/subtitles/subtitle_library.dart';
import 'package:maokai/subtitles/subtitle_settings.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:material_ui/material_ui.dart';

const _a = Anime4kPreset(Anime4kMode.a);
const _b = Anime4kPreset(Anime4kMode.b);

void main() {
  group('presets', () {
    test('run the shaders upstream lists for each mode and quality', () {
      // Anime4K v4 GLSL instructions, "Optimized shaders for lower-end GPU"
      // and "for higher-end GPU", modes A, B and C.
      const fast = {
        Anime4kMode.a: [
          'Clamp_Highlights',
          'Restore_CNN_M',
          'Upscale_CNN_x2_M',
          'AutoDownscalePre_x2',
          'AutoDownscalePre_x4',
          'Upscale_CNN_x2_S',
        ],
        Anime4kMode.b: [
          'Clamp_Highlights',
          'Restore_CNN_Soft_M',
          'Upscale_CNN_x2_M',
          'AutoDownscalePre_x2',
          'AutoDownscalePre_x4',
          'Upscale_CNN_x2_S',
        ],
        Anime4kMode.c: [
          'Clamp_Highlights',
          'Upscale_Denoise_CNN_x2_M',
          'AutoDownscalePre_x2',
          'AutoDownscalePre_x4',
          'Upscale_CNN_x2_S',
        ],
      };
      const high = {
        Anime4kMode.a: [
          'Clamp_Highlights',
          'Restore_CNN_VL',
          'Upscale_CNN_x2_VL',
          'AutoDownscalePre_x2',
          'AutoDownscalePre_x4',
          'Upscale_CNN_x2_M',
        ],
        Anime4kMode.b: [
          'Clamp_Highlights',
          'Restore_CNN_Soft_VL',
          'Upscale_CNN_x2_VL',
          'AutoDownscalePre_x2',
          'AutoDownscalePre_x4',
          'Upscale_CNN_x2_M',
        ],
        Anime4kMode.c: [
          'Clamp_Highlights',
          'Upscale_Denoise_CNN_x2_VL',
          'AutoDownscalePre_x2',
          'AutoDownscalePre_x4',
          'Upscale_CNN_x2_M',
        ],
      };
      for (final (quality, lists) in [
        (Anime4kQuality.fast, fast),
        (Anime4kQuality.high, high),
      ]) {
        for (final MapEntry(key: mode, value: names) in lists.entries) {
          expect(Anime4kPreset(mode, quality).shaders, [
            for (final name in names) 'Anime4K_$name.glsl',
          ], reason: '$mode $quality');
        }
      }
    });

    test('the app bundles exactly their shaders and the license', () {
      final needed = {
        for (final mode in Anime4kMode.values)
          for (final quality in Anime4kQuality.values)
            ...Anime4kPreset(mode, quality).shaders,
      };
      final bundled = {
        for (final file in Directory('assets/anime4k').listSync())
          file.uri.pathSegments.last,
      };
      expect(bundled, {...needed, 'LICENSE'});
      expect(
        File('assets/anime4k/LICENSE').readAsStringSync(),
        allOf(contains('MIT License'), contains('bloc97')),
      );
      expect(
        File('pubspec.yaml').readAsStringSync(),
        contains('- assets/anime4k/'),
      );
    });
  });

  group('settings', () {
    test('are off, mode A and fast by default and survive bad values', () {
      const defaults = Anime4kSettings();
      expect(defaults.enabled, isFalse);
      expect(defaults.preset, _a);
      expect(defaults.preset.quality, Anime4kQuality.fast);
      final parsed = Anime4kSettings.fromJson({
        'enabled': 'yes',
        'mode': 'z',
        'quality': 7,
      });
      expect(parsed.enabled, isFalse);
      expect(parsed.preset, _a);
      final round = Anime4kSettings.fromJson(
        jsonDecode(
          jsonEncode(
            const Anime4kSettings(
              enabled: true,
              mode: Anime4kMode.c,
              quality: Anime4kQuality.high,
            ).toJson(),
          ),
        ) as Map<String, Object?>,
      );
      expect(round.enabled, isTrue);
      expect(
        round.preset,
        const Anime4kPreset(Anime4kMode.c, Anime4kQuality.high),
      );
    });

    test('the store keeps them', () async {
      final preferences = MemoryPreferenceStore();
      final store = Anime4kStore(preferences);
      await store.load();
      await store.update(
        store.settings.copyWith(enabled: true, mode: Anime4kMode.b),
      );
      final again = Anime4kStore(preferences);
      await again.load();
      expect(again.settings.enabled, isTrue);
      expect(again.settings.preset, _b);
      preferences.values['anime4k.settings'] = '{broken';
      final broken = Anime4kStore(preferences);
      await broken.load();
      expect(broken.settings.enabled, isFalse);
    });
  });

  group('mpv', () {
    late Directory support;
    setUp(() => support = Directory.systemTemp.createTempSync('anime4k'));
    tearDown(() => support.deleteSync(recursive: true));

    test('shaders are cleared, then appended one path at a time', () {
      expect(glslShaderCommands(const []), [
        ['change-list', 'glsl-shaders', 'clr', ''],
      ]);
      expect(glslShaderCommands([r'C:\a;b\x.glsl', '/c:d/y.glsl']), [
        ['change-list', 'glsl-shaders', 'clr', ''],
        ['change-list', 'glsl-shaders', 'append', r'C:\a;b\x.glsl'],
        ['change-list', 'glsl-shaders', 'append', '/c:d/y.glsl'],
      ]);
    });

    test('Android decodes into copies while shaders run', () {
      const normal = 'mediacodec,mediacodec-copy';
      String hwdec(String normal, bool on) =>
          anime4kHwdec(normal, on: on, shaderHwdec: 'mediacodec-copy');
      expect(hwdec(normal, true), 'mediacodec-copy');
      expect(hwdec(normal, false), normal);
      // Emulators decode in software, which shaders can already use.
      expect(hwdec('no', true), 'no');
    });

    test('syncing runs the wanted preset and restores the decoder', () async {
      final bundle = _Bundle();
      final files = Anime4kShaderFiles(
        bundle: bundle,
        directory: () async => support,
      );
      final mpv = _Mpv({'hwdec': 'mediacodec,mediacodec-copy'});
      final state = Anime4kShaderState(
        shaderHwdec: 'mediacodec-copy',
        files: files,
      );
      final folder = '${support.path}/anime4k-$anime4kVersion';

      await state.sync(mpv);
      expect(mpv.calls, isEmpty);

      state.wanted = _a;
      await state.sync(mpv);
      expect(mpv.calls, [
        'change-list glsl-shaders clr ',
        for (final name in _a.shaders)
          'change-list glsl-shaders append $folder/$name',
        'get hwdec',
        'set hwdec mediacodec-copy',
      ]);
      for (final name in _a.shaders) {
        expect(File('$folder/$name').readAsStringSync(), 'shader $name');
      }
      expect(state.applied, _a);

      mpv.calls.clear();
      await state.sync(mpv);
      expect(mpv.calls, isEmpty);

      state.wanted = _b;
      await state.sync(mpv);
      expect(mpv.calls, [
        'change-list glsl-shaders clr ',
        for (final name in _b.shaders)
          'change-list glsl-shaders append $folder/$name',
      ]);
      // Each file is copied once per app run.
      expect(bundle.loads.where((key) => key.contains('Clamp')), hasLength(1));

      mpv.calls.clear();
      state.wanted = null;
      await state.sync(mpv);
      expect(mpv.calls, [
        'change-list glsl-shaders clr ',
        'set hwdec mediacodec,mediacodec-copy',
      ]);
    });

    test('desktops and software decoding keep their decoder', () async {
      for (final (shaderHwdec, normal) in [
        (null, 'auto'),
        ('mediacodec-copy', 'no'),
      ]) {
        final mpv = _Mpv({'hwdec': normal});
        final state = Anime4kShaderState(
          shaderHwdec: shaderHwdec,
          files: Anime4kShaderFiles(
            bundle: _Bundle(),
            directory: () async => support,
          ),
        )..wanted = _a;
        await state.sync(mpv);
        state.wanted = null;
        await state.sync(mpv);
        expect(mpv.calls.where((call) => call.startsWith('set ')), isEmpty);
      }
    });

    test('shaders that cannot be copied leave mpv as it was and are '
        'tried again', () async {
      final bundle = _Bundle()..fail = true;
      final mpv = _Mpv({'hwdec': 'auto'});
      final state = Anime4kShaderState(
        files: Anime4kShaderFiles(
          bundle: bundle,
          directory: () async => support,
        ),
      )..wanted = _a;
      await expectLater(state.sync(mpv), throwsA(isA<FlutterError>()));
      expect(mpv.calls, isEmpty);
      expect(state.applied, isNull);

      bundle.fail = false;
      await state.sync(mpv);
      expect(state.applied, _a);
      expect(mpv.calls, hasLength(1 + _a.shaders.length));
    });

    test('the video is drawn at the size it is shown at, within limits', () {
      Size? size(
        Size video,
        Size viewport, [
        VideoFit fit = VideoFit.contain,
      ]) => anime4kOutputSize(video: video, viewport: viewport, fit: fit);
      const hd = Size(1280, 720), fullHd = Size(1920, 1080);

      // 720p on a 1080p screen and fullscreen on a Mac.
      expect(size(hd, fullHd), fullHd);
      expect(size(fullHd, const Size(3024, 1964)), const Size(3024, 1701));
      // Shown at about its own size: Anime4K does not upscale.
      expect(size(fullHd, fullHd), isNull);
      expect(size(fullHd, const Size(2200, 1238)), isNull);
      expect(size(const Size(3840, 2160), const Size(5120, 2880)), isNull);
      // A 4:3 video keeps its shape whatever the fit.
      const sd = Size(640, 480);
      expect(size(sd, fullHd), const Size(1440, 1080));
      expect(size(sd, fullHd, VideoFit.cover), const Size(1920, 1440));
      expect(size(sd, fullHd, VideoFit.fill), const Size(1920, 1440));
      expect(size(sd, fullHd, VideoFit.ratio16x9), const Size(1920, 1440));
      expect(size(hd, fullHd, VideoFit.ratio4x3), const Size(1920, 1080));
      // Never more than 4K.
      expect(
        size(const Size(854, 480), const Size(7680, 4320)),
        const Size(3841, 2159),
      );
      expect(size(hd, Size.zero), isNull);
    });
  });

  group('settings page', () {
    testWidgets('chooses the default, the mode and the quality with the '
        'remote', (tester) async {
      final store = Anime4kStore(MemoryPreferenceStore());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Anime4kSettingsEntry(store: store, needsMpv: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('关闭'), findsOneWidget);
      await tester.tap(find.text('Anime4K 超分'));
      await tester.pumpAndSettle();
      expect(find.textContaining('超分很吃 GPU'), findsOneWidget);
      expect(find.textContaining('需要 mpv 内核'), findsOneWidget);

      // The switch has focus; select turns it on.
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(store.settings.enabled, isTrue);
      // Down past 模式 A to 模式 B.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(store.settings.mode, Anime4kMode.b);

      await tester.ensureVisible(find.text('高质量'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('高质量'));
      await tester.pumpAndSettle();
      expect(store.settings.quality, Anime4kQuality.high);

      await tester.ensureVisible(find.text('Anime4K 许可证'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anime4K 许可证'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Copyright (c) 2019 bloc97'), findsOneWidget);
      // Back closes the license before the page.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.textContaining('Copyright (c) 2019 bloc97'), findsNothing);
      expect(find.text('Anime4K 许可证'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('模式 B · 高质量，需要 mpv 内核'), findsOneWidget);
    });
  });

  group('player', () {
    testWidgets('mpv starts with the saved default and the toolbar changes '
        'it for this playback only', (tester) async {
      final harness = await _Harness.pump(
        tester,
        saved: const Anime4kSettings(enabled: true, mode: Anime4kMode.b),
      );
      final mpv = harness.engines[PlayerKernel.mpv]!;
      expect(mpv.anime4kCalls, [_b]);
      expect(_toolbarButton(tester).isSelected, isTrue);

      await tester.tap(find.byTooltip('Anime4K 超分'));
      await tester.pumpAndSettle();
      expect(find.text('Anime4K 超分（仅本次播放）'), findsOneWidget);
      expect(find.textContaining('画质：快速'), findsOneWidget);
      final selected = tester.widget<ListTile>(
        find.ancestor(of: find.text('模式 B'), matching: find.byType(ListTile)),
      );
      expect(selected.selected, isTrue);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(mpv.anime4kCalls, [_b, null]);
      expect(_toolbarButton(tester).isSelected, isFalse);

      await tester.tap(find.byTooltip('Anime4K 超分'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('模式 A'));
      await tester.pumpAndSettle();
      expect(mpv.anime4kCalls, [_b, null, _a]);
      // The saved default stays.
      expect(harness.store.settings.mode, Anime4kMode.b);
    });

    testWidgets('a failing engine keeps Anime4K off and says so', (
      tester,
    ) async {
      final harness = await _Harness.pump(tester);
      final mpv = harness.engines[PlayerKernel.mpv]!
        ..anime4kError = Exception('no shaders');
      await tester.tap(find.byTooltip('Anime4K 超分'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('模式 C'));
      await tester.pumpAndSettle();
      expect(find.text('无法切换 Anime4K 超分。'), findsOneWidget);
      expect(_toolbarButton(tester).isSelected, isFalse);
      expect(mpv.anime4kCalls, [const Anime4kPreset(Anime4kMode.c)]);
    });

    testWidgets('ExoPlayer needs mpv and can switch to it', (tester) async {
      final harness = await _Harness.pump(
        tester,
        kernel: PlayerKernel.exoplayer,
        saved: const Anime4kSettings(enabled: true),
      );
      final exo = harness.engines[PlayerKernel.exoplayer]!;
      expect(exo.anime4kCalls, isEmpty);

      await tester.tap(find.byTooltip('Anime4K 超分'));
      await tester.pumpAndSettle();
      expect(find.textContaining('需要 mpv 内核'), findsOneWidget);
      // Back closes the notice first.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.textContaining('需要 mpv 内核'), findsNothing);
      expect(find.byType(PlayerPage), findsOneWidget);

      await tester.tap(find.byTooltip('Anime4K 超分'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('切换到 mpv'));
      for (var frame = 0; frame < 6; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
      expect(page.kernel, PlayerKernel.mpv);
      expect(page.startPosition, const Duration(minutes: 7));
      // The mpv player starts with the saved default.
      expect(harness.engines[PlayerKernel.mpv]!.anime4kCalls, [_a]);
      expect(harness.app.playerKernel, PlayerKernel.exoplayer);
    });

    testWidgets('desktop engines without Anime4K only explain', (tester) async {
      await _Harness.pump(tester, android: false, supported: false);
      await tester.tap(find.byTooltip('Anime4K 超分'));
      await tester.pumpAndSettle();
      expect(find.text('需要 mpv 内核。'), findsOneWidget);
      expect(find.text('切换到 mpv'), findsNothing);
      await tester.tap(find.text('知道了'));
      await tester.pumpAndSettle();
      expect(find.text('需要 mpv 内核。'), findsNothing);
    });
  });
}

IconButton _toolbarButton(WidgetTester tester) => tester.widget<IconButton>(
  find.ancestor(
    of: find.byTooltip('Anime4K 超分'),
    matching: find.byType(IconButton),
  ),
);

class _Bundle extends CachingAssetBundle {
  final loads = <String>[];
  bool fail = false;

  @override
  Future<ByteData> load(String key) async {
    loads.add(key);
    if (fail) throw FlutterError('Unable to load asset: $key');
    final name = key.split('/').last;
    return ByteData.sublistView(utf8.encode('shader $name'));
  }
}

class _Mpv implements Anime4kMpv {
  _Mpv(this.properties);

  final Map<String, String> properties;
  final calls = <String>[];

  @override
  Future<void> command(List<String> arguments) async =>
      calls.add(arguments.join(' '));

  @override
  Future<String> getProperty(String name) async {
    calls.add('get $name');
    return properties[name] ?? '';
  }

  @override
  Future<void> setProperty(String name, String value) async {
    calls.add('set $name $value');
    properties[name] = value;
  }
}

final _account = EmbyAccount(
  serverId: 'test-server',
  userId: 'user',
  serverName: 'Emby Test',
  userName: 'Viewer',
  token: 'test-only-token',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
  deviceId: 'test-device',
);

EmbyItem _episode(int number) => EmbyItem(
  id: 'episode-$number',
  name: '第$number集',
  type: 'Episode',
  seasonNumber: 1,
  episodeNumber: number,
  runtimeTicks: 24 * 600000000,
);

class _Harness {
  _Harness(this.app, this.store, this.engines);

  final AppController app;
  final Anime4kStore store;
  final Map<PlayerKernel?, _Engine> engines;

  /// Opens episode 2 and lets it reach 7 minutes, paused. On Android the
  /// mpv engine runs Anime4K; elsewhere [supported] says whether it does.
  static Future<_Harness> pump(
    WidgetTester tester, {
    bool android = true,
    bool supported = true,
    PlayerKernel kernel = PlayerKernel.mpv,
    Anime4kSettings saved = const Anime4kSettings(),
  }) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final preferences = MemoryPreferenceStore()
      ..values['anime4k.settings'] = jsonEncode(saved.toJson());
    final store = Anime4kStore(preferences);
    final engines = <PlayerKernel?, _Engine>{};
    final factory = PlayerEngines(
      android: android,
      build: (kernel) => engines[kernel] = _Engine(
        android ? kernel == PlayerKernel.mpv : supported,
      ),
    );
    final app = AppController(EmbyApi(transport: _Transport()), _Store())
      ..account = _account
      ..accounts = [_account];
    addTearDown(app.dispose);
    final item = _episode(2);
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerPage(
          controller: app,
          account: _account,
          item: item,
          queue: [_episode(1), item, _episode(3)],
          autoplay: false,
          originalOnly: true,
          resume: false,
          kernel: kernel,
          engines: factory,
          extras: PlayerExtras(
            danmaku: DanmakuStore(
              preferences: MemoryPreferenceStore(),
              secrets: MemorySecretStore(),
            ),
            subtitleSettings: OnlineSubtitleSettingsStore(
              MemoryPreferenceStore(),
            ),
            library: OnlineSubtitleLibrary(
              root: () => Completer<Directory>().future,
            ),
            autoDelay: Duration.zero,
            anime4k: store,
          ),
        ),
      ),
    );
    await tester.pump();
    final engine = engines.values.single;
    engine.events.add(
      PlayerSnapshot(
        generation: engine.opens.single.generation,
        state: EngineState.paused,
        position: const Duration(minutes: 7),
        duration: const Duration(minutes: 24),
        seekable: true,
        firstFrame: true,
      ),
    );
    await tester.pumpAndSettle();
    return _Harness(app, store, engines);
  }
}

class _Engine extends PlayerEngine {
  _Engine(this.supportsAnime4k);

  @override
  final bool supportsAnime4k;
  final anime4kCalls = <Anime4kPreset?>[];
  Object? anime4kError;
  final events = StreamController<PlayerSnapshot>.broadcast();
  final opens = <PlayerOpen>[];

  @override
  Future<void> anime4k(Anime4kPreset? preset) async {
    anime4kCalls.add(preset);
    if (anime4kError case final Object error) throw error;
  }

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
  Future<void> selectSubtitle(String? id) async {}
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
  Future<List<EmbyAccount>> accounts() async => const [];

  @override
  Future<EmbyAccount?> activeAccount() async => null;

  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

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
