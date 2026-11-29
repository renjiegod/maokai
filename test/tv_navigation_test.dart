import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
  String? testedAddress;
  EmbyProxy? testedProxy;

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
  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> close() async {}
}

void configureTelevision(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1100, 760);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

void main() {
  testWidgets(
    'TV form uses D-pad between editor dialogs and probes the Clash endpoint',
    (tester) async {
      configureTelevision(tester);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => null,
      );
      final api = FixtureApi();
      final controller = AppController(api, FixtureStore())..loading = false;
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
      final controller = AppController(FixtureApi(), FixtureStore())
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
