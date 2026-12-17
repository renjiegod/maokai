import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/cloud_api.dart';
import 'package:maokai/cloud/cloud_controller.dart';
import 'package:maokai/cloud/remote.dart';
import 'package:maokai/dlna/renderer_client.dart';
import 'package:maokai/dlna/upnp.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/playback_controller.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/cast_controls.dart';
import 'package:maokai/ui/cloud_view.dart';
import 'package:maokai/ui/dlna_view.dart';
import 'package:maokai/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

final _account = EmbyAccount(
  serverId: 'server',
  userId: 'user',
  serverName: 'Emby',
  userName: 'viewer',
  token: 'never-send',
  deviceId: 'phone',
  route: EmbyRoute(baseUri: Uri.parse('https://sender.invalid')),
);
const _item = EmbyItem(id: 'film', name: '电影', type: 'Movie');
const _peer = CloudDevice(
  id: 'tv',
  name: '客厅电视',
  kind: 'tv',
  platform: 'android',
  online: true,
  state: RemoteState(rendererUdn: 'uuid:tv'),
);

UpnpDevice _renderer(String id, String name) => UpnpDevice(
  location: Uri.parse('http://192.168.1.10/description.xml'),
  udn: 'uuid:$id',
  deviceType: mediaRendererType,
  friendlyName: name,
  services: const [],
);

class _Discovery extends DlnaDiscovery {
  @override
  List<UpnpDevice> renderers = [];

  @override
  Future<void> scan({Duration window = Duration.zero}) async {}

  void found() {
    renderers = [_renderer('tv', 'Maokai 电视 ABCD'), _renderer('box', '卧室投影仪')];
    notifyListeners();
  }
}

class _Cloud extends CloudController {
  _Cloud(super.api, super.app) {
    peers = {_peer.id: _peer};
  }
  final commands = <Map<String, Object?>>[];
  bool reject = false;
  void changed() => notifyListeners();
  @override
  bool get signedIn => true;
  @override
  Future<void> sendCommand(
    String target,
    String command, [
    Map<String, Object?> args = const {},
  ]) async {
    commands.add({'target': target, 'command': command, ...args});
    if (reject) throw const RemoteFailure('电视尚未登录 Emby');
  }
}

class _Store extends Fake implements EmbyStore {
  @override
  Future<void> close() async {}
}

class _Playback extends Fake implements PlaybackController {
  @override
  EmbyAccount get account => _account;
  @override
  EmbyItem get item => _item;
  @override
  List<EmbyItem> get queue => const [_item];
  @override
  PlayerSnapshot get snapshot =>
      const PlayerSnapshot(state: EngineState.playing);
  @override
  Duration position = const Duration(seconds: 15);
  bool paused = false;
  @override
  Future<void> pause() async => paused = true;
  @override
  Future<void> play() async => paused = false;
}

