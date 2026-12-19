import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/cloud_api.dart';
import 'package:maokai/cloud/cloud_controller.dart';
import 'package:maokai/cloud/remote.dart';
import 'package:maokai/cloud/remote_catalog.dart';
import 'package:maokai/cloud/tv_remote_host.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/mpv_player.dart';
import 'package:maokai/ui/app.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/remote_control_hub.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

final _png = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class _FakeImageTransport implements EmbyTransport {
  int requests = 0;
  final Uint8List payload = Uint8List.fromList(List.filled(4096, 7));

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    requests++;
    return EmbyTransportResponse(
      statusCode: 200,
      headers: const {'content-type': ['image/png']},
      body: payload,
    );
  }

  @override
  void close() {}
}

class _DetailArtworkApi extends LibraryApi {
  final widths = <String, int>{};

  @override
  Future<EmbyItem> detail(
    EmbyAccount account,
    String itemId, {
    CancelToken? cancelToken,
  }) async => latestByLibrary[null]!.firstWhere((item) => item.id == itemId);

  @override
  Future<Uint8List?> image(
    EmbyAccount account,
    EmbyItem item, {
    String type = 'Primary',
    int width = 320,
    CancelToken? cancelToken,
  }) async {
    widths['${item.id}:$type'] = width;
    return _png;
  }
}

class _FakeAdvancedPlayer extends ChangeNotifier
    implements RemoteAdvancedPlayable {
  final calls = <String>[];
  RemoteState state = const RemoteState(
    status: RemoteStatus.playing,
    title: '沙丘2',
    subtitle: 'S01E01',
    position: Duration(minutes: 12),
    duration: Duration(hours: 2),
    hasNext: true,
    hasPrevious: true,
    volume: 75,
    speed: 1.0,
    fit: 'contain',
    danmaku: false,
    engine: 'ExoPlayer',
    audioLabel: '国语 · AC3',
    subtitleLabel: '简体中文',
    controlVersion: remoteControlVersion,
  );

  @override
  Listenable get changes => this;

  @override
  RemoteState get remoteState => state;

  @override
  Future<void> toggle() async => calls.add('toggle');

  @override
  Future<void> play() async => calls.add('play');

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> seek(Duration position) async =>
      calls.add('seek:${position.inMilliseconds}');

  @override
  Future<void> next() async => calls.add('next');

  @override
  Future<void> previous() async => calls.add('previous');

  @override
  Future<void> setVolume(int value) async => calls.add('volume:$value');

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> setSpeed(double speed) async => calls.add('speed:$speed');

  @override
  Future<void> setFit(String fit) async => calls.add('fit:$fit');

  @override
  Future<void> setDanmaku(bool enabled) async => calls.add('danmaku:$enabled');

  @override
  Future<void> toggleControls() async => calls.add('toggleControls');

  @override
  Future<void> setSleep(String mode, {int? minutes}) async =>
      calls.add('sleep:$mode:${minutes ?? 0}');

  @override
  Future<Map<String, Object?>> getPlayerOptions() async {
    calls.add('getPlayerOptions');
    return {
      'audioTracks': [
        {'id': 'a1', 'label': '国语 · AC3', 'selected': true},
        {'id': 'a2', 'label': '英语 · TrueHD', 'selected': false},
      ],
      'subtitleTracks': [
        {'id': 's1', 'label': '简体中文', 'selected': true},
        {'id': 's2', 'label': '中英双语', 'selected': false},
      ],
      'queue': [
        {'index': 0, 'id': 'e1', 'label': 'S1E1 · 起点', 'current': true, 'played': false},
        {'index': 1, 'id': 'e2', 'label': 'S1E2 · 旅程', 'current': false, 'played': false},
      ],
      'fits': [
        {'id': 'contain', 'label': '适应画面', 'selected': true},
        {'id': 'cover', 'label': '填充裁切', 'selected': false},
      ],
    };
  }

  @override
  Future<void> selectAudio(String id) async => calls.add('selectAudio:$id');

  @override
  Future<void> selectSubtitle(String id) async =>
      calls.add('selectSubtitle:$id');

  @override
  Future<void> playQueueIndex(int index) async =>
      calls.add('playQueueIndex:$index');

  @override
  Future<void> switchKernel(String kernel) async =>
      calls.add('switchKernel:$kernel');
}

