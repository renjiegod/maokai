import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/downloads/download_manager.dart';
import 'package:maokai/downloads/download_repository.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

const fixtureItems = [
  EmbyItem(id: 'first', name: '影片甲', type: 'Movie'),
  EmbyItem(id: 'second', name: '影片乙', type: 'Movie'),
];

final fixtureAccount = EmbyAccount(
  serverId: 'fixture-server',
  userId: 'fixture-user',
  serverName: '家庭媒体库',
  userName: 'Fixture',
  token: 'fixture-token',
  deviceId: 'fixture-device',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example.com/emby')),
);

class FixtureApi extends EmbyApi {
  FixtureApi() : super(diagnostics: DiagnosticLog());

  String? testedAddress;
  EmbyProxy? testedProxy;
  final routeProbes =
      <({EmbyRoute route, CancelToken? token, Completer<Duration> result})>[];

  @override
  Future<Duration> measureRoute(
    EmbyRoute route, {
    required String serverId,
    CancelToken? cancelToken,
  }) {
    expect(serverId, fixtureAccount.serverId);
    final result = Completer<Duration>();
    routeProbes.add((route: route, token: cancelToken, result: result));
    return result.future;
  }

  @override
  Future<EmbyServer> probe(
    String url, {
    EmbyProxy? proxy,
    CancelToken? cancelToken,
  }) async {
    testedAddress = url;
    testedProxy = proxy;
    return EmbyServer(
      route: EmbyRoute(baseUri: Uri.parse(url), proxy: proxy),
      id: fixtureAccount.serverId,
      name: fixtureAccount.serverName,
      version: '4.10.2.0',
    );
  }