void main() {
  test('identity joins only matching renderers, never a display name', () {
    final devices = castTargets(
      [
        _peer,
        const CloudDevice(
          id: 'old',
          name: '旧设备',
          kind: 'tv',
          platform: 'android',
        ),
      ],
      [
        _renderer('tv', 'Other name'),
        _renderer('other', '客厅电视'),
        _renderer('third', '旧设备'),
        _renderer('self', '本机'),
      ],
      localUdn: 'uuid:self',
    );
    expect(devices, hasLength(4));
    expect(devices.first.peer, same(_peer));
    expect(devices.first.renderer!.udn, 'uuid:tv');
    expect(devices[1].renderer, isNull);
    expect(devices.last.peer, isNull);
  });

  late AppController app;
  late _Cloud cloud;
  late _Discovery discovery;
  setUp(() {
    app = AppController(EmbyApi(), _Store());
    cloud = _Cloud(CloudApi('http://127.0.0.1:1'), app);
    discovery = _Discovery();
  });
  tearDown(() {
    discovery.dispose();
    cloud.dispose();
    app.dispose();
  });

  Future<void> showPicker(
    WidgetTester tester, {
    _Playback? playing,
    Size size = const Size(360, 720),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appControllerProvider.overrideWithValue(app),
          cloudControllerProvider.overrideWithValue(cloud),
          castDiscoveryProvider.overrideWithValue(discovery),
        ],
        child: MaterialApp(
          theme: maokaiTheme(television: false),
          home: Scaffold(
            body: Center(
              child: playing == null
                  ? CastButton(account: _account, item: _item)
                  : Builder(
                      builder: (context) => TextButton(
                        onPressed: () => choosePlaybackDevice(
                          context,
                          controller: app,
                          account: _account,
                          item: _item,
                          player: playing,
                        ),
                        child: const Text('投放'),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('投放'));
    await tester.pumpAndSettle();
    expect(find.text('客厅电视'), findsOneWidget);
    discovery.found();
    await tester.pumpAndSettle();
    expect(find.text('选择播放设备'), findsOneWidget);
    expect(find.text('客厅电视'), findsOneWidget);
    expect(find.text('Maokai 电视 ABCD'), findsNothing);
    expect(find.text('卧室投影仪'), findsOneWidget);
    expect(find.text('DLNA 设备'), findsNothing);
    expect(find.text('Maokai 设备'), findsNothing);
    expect(find.text('本机转码'), findsNothing);
  }

  testWidgets('details send IDs only and open remote controls', (tester) async {
    await showPicker(tester);
    await tester.tap(find.text('客厅电视'));
    await tester.pumpAndSettle();
    expect(cloud.commands.single, {
      'target': 'tv',
      'command': 'playItem',
      'serverId': 'server',
      'itemId': 'film',
    });
    expect(find.byType(RemoteControlPage), findsOneWidget);
    expect(find.byTooltip('静音'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final size in [const Size(360, 720), const Size(1440, 900)]) {
    testWidgets('same cast controls and volume on $size', (tester) async {
      void report(int level) {
        cloud.peers = {
          'tv': _peer.copyWith(
            state: RemoteState(
              status: RemoteStatus.playing,
              title: '测试片',
              rendererUdn: 'uuid:tv',
              duration: const Duration(minutes: 3),
              position: const Duration(seconds: 15),
              volume: level,
              hasNext: true,
              hasPrevious: true,
            ),
          ),
        };
        cloud.changed();
      }

      report(46);
      await showPicker(tester, size: size);
      await tester.tap(find.text('客厅电视'));
      await tester.pumpAndSettle();
      expect(find.byType(CastControls), findsOneWidget);
      expect(find.byType(Slider), findsNWidgets(2));
      expect(
        tester.getSize(find.byType(Slider).first).width,
        lessThanOrEqualTo(560),
      );
      expect(find.text('46%'), findsOneWidget);
      expect(find.text('00:15'), findsOneWidget);
      for (final action in ['上一集', '后退 10 秒', '暂停', '前进 30 秒', '下一集', '静音']) {
        await tester.tap(find.byTooltip(action));
        await tester.pump();
      }
      expect(cloud.commands.map((c) => c['command']), [
        'playItem',
        'previous',
        'seekBy',
        'toggle',
        'seekBy',
        'next',
        'setVolume',
      ]);
      expect(cloud.commands.last['volume'], 0);
      report(0);
      await tester.pump();
      expect(find.text('已静音'), findsOneWidget);
      await tester.tap(find.byTooltip('取消静音'));
      await tester.pump();
      expect(cloud.commands.last['volume'], 46);
      await tester.tap(find.text('停止播放'));
      await tester.pump();
      expect(cloud.commands.last['command'], 'stop');
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the player hands off the latest position', (tester) async {
    final playing = _Playback();
    await showPicker(tester, playing: playing);
    playing.position = const Duration(milliseconds: 20160);
    await tester.tap(find.text('客厅电视'));
    await tester.pumpAndSettle();
    expect(cloud.commands.single['positionMs'], 20160);
    expect(playing.paused, isTrue);
    expect(find.byType(RemoteControlPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'cancelled fallback resumes local playback without another command',
    (tester) async {
      final playing = _Playback();
      cloud.reject = true;
      await showPicker(tester, playing: playing);
      await tester.tap(find.byTooltip('其他投屏方式').first);
      await tester.pumpAndSettle();
      expect(find.text('本机转发'), findsOneWidget);
      expect(find.text('本机转码'), findsOneWidget);
      expect(find.text('Emby 兼容模式'), findsOneWidget);
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      await tester.tap(find.text('客厅电视'));
      await tester.pumpAndSettle();
      expect(find.text('改用本机转发？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(playing.paused, isFalse);
      expect(cloud.commands, hasLength(1));
      expect(find.byType(RemoteControlPage), findsNothing);
    },
  );
}