class _StubCloudController extends CloudController {
  _StubCloudController(super.api, super.app) : super(diagnosticsAvailable: false);

  final commands = <({String target, String command, Map<String, Object?> args})>[];
  Map<String, Object?> playerOptionsReply = const {};
  Map<String, Object?> catalogHomeReply = const {
    'scope': 'scope-1',
    'serverName': '家庭影院',
    'libraries': [
      {'Id': 'lib-1', 'Name': '电影', 'Type': 'CollectionFolder', 'CollectionType': 'movies'},
    ],
    'resume': [
      {'Id': 'm1', 'Name': '沙丘2', 'Type': 'Movie', 'ProductionYear': 2024},
    ],
    'nextUp': [],
    'latest': [],
  };

  @override
  String get kind => 'phone';

  @override
  Future<void> sendCommand(
    String target,
    String command, [
    Map<String, Object?> args = const {},
  ]) async {
    commands.add((target: target, command: command, args: args));
  }

  @override
  Future<Map<String, Object?>?> requestCommand(
    String target,
    String command, [
    Map<String, Object?> args = const {},
  ]) async {
    commands.add((target: target, command: command, args: args));
    if (command == TvRemoteCommand.tvText.name) {
      return {'applied': 'search', 'text': args['text']};
    }
    return null;
  }

  @override
  Future<Map<String, Object?>> requestPlayerOptions(String target) async {
    commands.add((target: target, command: 'getPlayerOptions', args: const {}));
    return playerOptionsReply;
  }

  @override
  Future<Map<String, Object?>> requestCatalog(
    String target,
    RemoteCatalogCommand command,
    Map<String, Object?> args,
  ) async {
    commands.add((target: target, command: command.name, args: args));
    if (command == RemoteCatalogCommand.catalogHome) return catalogHomeReply;
    return {'scope': 'scope-1', 'items': const <Object>[]};
  }
}