  @override
  Future<List<EmbyItem>> resume(
    EmbyAccount account, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<List<EmbyItem>> latest(
    EmbyAccount account, {
    String? parentId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => fixtureItems;

  @override
  Future<List<EmbyItem>> views(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<List<EmbyItem>> nextUp(
    EmbyAccount account, {
    String? seriesId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<List<EmbyItem>> similar(
    EmbyAccount account,
    String itemId, {
    int limit = 16,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<EmbyPage> browse(
    EmbyAccount account,
    EmbyQuery query, {
    int startIndex = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) async => const EmbyPage([], total: 0);

  @override
  Future<EmbyItem> detail(
    EmbyAccount account,
    String itemId, {
    CancelToken? cancelToken,
  }) async => fixtureItems.firstWhere((item) => item.id == itemId);

  @override
  Future<Uint8List?> image(
    EmbyAccount account,
    EmbyItem item, {
    String type = 'Primary',
    int width = 320,
    CancelToken? cancelToken,
  }) async => null;
}

class FixtureStore extends Fake implements EmbyStore {
  FixtureStore({this.savedRoutes = const []});

  final List<EmbyRoute> savedRoutes;
  EmbyAccount? selected;

  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => savedRoutes;

  @override
  Future<void> setActive(EmbyAccount account) async => selected = account;

  @override
  Future<List<EmbyAccount>> accounts() async => [?selected];

  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> close() async {}
}

AppController fixtureController(FixtureApi api, FixtureStore store) =>
    AppController(
      api,
      store,
      downloads: DownloadManager(
        api: api,
        repository: MemoryDownloadRepository(),
        accountFor: (_) => fixtureAccount,
        observeLifecycle: false,
      ),
    );

void configureTelevision(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1100, 760);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

class _UhdApi extends FixtureApi {
  @override
  Future<Map<Uri, String>> uhdDomains(EmbyAccount account) async => {
    account.route.baseUri: '已保存线路',
    Uri.parse('https://v1.uhdgo.com/emby/'): '国际备用',
  };
}

class _UhdStore extends FixtureStore {
  _UhdStore(EmbyRoute route) : super(savedRoutes: [route]);

  bool enabled = false;
  @override
  Future<bool> uhdAutoRoute(EmbyAccount account) async => enabled;

  @override
  Future<void> setUhdAutoRoute(EmbyAccount account, bool value) async {
    enabled = value;
  }

  @override
  Future<void> saveRoute(EmbyAccount account, EmbyServer server) async {
    expect(server.id, account.serverId);
    savedRoutes.add(server.route);
  }
}

void main() {
  testWidgets(
    'UHD settings add only the selected verified line without switching',
    (tester) async {
      configureTelevision(tester);
      final route = EmbyRoute(
        baseUri: Uri.parse('https://smart.uhdnow.com/emby/'),
        proxy: const EmbyProxy(host: 'localhost', port: 7897),
      );
      final account = fixtureAccount.withRoute(route);
      final api = _UhdApi();
      final store = _UhdStore(route);
      final controller = fixtureController(api, store)
        ..loading = false
        ..account = account
        ..accounts = [account];
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appControllerProvider.overrideWithValue(controller)],
          child: const MaokaiApp(television: true),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('UHD 热榜'), findsOneWidget);
      expect(find.text('追剧日历'), findsOneWidget);
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.text('UHDNow 流量与套餐'), findsOneWidget);
      final fetch = find.text('获取 UHDNow 官方线路');
      await tester.ensureVisible(fetch);
      await tester.pumpAndSettle();
      await tester.tap(fetch);
      await tester.pumpAndSettle();
      expect(find.text('已保存线路'), findsNothing);
      expect(find.text('国际备用'), findsOneWidget);
      expect(api.testedAddress, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(api.testedAddress, 'https://v1.uhdgo.com/emby/');
      expect(api.testedProxy, same(route.proxy));
      expect(store.savedRoutes, hasLength(2));
      final toggle = find.text('UHDNow 起播自动选线');
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(store.enabled, isTrue);
      expect(controller.account, same(account));
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'settings probes the saved routes independently and stays open after switching',
    (tester) async {
      configureTelevision(tester);
      final direct = fixtureAccount.route;
      final proxy = EmbyRoute(
        baseUri: direct.baseUri,
        proxy: const EmbyProxy(host: '192.168.50.20', port: 7897),
      );
      final slow = EmbyRoute(
        baseUri: Uri.parse('https://slow.example.com/emby/'),
      );
      final api = FixtureApi();
      final store = FixtureStore(savedRoutes: [direct, proxy, slow]);
      final controller = fixtureController(api, store)
        ..loading = false
        ..account = fixtureAccount
        ..accounts = [fixtureAccount];
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appControllerProvider.overrideWithValue(controller)],
          child: const MaokaiApp(television: true),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();

      expect(find.text('UHDNow 流量与套餐'), findsNothing);
      expect(find.text('获取 UHDNow 官方线路'), findsNothing);
      Finder tile(String label) =>
          find.ancestor(of: find.text(label), matching: find.byType(ListTile));
      final proxyTile = tile('HTTP 代理 · 192.168.50.20:7897');
      expect(api.routeProbes.map((probe) => probe.route), [
        direct,
        proxy,
        slow,
      ]);
      expect(find.text('检测中…'), findsNWidgets(3));
      api.routeProbes[1].result.complete(const Duration(milliseconds: 37));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: proxyTile, matching: find.text('37 ms')),
        findsOneWidget,
      );
      expect(find.text('检测中…'), findsNWidgets(2));

      await tester.ensureVisible(proxyTile);
      await tester.tap(proxyTile);
      await tester.pumpAndSettle();
      expect(store.selected!.route, proxy);
      expect(controller.account!.route, proxy);
      expect(tester.widget<ListTile>(proxyTile).selected, isTrue);
      expect(find.text('连接线路'), findsOneWidget);

      api.routeProbes[0].result.complete(const Duration(milliseconds: 61));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('超时'), findsOneWidget);
      expect(api.routeProbes[2].token!.isCancelled, isTrue);

      final refresh = find.text('检测延时');
      await tester.ensureVisible(refresh);
      await tester.pumpAndSettle();
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(api.routeProbes, hasLength(6));
      expect(find.text('37 ms'), findsNothing);
      api.routeProbes[2].result.complete(const Duration(milliseconds: 200));
      api.routeProbes[3].result.completeError(
        const EmbyException(EmbyErrorKind.wrongServer, 'wrong server'),
      );
      api.routeProbes[4].result.complete(const Duration(milliseconds: 48));
      api.routeProbes[5].result.completeError(
        const EmbyException(EmbyErrorKind.network, 'unreachable'),
      );
      await tester.pumpAndSettle();
      expect(find.text('200 ms'), findsNothing);
      expect(find.text('服务器不匹配'), findsOneWidget);
      expect(tester.widget<ListTile>(tile('直连').first).onTap, isNull);
      expect(find.text('48 ms'), findsOneWidget);
      expect(find.text('不可用'), findsOneWidget);
    },
  );

  testWidgets(
    'TV form uses D-pad between editor dialogs and probes the Clash endpoint',
    (tester) async {
      configureTelevision(tester);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => null,
      );
      final api = FixtureApi();
      final controller = fixtureController(api, FixtureStore())
        ..loading = false;
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appControllerProvider.overrideWithValue(controller)],
          child: const MaokaiApp(television: true),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      Future<void> enter(String label, String value) async {
        expect(
          Focus.of(tester.element(find.text(label))).hasPrimaryFocus,
          isTrue,
        );
        await press(LogicalKeyboardKey.select);
        expect(find.widgetWithText(AlertDialog, label), findsOneWidget);
        await tester.enterText(find.byType(TextField), value);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(
          Focus.of(tester.element(find.text(label))).hasPrimaryFocus,
          isTrue,
        );
      }

      await enter('服务器地址', 'https://emby.example.com');
      await press(LogicalKeyboardKey.arrowDown);
      await enter('Emby 用户名', 'fixture');
      await press(LogicalKeyboardKey.arrowDown);
      await enter('Emby 密码', 'example');
      await press(LogicalKeyboardKey.arrowDown);
      bool focused(String label) =>
          Focus.of(tester.element(find.text(label))).hasPrimaryFocus;
      // Down from the proxy switch goes to 登录, the first button.
      await press(LogicalKeyboardKey.arrowDown);
      expect(focused('登录'), isTrue);
      await press(LogicalKeyboardKey.arrowUp);
      expect(focused('使用 HTTP 代理'), isTrue);
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowDown);
      await enter('电脑局域网 IP', '192.168.50.20');

      final testButton = find.text('测试连接');
      await tester.ensureVisible(testButton);
      await tester.tap(testButton);
      await tester.pumpAndSettle();
      expect(api.testedAddress, isNull);
      expect(find.text('请填写 Clash 显示的 HTTP 或 Mixed 端口。'), findsOneWidget);

      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      final errorDetails = find.text('错误详情');
      await tester.ensureVisible(errorDetails);
      await tester.tap(errorDetails);
      await tester.pumpAndSettle();
      final details = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .data!;
      final id = RegExp(r'诊断编号 · ([a-f0-9-]+)').firstMatch(details)!.group(1);
      expect(details, contains('错误码 · invalidInput'));
      await tester.tap(find.text('复制错误和日志'));
      await tester.pumpAndSettle();
      expect(clipboard, contains('"id":"$id"'));
      expect(clipboard, contains('操作 · 测试 Emby 连接'));

      final port = find.text('HTTP 或 Mixed 端口');
      await tester.ensureVisible(port);
      await tester.tap(port);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '7897');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.ensureVisible(testButton);
      await tester.tap(testButton);
      await tester.pumpAndSettle();
      expect(api.testedAddress, 'https://emby.example.com');
      expect(api.testedProxy?.host, '192.168.50.20');
      expect(api.testedProxy?.port, 7897);
      expect(find.text('已连接 家庭媒体库 · Emby 4.10.2.0'), findsOneWidget);
    },
  );

  testWidgets(
    'TV select opens film details and Back restores the same poster focus',
    (tester) async {
      configureTelevision(tester);
      final controller = fixtureController(FixtureApi(), FixtureStore())
        ..loading = false
        ..account = fixtureAccount
        ..accounts = [fixtureAccount];
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appControllerProvider.overrideWithValue(controller)],
          child: const MaokaiApp(television: true),
        ),
      );
      await tester.pumpAndSettle();

      Finder titleInPoster(String title) => find.descendant(
        of: find.byWidgetPredicate(
          (widget) => widget is FocusCard && widget.label == title,
        ),
        matching: find.text(title),
      );

      final first = titleInPoster('影片甲');
      final second = titleInPoster('影片乙');
      await tester.ensureVisible(first);
      Focus.of(tester.element(first)).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(Focus.of(tester.element(second)).hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('影片详情'), findsOneWidget);
      expect(find.text('影片乙'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(Focus.of(tester.element(second)).hasPrimaryFocus, isTrue);
    },
  );
}
