import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/diagnostic_reports.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/decoder_recovery.dart';
import 'package:maokai/playback/desktop_player.dart';
import 'package:maokai/playback/engine_factory.dart';
import 'package:maokai/playback/mpv_player.dart';
import 'package:maokai/playback/playback_controller.dart';
import 'package:maokai/playback/playback_plan.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/player_page.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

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

AppDiagnostic failure(String code, [Map<String, Object?> context = const {}]) =>
    DiagnosticLog.shared.record(
      operation: '播放媒体',
      code: code,
      message: '播放失败。',
      context: context,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('kernel choice', () {
    test(
      'the saved kernel persists and other playback settings keep it',
      () async {
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        final app = AppController(EmbyApi(transport: _Transport()), _Store());
        addTearDown(app.dispose);
        await app.load();
        expect(app.startupError, isNull);
        expect(app.playerKernel, PlayerKernel.exoplayer);

        await app.updatePlayerKernel(PlayerKernel.mpv);
        await app.updatePlayback(const PlaybackPreferences(originalOnly: true));
        final restarted = AppController(
          EmbyApi(transport: _Transport()),
          _Store(),
        );
        addTearDown(restarted.dispose);
        await restarted.load();
        expect(restarted.playerKernel, PlayerKernel.mpv);
        expect(restarted.playback.originalOnly, isTrue);
        expect(PlayerKernel.parse('vlc'), PlayerKernel.exoplayer);
        expect(PlayerKernel.parse(null), PlayerKernel.exoplayer);
      },
    );

    test('players use the handed-over kernel, else the saved one, and '
        'desktop has no choice', () {
      const android = PlayerEngines(android: true);
      expect(android.kernelFor(null, PlayerKernel.mpv), PlayerKernel.mpv);
      expect(
        android.kernelFor(PlayerKernel.exoplayer, PlayerKernel.mpv),
        PlayerKernel.exoplayer,
      );
      expect(
        const PlayerEngines(android: false)
            .kernelFor(PlayerKernel.mpv, PlayerKernel.mpv),
        isNull,
      );
      final built = <PlayerKernel?>[];
      final engine = _Engine();
      final engines = PlayerEngines(
        android: true,
        build: (kernel) {
          built.add(kernel);
          return engine;
        },
      );
      expect(engines.create(PlayerKernel.mpv), same(engine));
      expect(built, [PlayerKernel.mpv]);
    });

    test('only ExoPlayer failures on the media itself offer mpv', () {
      const android = PlayerEngines(android: true);
      PlayerKernel? retry(AppDiagnostic? failure, [PlayerKernel? kernel]) =>
          android.retryKernel(kernel ?? PlayerKernel.exoplayer, failure);

      expect(
        retry(failure('decode', {'stage': 'engine_event'})),
        PlayerKernel.mpv,
      );
      expect(retry(failure('unsupported_format')), PlayerKernel.mpv);
      expect(
        retry(
          failure('playback', {
            'stage': 'engine_event',
            'engineCode': 'ERROR_CODE_PARSING_CONTAINER_MALFORMED',
          }),
        ),
        PlayerKernel.mpv,
      );
      expect(
        retry(failure('PlatformException', {'stage': 'open_engine'})),
        PlayerKernel.mpv,
      );
      expect(
        retry(
          failure('playback_stalled', {
            'stage': 'engine_event',
            'engineCode': 'ERROR_CODE_TIMEOUT',
            'reason': 'stuck_playing_no_progress',
          }),
        ),
        PlayerKernel.mpv,
      );
      expect(
        android.canRetryMpvSoftware(
          PlayerKernel.exoplayer,
          failure('playback_stalled', {
            'stage': 'engine_event',
            'engineCode': 'ERROR_CODE_TIMEOUT',
            'reason': 'stuck_playing_no_progress',
          }),
        ),
        isTrue,
      );
      for (final other in [
        failure('network_timeout', {
          'stage': 'engine_event',
          'engineCode': 'ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT',
        }),
        failure('playback_stalled', {
          'stage': 'engine_event',
          'engineCode': 'ERROR_CODE_TIMEOUT',
          'reason': 'stuck_buffering_no_progress',
        }),
        failure('http_404', {'stage': 'engine_event'}),
        failure('startup_timeout', {'stage': 'first_frame'}),
        failure('server', {'stage': 'playback_info'}),
      ]) {
        expect(retry(other), isNull, reason: other.code);
      }
      expect(retry(failure('decode'), PlayerKernel.mpv), isNull);
      expect(
        retry(failure('engine_unresponsive'), PlayerKernel.mpv),
        PlayerKernel.exoplayer,
      );
      expect(retry(null), isNull);
      expect(
        const PlayerEngines(android: false)
            .retryKernel(PlayerKernel.exoplayer, failure('decode')),
        isNull,
      );
    });
  });

  group('mpv engine', () {
    test('reports the formats mpv decodes in software and its subtitles', () {
      const device = {
        'isTelevision': true,
        'supportsPip': true,
        'hasHevc': false,
        'hasHevcMain10': false,
        'hasAv1': false,
        'hasAc3': false,
        'hasDts': false,
        'maxWidth': 1920,
        'maxHeight': 1080,
      };
      final caps = mpvCapabilities(device, libass: true);
      for (final key in [
        'hasH264',
        'hasHevc',
        'hasHevcMain10',
        'hasAv1',
        'hasAc3',
        'hasEac3',
        'hasDts',
        'hasTrueHd',
        'ass',
        'pgs',
      ]) {
        expect(caps[key], isTrue, reason: key);
      }
      expect(caps['supportsPip'], isFalse);
      expect(caps['isTelevision'], isTrue);
      expect(caps['maxWidth'], 1920);

      final profile = deviceProfile(caps);
      final direct = (profile['DirectPlayProfiles'] as List).single as Map;
      expect(
        (direct['VideoCodec'] as String).split(','),
        containsAll(['h264', 'hevc', 'av1']),
      );
      expect(
        (direct['AudioCodec'] as String).split(','),
        containsAll(['ac3', 'eac3', 'dts', 'truehd']),
      );
      final codecs = (profile['CodecProfiles'] as List).cast<Map>();
      expect(codecs.where((codec) => codec['Codec'] == 'hevc'), isEmpty);
      final subtitles = (profile['SubtitleProfiles'] as List).cast<Map>();
      expect(
        subtitles,
        contains(equals({'Format': 'ass', 'Method': 'External'})),
      );
      expect(subtitles, contains(equals({'Format': 'pgs', 'Method': 'Embed'})));

      final textOnly = mpvCapabilities(device, libass: false);
      expect(textOnly['ass'], isTrue);
      expect(textOnly['pgs'], isFalse);
    });

    test(
      'uses MediaCodec on devices and software decoding on emulators',
      () async {
        const channel = MethodChannel('maokai/player');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var emulator = false;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'capabilities');
          return {
            'isEmulator': emulator,
            'supportsPip': true,
            'maxWidth': 3840,
          };
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        final setup = androidMpvSetup();
        final recoverable = setup.recoverableErrors!;
        expect(recoverable.hasMatch('Could not open codec.'), isTrue);
        expect(
          recoverable.hasMatch(
            'Error while decoding frame (hardware decoding)!',
          ),
          isTrue,
        );
        expect(
          recoverable.hasMatch(
            "Failed to initialize a decoder for codec 'hevc'.",
          ),
          isFalse,
        );
        expect(setup.player.libass, isFalse);
        // mpv falls back to no picture instead of refusing a title when it
        // cannot draw, e.g. in the emulator.
        expect(setup.video.vo, 'gpu,null');
        expect(setup.video.hwdec, isNull);
        expect(await setup.properties(), {
          'ao': 'audiotrack,opensles',
          'hwdec': 'mediacodec,mediacodec-copy',
          'cache': 'yes',
          'demuxer-max-bytes': '64MiB',
          'demuxer-max-back-bytes': '16MiB',
        });
        emulator = true;
        expect((await setup.properties())['hwdec'], 'no');
        final caps = await setup.capabilities();
        expect(caps['supportsPip'], isFalse);
        expect(caps['maxWidth'], 3840);
        expect(caps['pgs'], isFalse);

        final styled = androidMpvSetup(
          subtitleFont: const SubtitleFont('/system/fonts/A.ttc', 'A'),
        );
        expect(styled.player.libass, isTrue);
        expect((await styled.capabilities())['pgs'], isTrue);

        emulator = false;
        final software = androidMpvSetup(decoding: MpvDecoding.software);
        expect(software.video.hwdec, 'no');
        expect((await software.properties())['hwdec'], 'no');
        expect(software.shaderHwdec, isNull);
        final copy = androidMpvSetup(decoding: MpvDecoding.compatible);
        expect(copy.video.hwdec, 'mediacodec-copy');
        expect(await copy.properties(), {
          'ao': 'audiotrack,opensles',
          'hwdec': 'mediacodec-copy',
          'vd-lavc-software-fallback': 'no',
          'cache': 'yes',
          'demuxer-max-bytes': '64MiB',
          'demuxer-max-back-bytes': '16MiB',
        });
      },
    );

    test(
      'a timed-out mpv stop explains why the next open is blocked',
      () async {
        final directory = await Directory.systemTemp.createTemp('mpv-timeout-');
        addTearDown(() => directory.delete(recursive: true));
        final log = DiagnosticLog(supportDirectory: () async => directory);
        final watchdog = MediaKitWatchdog(log: log);
        final diagnosticId = DiagnosticLog.newId();
        final retryId = DiagnosticLog.newId();
        final slow = Completer<void>();
        final unresponsive = isA<EngineUnresponsive>().having(
          (failure) => failure.message,
          'message',
          'mpv stalled',
        );
        await expectLater(
          watchdog.cleanup(
            'stop',
            () => slow.future,
            limit: Duration.zero,
            message: 'mpv stalled',
            diagnosticId: diagnosticId,
            generation: 1,
          ),
          throwsA(
            unresponsive
                .having(
                  (failure) => failure.diagnosticId,
                  'diagnostic ID',
                  diagnosticId,
                )
                .having((failure) => failure.diagnosticContext, 'context', {
                  'nativeStage': 'stop',
                  'nativeCode': 'mpv_command_timeout',
                }),
          ),
        );
        expect(watchdog.stuck, isTrue);
        await expectLater(
          watchdog.run(
            'configure',
            () async => fail('the stalled backend ran another command'),
            limit: Duration.zero,
            message: 'mpv stalled',
            diagnosticId: retryId,
          ),
          throwsA(
            unresponsive
                .having(
                  (failure) => failure.diagnosticId,
                  'diagnostic ID',
                  retryId,
                )
                .having((failure) => failure.diagnosticContext, 'context', {
                  'nativeStage': 'configure',
                  'nativeCode': 'mpv_command_blocked',
                  'nativeCause': 'stop',
                }),
          ),
        );
        slow.complete();
        await slow.future;
        expect(watchdog.stuck, isFalse);
        expect(
          await watchdog.run(
            'open',
            () async => 42,
            limit: Duration.zero,
            message: 'mpv stalled',
          ),
          42,
        );
        final localRecords = await log.recent(
          since: DateTime.fromMillisecondsSinceEpoch(0),
          limit: 10,
        );
        final reports = localRecords.map(diagnosticPayload).nonNulls.toList();
        expect(reports.map((report) => report['code']), [
          'mpv_command_timeout',
          'mpv_command_returned',
        ]);
        for (final report in reports) {
          expect(report['diagnosticId'], diagnosticId);
          expect(report['context'], {
            'nativeStage': 'stop',
            'generation': 1,
            'elapsedMs': isNonNegative,
          });
        }
      },
    );

    test('all overdue commands must settle, including failures', () async {
      final watchdog = MediaKitWatchdog();
      final first = Completer<void>();
      final second = Completer<void>();
      await Future.wait([
        for (final pending in [first, second])
          expectLater(
            watchdog.run(
              'seek',
              () => pending.future,
              limit: Duration.zero,
              message: 'mpv stalled',
            ),
            throwsA(isA<EngineUnresponsive>()),
          ),
      ]);

      first.completeError(StateError('native command failed'));
      await expectLater(first.future, throwsStateError);
      expect(watchdog.stuck, isTrue);

      second.completeError(StateError('queued command failed'));
      await expectLater(second.future, throwsStateError);
      expect(watchdog.stuck, isFalse);
    });

    test(
      'stop and dispose still queue while a native command is stuck',
      () async {
        final watchdog = MediaKitWatchdog();
        final blocked = Completer<void>();
        await expectLater(
          watchdog.run(
            'open',
            () => blocked.future,
            limit: Duration.zero,
            message: 'mpv stalled',
          ),
          throwsA(isA<EngineUnresponsive>()),
        );

        final queued = <String>[];
        final executed = <String>[];
        var tail = blocked.future;
        Future<void> enqueue(String name) {
          queued.add(name);
          final command = tail.then((_) {
            executed.add(name);
            if (name == 'stop') throw StateError('stop failed');
          });
          tail = command.catchError((Object _) {});
          return command;
        }

        for (final name in ['stop', 'dispose']) {
          await watchdog.cleanup(
            name,
            () => enqueue(name),
            limit: Duration.zero,
            message: 'mpv stalled',
          );
        }
        expect(queued, ['stop', 'dispose']);
        expect(executed, isEmpty);

        blocked.complete();
        await tail;
        expect(executed, ['stop', 'dispose']);
        expect(watchdog.stuck, isFalse);
      },
    );
  });

  group('subtitle font', () {
    late Directory temporary;
    setUp(() async {
      temporary = await Directory.systemTemp.createTemp('maokai-fonts-');
    });
    tearDown(() => temporary.delete(recursive: true));

    test('libass gets the system font Android uses for Simplified Chinese', () {
      final system = Directory('${temporary.path}/system');
      Directory('${system.path}/etc').createSync(recursive: true);
      Directory('${system.path}/fonts').createSync();
      const config = '''
<familyset version="23">
  <family name="sans-serif"><font weight="400" style="normal">Roboto.ttf</font></family>
  <family lang="zh-Hans">
    <font weight="400" style="normal" index="1" postScriptName="TestCJKjp">TestCJK.ttc
      <axis tag="wght" stylevalue="400"/>
    </font>
    <font weight="400" style="normal" index="1" fallbackFor="serif">TestSerifCJK.ttc</font>
  </family>
  <family lang="zh-Hant zh-Bopo"><font weight="400" style="normal" index="2">TestCJK.ttc</font></family>
</familyset>
''';
      File('${system.path}/etc/fonts.xml').writeAsStringSync(config);
      expect(simplifiedChineseFonts(config), [('TestCJK.ttc', 1)]);
      final collection = File('${system.path}/fonts/TestCJK.ttc')
        ..writeAsBytesSync(
          _font([
            [(0x409, 'Test Sans JP')],
            [(0x804, '测试黑体'), (0x409, 'Test Sans SC')],
            [(0x404, '測試黑體')],
          ], collection: true),
        );
      expect(fontFamily(collection, index: 2), '測試黑體');
      expect(fontFamily(collection, index: 3), isNull);

      final font = SubtitleFont.find(system: system.path);
      expect(font?.path, collection.path);
      expect(font?.family, 'Test Sans SC');

      // Without a usable config, the usual system font names still work.
      File('${system.path}/etc/fonts.xml').writeAsStringSync('<broken');
      collection.deleteSync();
      final fallback = File('${system.path}/fonts/DroidSansFallback.ttf')
        ..writeAsBytesSync(
          _font([
            [(0x409, 'Droid Sans Fallback')],
          ]),
        );
      expect(SubtitleFont.find(system: system.path)?.path, fallback.path);
      fallback.deleteSync();
      expect(SubtitleFont.find(system: system.path), isNull);
    });

    test('the mpv fonts directory holds only a link to the font', () async {
      final target = File('${temporary.path}/TestCJK.ttc')
        ..writeAsBytesSync([1, 2, 3]);
      final fonts = Directory('${temporary.path}/mpv-fonts')..createSync();
      File('${fonts.path}/old.ttf').writeAsBytesSync([0]);
      Link('${fonts.path}/TestCJK.ttc').createSync('${temporary.path}/gone');
      final font = SubtitleFont(target.path, 'Test Sans SC');

      for (var run = 0; run < 2; run++) {
        await font.linkInto(fonts);
        final entries = fonts.listSync(followLinks: false);
        expect(entries.map((entry) => entry.path), [
          '${fonts.path}/TestCJK.ttc',
        ]);
        expect(Link(entries.single.path).targetSync(), target.path);
      }
    });
  });

  group('automatic decoding', () {
    testWidgets('reopens within the page, then requests a lighter transcode', (
      tester,
    ) async {
      final harness = await _Harness.pump(
        tester,
        automaticDecoding: true,
        originalOnly: false,
        supportsTranscoding: true,
      );
      final initial = harness.engines[PlayerKernel.exoplayer]!;
      final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
      initial.events.add(
        PlayerSnapshot(
          generation: initial.opens.single.generation,
          state: EngineState.error,
          position: const Duration(minutes: 7),
          errorCode: 'decode',
        ),
      );
      await _handOver(tester);
      final copy = harness.engines[PlayerKernel.mpv]!;
      final stream = copy.opens.single;
      expect(stream.position, const Duration(minutes: 7));
      expect(stream.playWhenReady, isFalse);
      expect(stream.url.queryParameters['MediaSourceId'], 'source');
      expect(stream.hls, isFalse);
      expect(
        harness.transport.playbackRequests.last['EnableTranscoding'],
        isFalse,
      );
      expect(tester.widget<PlayerPage>(find.byType(PlayerPage)), same(page));
      expect(find.text('正在切换解码方式'), findsOneWidget);

      // A compatibility attempt that actually ends up in software should
      // advance to the transcode, even if it managed to return a first frame.
      copy.events.add(
        PlayerSnapshot(
          generation: stream.generation,
          state: EngineState.paused,
          position: stream.position,
          firstFrame: true,
          hardwareDecoder: 'no',
        ),
      );
      await _handOver(tester);
      final transcoding = harness.engines[PlayerKernel.exoplayer]!;
      expect(transcoding, isNot(same(initial)));
      expect(transcoding.opens.single.position, stream.position);
      expect(transcoding.opens.single.playWhenReady, isFalse);
      expect(transcoding.opens.single.hls, isTrue);
      final request = harness.transport.playbackRequests.last;
      expect(request['EnableDirectPlay'], isFalse);
      expect(request['EnableTranscoding'], isTrue);
      expect(request['MaxStreamingBitrate'], 8000000);
      final profile = request['DeviceProfile'] as Map<String, Object?>;
      final profiles = profile['TranscodingProfiles'] as List<Object?>;
      final video = profiles.single as Map<String, Object?>;
      expect(video['MaxWidth'], 1920);
      expect(video['MaxHeight'], 1080);

      transcoding.events.add(
        PlayerSnapshot(
          generation: transcoding.opens.single.generation,
          state: EngineState.error,
          errorCode: 'decode',
        ),
      );
      await tester.pumpAndSettle();
      expect(harness.transport.playbackRequests, hasLength(3));
      expect(find.text('用 mpv 软解重试'), findsOneWidget);
    });

    testWidgets('keeps the software retry when Emby offers no transcode', (
      tester,
    ) async {
      final harness = await _Harness.pump(
        tester,
        automaticDecoding: true,
        originalOnly: false,
      );
      final initial = harness.engines[PlayerKernel.exoplayer]!;
      initial.events.add(
        PlayerSnapshot(
          generation: initial.opens.single.generation,
          state: EngineState.error,
          position: const Duration(minutes: 7),
          errorCode: 'decode',
        ),
      );
      await _handOver(tester);
      final copy = harness.engines[PlayerKernel.mpv]!;
      copy.events.add(
        PlayerSnapshot(
          generation: copy.opens.single.generation,
          state: EngineState.error,
          errorCode: 'decode',
        ),
      );
      await tester.pumpAndSettle();
      expect(harness.transport.playbackRequests, hasLength(3));
      expect(find.text('Emby 没有返回可播放的媒体版本。'), findsOneWidget);

      await tester.tap(find.text('用 mpv 软解重试'));
      await _handOver(tester);
      final software = harness.engines[PlayerKernel.mpv]!;
      expect(software, isNot(same(copy)));
      expect(software.opens.single.position, const Duration(minutes: 7));
      expect(
        software.opens.single.url.queryParameters['MediaSourceId'],
        'source',
      );
      expect(
        harness.transport.playbackRequests.last['EnableTranscoding'],
        isFalse,
      );
    });

    testWidgets('only a playing mpv stall retries through ExoPlayer', (
      tester,
    ) async {
      final harness = await _Harness.pump(
        tester,
        automaticDecoding: true,
        savedKernel: PlayerKernel.mpv,
        originalOnly: false,
        supportsTranscoding: true,
      );
      final mpv = harness.engines[PlayerKernel.mpv]!;
      final generation = mpv.opens.single.generation;
      const at = Duration(minutes: 7);
      await tester.pump(const Duration(seconds: 20));
      expect(harness.transport.playbackRequests, hasLength(1));

      void playing(Duration position) => mpv.events.add(
        PlayerSnapshot(
          generation: generation,
          state: EngineState.playing,
          position: position,
          duration: const Duration(minutes: 24),
          firstFrame: true,
        ),
      );

      playing(at);
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      const lastPosition = Duration(minutes: 7, seconds: 10);
      playing(lastPosition);
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      playing(lastPosition);
      await tester.pump();
      expect(harness.transport.playbackRequests, hasLength(1));
      await tester.pump(const Duration(seconds: 5));
      await _handOver(tester);

      final exo = harness.engines[PlayerKernel.exoplayer]!;
      expect(exo.opens.single.position, lastPosition);
      expect(exo.opens.single.hls, isTrue);
      expect(harness.transport.playbackRequests, hasLength(2));
      expect(
        harness.transport.playbackRequests.last['EnableDirectPlay'],
        false,
      );
      expect(
        harness.transport.playbackRequests.last['MaxStreamingBitrate'],
        8000000,
      );
    });

    test('dropped frames and buffering interrupt the stability window', () {
      final tracker = StablePlayback();
      final start = DateTime.utc(2026);
      for (var second = 0; second <= 25; second++) {
        expect(
          tracker.observe(
            PlayerSnapshot(
              state: EngineState.playing,
              firstFrame: true,
              position: Duration(seconds: second),
              droppedFrames: second,
            ),
            start.add(Duration(seconds: second)),
          ),
          isFalse,
        );
      }
      expect(
        tracker.observe(
          const PlayerSnapshot(
            state: EngineState.buffering,
            firstFrame: true,
            droppedFrames: 25,
          ),
          start.add(const Duration(seconds: 26)),
        ),
        isFalse,
      );
      expect(
        tracker.observe(
          const PlayerSnapshot(
            state: EngineState.playing,
            firstFrame: true,
            position: Duration(seconds: 25),
            droppedFrames: 25,
          ),
          start.add(const Duration(seconds: 27)),
        ),
        isFalse,
      );
    });

    test(
      'recalls a stable decoder for the exact source and forgets failure',
      () async {
        final preferences = MemoryPreferenceStore();
        final transport = _Transport();
        final memory = DecoderMemory(preferences);
        var clock = DateTime.utc(2026);
        final item = episode(2);
        final initial = _Engine();
        final copy = _Engine();
        final player = PlaybackController(
          account: account,
          item: item,
          queue: [item],
          api: EmbyApi(transport: transport),
          store: _Store(),
          engine: initial,
          originalOnly: true,
          bitrate: null,
          clock: () => clock,
          decoderMemory: memory,
          createDecoder: (mode) {
            expect(mode, DecoderRecoveryMode.compatible);
            return copy;
          },
        );
        await player.begin(resume: false, sourceId: 'source');
        initial.events.add(
          PlayerSnapshot(
            generation: initial.opens.single.generation,
            state: EngineState.error,
            errorCode: 'decode',
          ),
        );
        await Future<void>.delayed(Duration.zero);
        final request = copy.opens.single;

        for (var second = 0; second <= 21; second++) {
          clock = DateTime.utc(2026).add(Duration(seconds: second));
          copy.events.add(
            PlayerSnapshot(
              generation: request.generation,
              state: EngineState.playing,
              firstFrame: true,
              position: Duration(milliseconds: second * 300),
              hardwareDecoder: 'mediacodec-copy',
              droppedFrames: 0,
            ),
          );
          await Future<void>.delayed(Duration.zero);
        }
        expect(await memory.read(account, item.id, 'source'), isNull);
        for (var second = 22; second <= 44; second++) {
          clock = DateTime.utc(2026).add(Duration(seconds: second));
          copy.events.add(
            PlayerSnapshot(
              generation: request.generation,
              state: EngineState.playing,
              firstFrame: true,
              position: Duration(milliseconds: 6300 + (second - 21) * 1000),
              hardwareDecoder: 'mediacodec-copy',
              droppedFrames: 0,
            ),
          );
          await Future<void>.delayed(Duration.zero);
        }
        expect(
          await memory.read(account, item.id, 'source'),
          DecoderRecoveryMode.compatible,
        );
        expect(await memory.read(account, item.id, 'another-version'), isNull);
        await player.close();
        player.dispose();

        final nextDefault = _Engine();
        final nextCopy = _Engine();
        final reopened = PlaybackController(
          account: account,
          item: item,
          queue: [item],
          api: EmbyApi(transport: transport),
          store: _Store(),
          engine: nextDefault,
          originalOnly: true,
          bitrate: null,
          decoderMemory: DecoderMemory(preferences),
          createDecoder: (mode) =>
              mode == DecoderRecoveryMode.compatible ? nextCopy : _Engine(),
        );
        // No explicit media-source ID: resolve it, then use the learned decoder
        // before sending an original-play request to the default engine.
        await reopened.begin(resume: false);
        await Future<void>.delayed(Duration.zero);
        expect(nextDefault.opens, isEmpty);
        expect(nextCopy.opens, hasLength(1));

        nextCopy.events.add(
          PlayerSnapshot(
            generation: nextCopy.opens.single.generation,
            state: EngineState.error,
            errorCode: 'decode',
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(await memory.read(account, item.id, 'source'), isNull);
        await reopened.close();
        reopened.dispose();
      },
    );

    test('recovers ExoPlayer playing stalls to compatible mpv without blaming buffering stalls', () async {
      final transport = _Transport();
      final item = episode(3);
      final initial = _Engine();
      final copy = _Engine();
      final player = PlaybackController(
        account: account,
        item: item,
        queue: [item],
        api: EmbyApi(transport: transport),
        store: _Store(),
        engine: initial,
        originalOnly: true,
        bitrate: null,
        createDecoder: (mode) {
          expect(mode, DecoderRecoveryMode.compatible);
          return copy;
        },
      );
      await player.begin(resume: false, sourceId: 'source');
      final gen = initial.opens.single.generation;
      initial.events.add(
        PlayerSnapshot(
          generation: gen,
          state: EngineState.playing,
          firstFrame: true,
          position: const Duration(milliseconds: 6784),
          buffered: const Duration(milliseconds: 7074),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      initial.events.add(
        PlayerSnapshot(
          generation: gen,
          state: EngineState.error,
          firstFrame: true,
          position: const Duration(milliseconds: 6784),
          buffered: const Duration(milliseconds: 6784),
          errorCode: 'playback_stalled',
          errorDetails: nativeDiagnosticDetails({
            'nativeStage': 'media3',
            'engineCode': 'ERROR_CODE_TIMEOUT',
            'engineCodeNumber': 1003,
            'reason': 'stuck_playing_no_progress',
          }),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(player.error, isNull);
      expect(copy.opens, hasLength(1));
      expect(copy.opens.single.position, const Duration(milliseconds: 6784));
      expect(player.originalMediaFailure?.code, 'playback_stalled');
      expect(
        player.originalMediaFailure?.context['reason'],
        'stuck_playing_no_progress',
      );
      await player.close();
      player.dispose();

      final bufferingEngine = _Engine();
      var decoderCalls = 0;
      final bufferingPlayer = PlaybackController(
        account: account,
        item: item,
        queue: [item],
        api: EmbyApi(transport: transport),
        store: _Store(),
        engine: bufferingEngine,
        originalOnly: true,
        bitrate: null,
        createDecoder: (_) {
          decoderCalls++;
          return _Engine();
        },
      );
      await bufferingPlayer.begin(resume: false, sourceId: 'source');
      bufferingEngine.events.add(
        PlayerSnapshot(
          generation: bufferingEngine.opens.single.generation,
          state: EngineState.error,
          errorCode: 'playback_stalled',
          errorDetails: nativeDiagnosticDetails({
            'nativeStage': 'media3',
            'engineCode': 'ERROR_CODE_TIMEOUT',
            'engineCodeNumber': 1003,
            'reason': 'stuck_buffering_no_progress',
          }),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(decoderCalls, 0);
      expect(bufferingPlayer.error?.code, 'playback_stalled');
      expect(
        bufferingPlayer.error?.context['reason'],
        'stuck_buffering_no_progress',
      );
      await bufferingPlayer.close();
      bufferingPlayer.dispose();
    });

    test('preserves stuck reason and normalizes MIME audio/video codecs in diagnostic uploads', () {
      final details = nativeDiagnosticDetails({
        'nativeStage': 'media3',
        'engineCode': 'ERROR_CODE_TIMEOUT',
        'engineCodeNumber': 1003,
        'reason': 'stuck_playing_no_progress',
      });
      expect(details['reason'], 'stuck_playing_no_progress');

      final payload = diagnosticPayload({
        'eventId': '276eb679-52f9-4b3f-b42f-b6062af709aa',
        'id': 'e963d4ba-1e5c-4765-aa67-84af28715057',
        'time': '2026-12-26T13:54:30.245Z',
        'version': '0.32.4',
        'level': 'error',
        'code': 'playback_stalled',
        'context': {
          ...details,
          'audioCodec': 'audio/eac3',
          'videoCodec': 'video/avc',
        },
      });
      expect(payload, isNotNull);
      final context = payload!['context'] as Map<String, Object?>;
      expect(context['reason'], 'stuck_playing_no_progress');
      expect(context['audioCodec'], 'audio.eac3');
      expect(context['videoCodec'], 'video.avc');
    });
  });

  group('kernel handoff', () {
    testWidgets('online audio hands TV playback to mpv at the current time', (
      tester,
    ) async {
      final harness = await _Harness.pump(tester, television: true);
      await tester.tap(find.byTooltip('音轨'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('在线音轨…'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('从当前进度切换到 mpv'));
      await _handOver(tester);
      final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
      expect(page.openAudio, isTrue);
      expect(page.kernel, PlayerKernel.mpv);
      expect(page.startPosition, const Duration(minutes: 7));
      expect(harness.app.playerKernel, PlayerKernel.exoplayer);
      final mpv = harness.engines[PlayerKernel.mpv]!;
      mpv.events.add(
        PlayerSnapshot(
          generation: mpv.opens.single.generation,
          state: EngineState.playing,
          firstFrame: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('在线音轨'), findsOneWidget);
    });

    testWidgets(
      'TV offers tunneling, external playback and audio-only FFmpeg at the same position',
      (tester) async {
        final harness = await _Harness.pump(tester, television: true);
        await tester.tap(find.byTooltip('播放内核'));
        await tester.pumpAndSettle();
        expect(find.text('ExoPlayer · 隧道播放（实验性）'), findsOneWidget);
        expect(find.text('外置播放器打开原画…'), findsOneWidget);
        await tester.tap(find.text('ExoPlayer · FFmpeg 音频软解'));
        await _handOver(tester);
        final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
        expect(page.kernel, PlayerKernel.exoplayer);
        expect(page.exoMode, ExoMode.ffmpeg);
        expect(page.startPosition, const Duration(minutes: 7));
        expect(harness.app.playerKernel, PlayerKernel.exoplayer);
      },
    );

    testWidgets(
      'audio retry after a failed transcode reopens the original stream',
      (tester) async {
        final harness = await _Harness.pump(tester, originalOnly: false);
        final engine = harness.engines[PlayerKernel.exoplayer]!;
        engine.events.add(
          PlayerSnapshot(
            generation: engine.opens.single.generation,
            state: EngineState.error,
            errorCode: 'decode',
            errorDetails: const {
              'component': 'audio',
              'engineCodeNumber': 4003,
            },
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('外置播放器打开原画…'), findsOneWidget);
        await tester.tap(find.text('用 FFmpeg 音频软解重试'));
        await _handOver(tester);
        final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
        expect(page.exoMode, ExoMode.ffmpeg);
        expect(
          harness.transport.playbackRequests.last['EnableTranscoding'],
          isFalse,
        );
        expect(
          harness.transport.playbackRequests.last,
          isNot(contains('MaxStreamingBitrate')),
        );
      },
    );

    testWidgets('switching the kernel reopens the title on mpv where it '
        'was, keeping the queue and options but not the default', (
      tester,
    ) async {
      final harness = await _Harness.pump(tester);
      final exo = harness.engines[PlayerKernel.exoplayer]!;
      expect(find.byTooltip('播放内核'), findsOneWidget);

      await tester.tap(find.byTooltip('播放内核'));
      await tester.pumpAndSettle();
      expect(find.text('播放内核（仅本次播放）'), findsOneWidget);
      await tester.tap(find.text('mpv'));
      await _handOver(tester);

      final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
      expect(page.kernel, PlayerKernel.mpv);
      expect(page.item.id, 'episode-2');
      expect(page.queue.map((entry) => entry.id), [
        'episode-1',
        'episode-2',
        'episode-3',
      ]);
      expect(page.startPosition, const Duration(minutes: 7));
      expect(page.autoplay, isFalse);
      expect(page.originalOnly, isTrue);
      expect(page.bitrate, 8000000);
      expect(page.mediaSourceId, 'source');
      expect(page.engines, same(harness.factory));
      // Cancelling the engine subscription completes on the real event loop.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(exo.disposed, isTrue);
      final mpv = harness.engines[PlayerKernel.mpv]!;
      expect(mpv.opens.single.position, const Duration(minutes: 7));
      expect(harness.app.playerKernel, PlayerKernel.exoplayer);
      mpv.events.add(
        PlayerSnapshot(
          generation: mpv.opens.single.generation,
          state: EngineState.paused,
          position: const Duration(minutes: 7),
          duration: const Duration(minutes: 24),
          firstFrame: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('播放内核'), findsOneWidget);
    });

    testWidgets('an ExoPlayer decoding failure offers 用 mpv 重试 from the '
        'same position', (tester) async {
      final harness = await _Harness.pump(tester);
      final exo = harness.engines[PlayerKernel.exoplayer]!;
      exo.events.add(
        PlayerSnapshot(
          generation: exo.opens.single.generation,
          state: EngineState.error,
          position: const Duration(minutes: 7),
          errorCode: 'decode',
          errorDetails: const {'engineCode': 'ERROR_CODE_DECODING_FAILED'},
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsOneWidget);
      await tester.tap(find.text('用 mpv 重试'));
      await _handOver(tester);

      final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
      expect(page.kernel, PlayerKernel.mpv);
      expect(page.startPosition, const Duration(minutes: 7));
      final mpv = harness.engines[PlayerKernel.mpv]!;
      expect(mpv.opens.single.position, const Duration(minutes: 7));
      mpv.events.add(
        PlayerSnapshot(
          generation: mpv.opens.single.generation,
          state: EngineState.error,
          errorCode: 'decode',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('用 mpv 重试'), findsNothing);
    });

    testWidgets('players without a kernel choice offer neither switch', (
      tester,
    ) async {
      final harness = await _Harness.pump(tester, android: false);
      final engine = harness.engines[null]!;
      expect(find.byTooltip('播放内核'), findsNothing);
      engine.events.add(
        PlayerSnapshot(
          generation: engine.opens.single.generation,
          state: EngineState.error,
          errorCode: 'decode',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('用 mpv 重试'), findsNothing);
      expect(find.text('用 mpv 软解重试'), findsNothing);
    });

    testWidgets('a failed automatic transcode offers mpv software retry', (
      tester,
    ) async {
      final harness = await _Harness.pump(tester, originalOnly: false);
      final exo = harness.engines[PlayerKernel.exoplayer]!;
      exo.events.add(
        PlayerSnapshot(
          generation: exo.opens.single.generation,
          state: EngineState.error,
          position: const Duration(minutes: 7),
          errorCode: 'decode',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('用 mpv 重试'), findsOneWidget);
      expect(exo.opens, hasLength(1), reason: 'the fixture cannot transcode');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _handOver(tester);

      final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
      expect(page.kernel, PlayerKernel.mpv);
      expect(page.softwareDecode, isTrue);
      expect(page.mediaSourceId, 'source');
      expect(page.originalOnly, isFalse);
      expect(page.bitrate, 8000000);
      expect(harness.app.playerKernel, PlayerKernel.exoplayer);

      final mpv = harness.engines[PlayerKernel.mpv]!;
      final request = mpv.opens.single;
      expect(request.position, const Duration(minutes: 7));
      expect(request.url.path, endsWith('/Videos/episode-2/stream'));
      expect(request.url.queryParameters['MediaSourceId'], 'source');
      expect(request.hls, isFalse);
      final negotiation = harness.transport.playbackRequests.last;
      expect(negotiation['EnableDirectPlay'], isTrue);
      expect(negotiation['EnableTranscoding'], isFalse);
      expect(negotiation, isNot(contains('MaxStreamingBitrate')));

      mpv.events.add(
        PlayerSnapshot(
          generation: request.generation,
          state: EngineState.playing,
          position: request.position,
          duration: const Duration(minutes: 24),
          firstFrame: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('下一集'));
      await _handOver(tester);
      expect(mpv.opens.last.url.path, endsWith('/Videos/episode-3/stream'));
      final nextNegotiation = harness.transport.playbackRequests.last;
      expect(nextNegotiation['EnableTranscoding'], isTrue);
      expect(nextNegotiation['MaxStreamingBitrate'], 8000000);
    });

    testWidgets(
      'mpv stalling during transcode offers a working ExoPlayer retry',
      (tester) async {
        final harness = await _Harness.pump(
          tester,
          kernel: PlayerKernel.mpv,
          originalOnly: false,
          supportsTranscoding: true,
        );
        final mpv = harness.engines[PlayerKernel.mpv]!;
        mpv.nextOpenError = const EngineUnresponsive('mpv stalled');
        mpv.events.add(
          PlayerSnapshot(
            generation: mpv.opens.single.generation,
            state: EngineState.error,
            position: const Duration(minutes: 7),
            errorCode: 'decode',
          ),
        );
        await tester.pumpAndSettle();
        expect(mpv.opens, hasLength(2));
        expect(mpv.opens.last.hls, isTrue);
        expect(find.text('mpv stalled'), findsOneWidget);
        await tester.tap(find.text('用 ExoPlayer 重试'));
        await _handOver(tester);

        expect(
          tester.widget<PlayerPage>(find.byType(PlayerPage)).kernel,
          PlayerKernel.exoplayer,
        );
        final exo = harness.engines[PlayerKernel.exoplayer]!;
        expect(exo.opens.single.position, const Duration(minutes: 7));
      },
    );

    testWidgets('a stalled desktop engine offers retry and exit', (
      tester,
    ) async {
      final harness = await _Harness.pump(tester, android: false);
      final engine = harness.engines[null]!;
      engine.events.add(
        PlayerSnapshot(
          generation: engine.opens.single.generation,
          state: EngineState.error,
          errorCode: 'engine_unresponsive',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('退出播放'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(engine.opens, hasLength(2));
    });
  });
}

/// Lets a kernel switch replace the page and the new player open its title.
Future<void> _handOver(WidgetTester tester) async {
  for (var frame = 0; frame < 6; frame++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _Harness {
  _Harness(this.app, this.factory, this.engines, this.transport);

  final AppController app;
  final PlayerEngines factory;
  final Map<PlayerKernel?, _Engine> engines;
  final _Transport transport;

  /// Opens episode 2 of 3 and lets it reach 7 minutes, paused.
  static Future<_Harness> pump(
    WidgetTester tester, {
    bool android = true,
    bool television = false,
    bool originalOnly = true,
    bool supportsTranscoding = false,
    bool automaticDecoding = false,
    PlayerKernel? kernel,
    PlayerKernel? savedKernel,
  }) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final engines = <PlayerKernel?, _Engine>{};
    final factory = PlayerEngines(
      android: android,
      build: (kernel) => engines[kernel] = _Engine(
        stallTimeout: kernel == PlayerKernel.mpv
            ? const Duration(seconds: 15)
            : null,
      ),
    );
    final transport = _Transport(supportsTranscoding: supportsTranscoding);
    final app =
        AppController(
            EmbyApi(transport: transport),
            _Store(),
            preferences: ClientPreferences(MemoryPreferenceStore()),
          )
          ..account = account
          ..accounts = [account];
    addTearDown(app.dispose);
    if (savedKernel != null) await app.updatePlayerKernel(savedKernel);
    final item = episode(2);
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerPage(
          controller: app,
          account: account,
          item: item,
          queue: [episode(1), item, episode(3)],
          autoplay: false,
          originalOnly: originalOnly,
          bitrate: 8000000,
          resume: false,
          kernel: kernel,
          automaticDecoding: automaticDecoding,
          television: television,
          engines: factory,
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
    return _Harness(app, factory, engines, transport);
  }
}

/// A TrueType font, or a collection of them, with only family names.
List<int> _font(List<List<(int, String)>> faces, {bool collection = false}) {
  final tables = [for (final names in faces) _nameTable(names)];
  final header = collection ? 12 + 4 * faces.length : 0;
  final starts = <int>[];
  var offset = header;
  for (final table in tables) {
    starts.add(offset);
    offset += 28 + table.length;
  }
  final bytes = BytesBuilder();
  if (collection) {
    final ttc = ByteData(header)
      ..setUint32(0, 0x74746366)
      ..setUint32(4, 0x00010000)
      ..setUint32(8, faces.length);
    for (var i = 0; i < faces.length; i++) {
      ttc.setUint32(12 + 4 * i, starts[i]);
    }
    bytes.add(ttc.buffer.asUint8List());
  }
  for (var i = 0; i < tables.length; i++) {
    final directory = ByteData(28)
      ..setUint32(0, 0x00010000)
      ..setUint16(4, 1)
      ..setUint32(12, 0x6e616d65)
      ..setUint32(20, starts[i] + 28)
      ..setUint32(24, tables[i].length);
    bytes
      ..add(directory.buffer.asUint8List())
      ..add(tables[i]);
  }
  return bytes.toBytes();
}

List<int> _nameTable(List<(int, String)> names) {
  final strings = BytesBuilder();
  final records = ByteData(12 * names.length);
  for (var i = 0; i < names.length; i++) {
    final (language, family) = names[i];
    final encoded = [
      for (final unit in family.codeUnits) ...[unit >> 8, unit & 0xff],
    ];
    records
      ..setUint16(12 * i, 3)
      ..setUint16(12 * i + 2, 1)
      ..setUint16(12 * i + 4, language)
      ..setUint16(12 * i + 6, 1)
      ..setUint16(12 * i + 8, encoded.length)
      ..setUint16(12 * i + 10, strings.length);
    strings.add(encoded);
  }
  final header = ByteData(6)
    ..setUint16(2, names.length)
    ..setUint16(4, 6 + 12 * names.length);
  return (BytesBuilder()
        ..add(header.buffer.asUint8List())
        ..add(records.buffer.asUint8List())
        ..add(strings.toBytes()))
      .toBytes();
}

class _Engine extends PlayerEngine {
  _Engine({this.stallTimeout});

  @override
  final Duration? stallTimeout;

  final events = StreamController<PlayerSnapshot>.broadcast();
  final opens = <PlayerOpen>[];
  Object? nextOpenError;
  bool disposed = false;

  @override
  Stream<PlayerSnapshot> get snapshots => events.stream;
  @override
  Widget surface() => const SizedBox.expand();
  @override
  Future<Map<String, Object?>> capabilities() async => const {};
  @override
  Future<void> open(PlayerOpen request) async {
    opens.add(request);
    final error = nextOpenError;
    nextOpenError = null;
    if (error != null) throw error;
  }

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
  Future<void> dispose() async {
    disposed = true;
    await events.close();
  }
}

class _Transport implements EmbyTransport {
  _Transport({this.supportsTranscoding = false});

  final bool supportsTranscoding;
  final playbackRequests = <Map<String, Object?>>[];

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
      playbackRequests.add(
        jsonDecode(utf8.decode(body!)) as Map<String, Object?>,
      );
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
                {
                  'Id': 'source',
                  'SupportsDirectPlay': true,
                  if (supportsTranscoding) ...{
                    'SupportsTranscoding': true,
                    'TranscodingUrl': '/emby/Videos/episode-2/master.m3u8',
                  },
                },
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