void main() {
  group('32-bit 3G TV performance and memory', () {
    test('mpvMemoryProperties bounds demuxer cache on 32-bit / 3GB TV', () {
      final dangbei = mpvMemoryProperties(const {
        'is64Bit': false,
        'totalRamMb': 3072,
        'isLowRam': false,
        'isTelevision': true,
      });
      expect(dangbei['demuxer-max-bytes'], '24MiB');
      expect(dangbei['demuxer-max-back-bytes'], '8MiB');
      expect(dangbei['vd-lavc-threads'], '4');

      final flagshipPhone = mpvMemoryProperties(const {
        'is64Bit': true,
        'totalRamMb': 12288,
        'isLowRam': false,
        'isTelevision': false,
      });
      expect(flagshipPhone['demuxer-max-bytes'], '64MiB');
      expect(flagshipPhone['demuxer-max-back-bytes'], '16MiB');
    });

    test('EmbyApi enforces TV image cache byte budget and clears on trim', () async {
      final transport = _FakeImageTransport();
      final api = EmbyApi(
        transport: transport,
        maxImageCacheBytes: 10000,
        maxImageCacheEntries: 4,
        imageQuality: 80,
      );
      addTearDown(api.close);

      for (var i = 0; i < 4; i++) {
        final item = EmbyItem(
          id: 'item-$i',
          name: '影片$i',
          type: 'Movie',
          primaryImageTag: 'tag-$i',
        );
        await api.image(libraryAccount, item);
      }
      // Each payload is 4096 bytes; 10000 byte budget holds at most 2 entries.
      expect(api.imageCacheCount, 2);
      expect(api.imageCacheBytes, 8192);

      api.trimImageCache(keepFraction: 0.5);
      expect(api.imageCacheBytes, lessThanOrEqualTo(5000));
      expect(api.imageCacheCount, 1);

      api.clearImageCache();
      expect(api.imageCacheCount, 0);
      expect(api.imageCacheBytes, 0);
    });

    testWidgets(
      'pushed TV detail page inherits TvDisplayScope and resizes artwork',
      (tester) async {
        sizeView(tester, size: const Size(1280, 720));
        final api = _DetailArtworkApi()
          ..latestByLibrary[null] = const [
            EmbyItem(
              id: 'm1',
              name: '沙丘2',
              type: 'Movie',
              primaryImageTag: 'p1',
              backdropImageTag: 'b1',
            ),
          ];
        final controller = libraryController(api);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appControllerProvider.overrideWithValue(controller)],
            child: const MaokaiApp(television: true),
          ),
        );
        await tester.pumpAndSettle();

        // Open 影片详情 (pushed route outside TvRailScope!).
        await tester.tap(find.text('影片详情'));
        await tester.pumpAndSettle();
        expect(find.text('影片详情'), findsOneWidget);

        // Backdrop on TV detail page must be capped to 960 and decoded via ResizeImage.
        expect(api.widths['m1:Backdrop'], lessThanOrEqualTo(960));
        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        expect(images, isNotEmpty);
        expect(images.every((img) => img.image is ResizeImage), isTrue);
      },
    );

    testWidgets('TV double-back on Home rail prompts before exiting', (
      tester,
    ) async {
      sizeView(tester, size: const Size(1280, 720));
      final api = LibraryApi()
        ..latestByLibrary[null] = const [
          EmbyItem(id: 'm1', name: '影片甲', type: 'Movie'),
        ];
      final controller = libraryController(api);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appControllerProvider.overrideWithValue(controller)],
          child: const MaokaiApp(television: true),
        ),
      );
      await tester.pumpAndSettle();

      // Move focus to Home nav item, then press Back once.
      Focus.of(tester.element(find.text('首页'))).requestFocus();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('再按一次返回退出 Maokai'), findsOneWidget);
    });
  });

  group('Full mobile-to-TV remote control', () {
    testWidgets('remote Back respects the current route and its PopScope', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      final nativeKeys = <String>[];
      var locked = false;
      final host = TvRemoteHost(
        navigatorKey: navigator,
        isLocked: () => locked,
        nativeKeyDispatcher: (key) async {
          nativeKeys.add(key);
          return true;
        },
      );
      addTearDown(host.dispose);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('首页')),
        ),
      );
      var panelOpen = true;
      navigator.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => StatefulBuilder(
            builder: (context, rebuild) => PopScope<void>(
              canPop: !panelOpen,
              onPopInvokedWithResult: (popped, _) {
                if (!popped) rebuild(() => panelOpen = false);
              },
              child: Scaffold(body: Text(panelOpen ? '选集' : '播放')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> back() async {
        await host.execute(TvRemoteCommand.tvKey, {'key': 'back'});
        await tester.pumpAndSettle();
      }

      locked = true;
      await expectLater(back(), throwsA(isA<RemoteFailure>()));
      expect(find.text('选集'), findsOneWidget);
      locked = false;
      await back();
      expect(find.text('播放'), findsOneWidget);
      await back();
      expect(find.text('首页'), findsOneWidget);
      await host.execute(TvRemoteCommand.tvKey, {'key': 'right'});
      expect(nativeKeys, ['right']);
    });

    testWidgets('a focus container is not a remote input field', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      final container = FocusNode();
      final field = TextEditingController(text: '原有值');
      addTearDown(container.dispose);
      addTearDown(field.dispose);
      final host = TvRemoteHost(navigatorKey: navigator, isLocked: () => false);
      addTearDown(host.dispose);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: Scaffold(
            body: Focus(
              focusNode: container,
              autofocus: true,
              child: Offstage(child: TextField(controller: field)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(container.hasPrimaryFocus, isTrue);
      await host.execute(TvRemoteCommand.tvScreen, const {});
      expect(host.screen.textInput, isFalse);
      expect(host.screen.textValue, isNull);
      await expectLater(
        host.execute(TvRemoteCommand.tvText, {'text': '新值'}),
        throwsA(isA<RemoteFailure>()),
      );
      await expectLater(
        host.execute(TvRemoteCommand.tvTextAction, {'action': 'clear'}),
        throwsA(isA<RemoteFailure>()),
      );
      expect(field.text, '原有值');
    });

    test('RemoteState round-trips TvScreenState and advanced playback fields', () {
      const original = RemoteState(
        status: RemoteStatus.playing,
        title: '沙丘2',
        speed: 1.5,
        fit: 'cover',
        danmaku: true,
        engine: 'mpv',
        audioLabel: '国语',
        subtitleLabel: '中英双语',
        sleepLabel: '30m',
        qualityLabel: '4K · 原画',
        controlVersion: remoteControlVersion,
        screen: TvScreenState(
          page: 'detail',
          title: '影片详情 · 沙丘2',
          section: 0,
          focused: '继续播放',
          textInput: true,
          textHint: '搜索影片',
          textValue: '沙丘',
          canPop: true,
        ),
      );
      final decoded = RemoteState.fromJson(original.toJson())!;
      expect(decoded.supportsFullControl, isTrue);
      expect(decoded.speed, 1.5);
      expect(decoded.fit, 'cover');
      expect(decoded.danmaku, isTrue);
      expect(decoded.engine, 'mpv');
      expect(decoded.audioLabel, '国语');
      expect(decoded.subtitleLabel, '中英双语');
      expect(decoded.sleepLabel, '30m');
      expect(decoded.qualityLabel, '4K · 原画');
      expect(decoded.screen, original.screen);
    });

    test('RemotePlayback executes advanced playback commands', () async {
      final playback = RemotePlayback();
      final player = _FakeAdvancedPlayer();
      playback.attach(player);

      await playback.execute('setSpeed', {'speed': 1.5});
      await playback.execute('setFit', {'fit': 'cover'});
      await playback.execute('setDanmaku', {'enabled': true});
      await playback.execute('toggleControls', const {});
      await playback.execute('setSleep', {'mode': 'minutes', 'minutes': 30});
      final options = await playback.execute('getPlayerOptions', const {});
      await playback.execute('selectAudio', {'id': 'a2'});
      await playback.execute('selectSubtitle', {'id': ''});
      await playback.execute('playQueueItem', {'index': 1});
      await playback.execute('switchKernel', {'kernel': 'mpv'});

      expect(options?['audioTracks'], hasLength(2));
      expect(player.calls, [
        'speed:1.5',
        'fit:cover',
        'danmaku:true',
        'toggleControls',
        'sleep:minutes:30',
        'getPlayerOptions',
        'selectAudio:a2',
        'selectSubtitle:',
        'playQueueIndex:1',
        'switchKernel:mpv',
      ]);
    });

    test('RemoteCatalogHost serves catalogHome and library-filtered list', () async {
      final api = LibraryApi()
        ..libraries = [fakeLibrary('lib-movies', '电影', 'movies')]
        ..resumeItems = const [EmbyItem(id: 'r1', name: '续播片', type: 'Movie')]
        ..latestByLibrary[null] = const [
          EmbyItem(id: 'l1', name: '新片', type: 'Movie'),
        ];
      final host = RemoteCatalogHost(
        api: api,
        activeAccount: () => libraryAccount,
        isLocked: () => false,
        open: (_, _, {required play, required checkReady}) async {},
      );
      final home = await host.execute(RemoteCatalogCommand.catalogHome, const {});
      expect(home?['serverName'], libraryAccount.serverName);
      expect((home?['libraries'] as List).length, 1);
      expect((home?['resume'] as List).length, 1);
      expect((home?['latest'] as List).length, 1);
    });

    testWidgets(
      'TvRemoteHost navigates TV tabs, injects search query and types into TextField',
      (tester) async {
        sizeView(tester, size: const Size(1280, 720));
        final api = LibraryApi()
          ..onBrowse = ((_) => EmbyPage(
            [fakeMovie('result', '搜索结果')],
            total: 1,
          ))
          ..latestByLibrary[null] = const [
            EmbyItem(id: 'm1', name: '沙丘2', type: 'Movie'),
          ];
        final controller = libraryController(api);
        final cloud = _StubCloudController(
          CloudApi('http://127.0.0.1:1'),
          controller,
        );
        addTearDown(cloud.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appControllerProvider.overrideWithValue(controller),
              cloudControllerProvider.overrideWithValue(cloud),
            ],
            child: const MaokaiApp(television: true),
          ),
        );
        await tester.pumpAndSettle();

        final host = cloud.tvRemoteHost!;
        expect(host.screen.page, 'home');
        expect(host.screen.section, 0);

        // Remote navigate to Search with a query.
        await host.execute(TvRemoteCommand.tvNavigate, {
          'target': 'search',
          'query': '沙丘',
        });
        await tester.pumpAndSettle();
        expect(host.screen.page, 'search');
        expect(host.screen.section, 2);
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.controller?.text, '沙丘');

        // Focus the TV TextField and type via phone remote tvText + tvTextAction.
        await tester.tap(find.byType(TextField));
        await tester.pumpAndSettle();
        expect(host.screen.textInput, isTrue);

        await host.execute(TvRemoteCommand.tvText, {
          'text': '奥本海默',
          'replace': true,
          'submit': false,
        });
        await tester.pumpAndSettle();
        expect(field.controller?.text, '奥本海默');

        await host.execute(TvRemoteCommand.tvTextAction, {'action': 'backspace'});
        await tester.pumpAndSettle();
        expect(field.controller?.text, '奥本海');

        await host.execute(TvRemoteCommand.tvTextAction, {'action': 'clear'});
        await tester.pumpAndSettle();
        expect(field.controller?.text, '');

        for (final direct in [true, false]) {
          await tester.tap(find.byType(TextField));
          await tester.pumpAndSettle();
          await host.execute(TvRemoteCommand.tvText, {
            'text': direct ? '电影' : '剧集',
            'replace': true,
            'submit': direct,
          });
          if (!direct) {
            await tester.pump(const Duration(milliseconds: 500));
            await tester.pumpAndSettle();
            await host.execute(TvRemoteCommand.tvTextAction, {
              'action': 'submit',
            });
          }
          await tester.pumpAndSettle();
          expect(host.screen.textInput, isFalse);
          expect(host.screen.focused, '搜索结果');
        }

        // Remote navigate to Libraries tab.
        await host.execute(TvRemoteCommand.tvNavigate, {'target': 'libraries'});
        await tester.pumpAndSettle();
        expect(host.screen.page, 'libraries');
        expect(host.screen.section, 1);
        expect(host.screen.textInput, isFalse);
        expect(host.screen.focused, '媒体库');
        final result = await host.execute(TvRemoteCommand.tvText, {
          'text': '流浪地球',
          'searchIfIdle': true,
        });
        await tester.pumpAndSettle();
        expect(result?['applied'], 'search');
        expect(host.screen.page, 'search');
        expect(field.controller?.text, '流浪地球');
      },
    );

    testWidgets(
      'TV can operate another TV with arrows and OK alone',
      (tester) async {
        sizeView(tester, size: const Size(960, 540));
        final controller = libraryController(LibraryApi());
        final cloud = _StubCloudController(
          CloudApi('http://127.0.0.1:1'),
          controller,
        );
        addTearDown(cloud.dispose);
        const device = CloudDevice(
          id: 'tv-1',
          name: 'TV',
          kind: 'tv',
          platform: 'android',
          online: true,
          state: RemoteState(
            status: RemoteStatus.playing,
            controlVersion: remoteControlVersion,
            screen: TvScreenState(page: 'home'),
          ),
        );
        await pumpLibraryApp(
          tester, controller,
          TvDisplayScope(
            television: true,
            child: Scaffold(body: RemoteControlHub(cloud: cloud, device: device)),
          ),
          television: true,
        );
        Future<void> press(LogicalKeyboardKey key) => pressKey(tester, key);
        for (var step = 0; step < 5; step++) {
          await press(LogicalKeyboardKey.arrowDown);
        }
        await press(LogicalKeyboardKey.select);
        for (final (toCenter, direction) in [
          (LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowLeft),
          (LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowRight),
          (LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowDown),
        ]) {
          await press(toCenter);
          expect(isFocused(find.widgetWithText(InkWell, 'OK')), isTrue);
          await press(direction);
          await press(LogicalKeyboardKey.select);
        }
        expect(
          cloud.commands
              .where((c) => c.command == 'tvKey')
              .map((c) => c.args['key']),
          ['up', 'left', 'right', 'down'],
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'RemoteControlHub sends D-pad, keyboard, TV tabs, playback tracks and catalog home',
      (tester) async {
        sizeView(tester, size: const Size(430, 900));
        final controller = libraryController(LibraryApi());
        final cloud = _StubCloudController(
          CloudApi('http://127.0.0.1:1'),
          controller,
        )..playerOptionsReply = {
            'audioTracks': [
              {'id': 'a1', 'label': '国语 · AC3', 'selected': true},
              {'id': 'a2', 'label': '英语 · TrueHD', 'selected': false},
            ],
            'subtitleTracks': [
              {'id': 's1', 'label': '简体中文', 'selected': true},
            ],
            'queue': const <Object>[],
            'fits': const <Object>[],
          };
        addTearDown(cloud.dispose);

        const tvDevice = CloudDevice(
          id: 'tv-1',
          name: '当贝 X7 Ultra',
          kind: 'tv',
          platform: 'android',
          online: true,
          state: RemoteState(
            status: RemoteStatus.playing,
            title: '沙丘2',
            subtitle: '4K',
            position: Duration(minutes: 5),
            duration: Duration(hours: 2),
            volume: 80,
            speed: 1.0,
            danmaku: false,
            engine: 'ExoPlayer',
            catalogVersion: remoteCatalogVersion,
            catalogReady: true,
            controlVersion: remoteControlVersion,
            screen: TvScreenState(
              page: 'home',
              title: '首页',
              section: 0,
              focused: '继续播放',
            ),
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: RemoteControlHub(cloud: cloud, device: tvDevice),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Live mirror shows TV page and focused item.
        expect(find.text('当前焦点 · 继续播放'), findsOneWidget);

        // Tap OK on D-pad.
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(
          cloud.commands.any(
            (c) => c.command == 'tvKey' && c.args['key'] == 'select',
          ),
          isTrue,
        );

        // Switch to Touchpad mode and tap to send select.
        await tester.tap(find.text('触控板'));
        await tester.pumpAndSettle();
        expect(find.text('滑动移动焦点 · 轻点确认 · 长按菜单'), findsOneWidget);

        // Send TV search text via phone keyboard bar.
        await tester.enterText(find.byType(TextField), '星际穿越');
        await tester.tap(find.byTooltip('发送到电视'));
        await tester.pumpAndSettle();
        expect(
          cloud.commands.any(
            (c) => c.command == 'tvText' && c.args['text'] == '星际穿越',
          ),
          isTrue,
        );

        // Jump TV directly to 媒体库 tab.
        ScaffoldMessenger.of(
          tester.element(find.byType(RemoteControlHub)),
        ).clearSnackBars();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.widgetWithText(FilterChip, '媒体库'));
        await tester.tap(find.widgetWithText(FilterChip, '媒体库'));
        await tester.pumpAndSettle();
        expect(
          cloud.commands.any(
            (c) => c.command == 'tvNavigate' && c.args['target'] == 'libraries',
          ),
          isTrue,
        );

        // Switch to 播控 tab and change audio track.
        await tester.tap(find.text('播控'));
        await tester.pumpAndSettle();
        final audioChip = find.widgetWithText(ActionChip, '音轨');
        await tester.ensureVisible(audioChip);
        await tester.tap(audioChip);
        await tester.pumpAndSettle();
        await tester.tap(find.text('英语 · TrueHD'));
        await tester.pumpAndSettle();
        expect(
          cloud.commands.any(
            (c) => c.command == 'selectAudio' && c.args['id'] == 'a2',
          ),
          isTrue,
        );

        // Switch to 选片 tab and verify TV home shelves load.
        await tester.tap(find.text('选片'));
        await tester.pumpAndSettle();
        expect(find.text('电视媒体库 · 家庭影院'), findsOneWidget);
        expect(find.text('沙丘2'), findsOneWidget);
      },
    );
  });
}
