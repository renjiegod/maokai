import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/emby/uhd_account.dart';
import 'package:maokai/ui/theme.dart';
import 'package:maokai/ui/uhd_account_view.dart';
import 'package:material_ui/material_ui.dart';

const _gb = 1 << 30;

EmbyAccount _account([String id = 'one']) => EmbyAccount(
  serverId: 'uhd',
  userId: id,
  serverName: 'UHD',
  userName: id,
  token: 'emby-$id',
  route: EmbyRoute(baseUri: Uri.parse('https://smart.uhdnow.com/emby/')),
  deviceId: 'device',
);

class _Server implements EmbyTransport {
  final calls =
      <
        ({
          Uri uri,
          String method,
          Map<String, String> headers,
          Uint8List? body,
          EmbyRoute route,
        })
      >[];
  int trafficStatus = 200;
  int subscriptionStatus = 200;
  int loginStatus = 200;
  bool ok = true;
  Object traffic = {
    'used_bytes': 95 * _gb,
    'limit_bytes': 100 * _gb,
    'updated_at': '2026-12-02T10:01:30Z',
  };
  Object subscription = {
    'plan': {'name': 'Global', 'login_device_limit': 5},
    'expires_at': '2031-03-30T00:00:00Z',
    'renew_day': 12,
    'allow_download': false,
    'auto_renew': false,
    'active_video_delivery_limit': 2,
  };

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    calls.add((
      uri: uri,
      method: method,
      headers: headers,
      body: body,
      route: route,
    ));
    final (status, data) = switch (uri.path) {
      '/api/v1/stream/login/code' => (loginStatus, {'token': 'uhd-session'}),
      '/api/v1/stream/traffic/me' => (trafficStatus, traffic),
      '/api/v1/stream/subscriptions/me' => (subscriptionStatus, subscription),
      '/api/v1/stream/logout' => (200, null),
      '/emby/System/Ext/ServerDomains' => (
        200,
        [
          {'url': 'https://v1.uhdgo.com', 'name': '备用'},
          {'url': 'https://v1.uhdgo.com/emby/', 'name': '备用'},
          {'url': 'https://v1.uhdnow.com.other.test/'},
          {'url': 'http://smart.uhdnow.com'},
          {'url': 'https://smart.uhdnow.com?key=bad'},
          {'url': 'https://smart.uhdnow.com/other'},
          {'url': 'https://v1.uhdnow.com:8443'},
        ],
      ),
      _ => throw StateError('unexpected endpoint'),
    };
    return EmbyTransportResponse(
      statusCode: status,
      headers: const {
        'location': ['https://untrusted.test/'],
      },
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({'data': data, 'ok': ok, 'msg': 'private-server-text'}),
        ),
      ),
    );
  }

  @override
  void close() {}
}

class _LocalStore extends Fake implements EmbyStore {
  String? token;
  @override
  Future<String?> uhdToken(EmbyAccount account) async => token;
  @override
  Future<void> setUhdToken(EmbyAccount account, String? value) async =>
      token = value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Server server;
  late EmbyApi api;
  late EmbyStore store;
  final account = _account();
  final route = account.route;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    server = _Server();
    api = EmbyApi(transport: server);
    store = _LocalStore();
    addTearDown(api.close);
  });

  test(
    'UHD account actions are restricted to exact HTTPS Emby origins',
    () async {
      for (final host in [
        'smart.uhdnow.com',
        'v1.uhdgo.com',
        'v1.uhdnow.com',
      ]) {
        expect(supportsUhdAccount(Uri.https(host, '/emby/')), isTrue);
      }
      for (final bad in [
        'http://smart.uhdnow.com/emby/',
        'https://v1.uhdgo.com:1234/emby/',
        'https://smart.uhdnow.com.example/emby/',
        'https://v1.uhdnow.com/other/',
        'https://x@v1.uhdgo.com/emby/',
        'https://smart.uhdnow.com/emby/?a=b',
        'https://v1.uhdgo.com/emby/#x',
        'https://emby.example.test/emby/',
      ]) {
        final badRoute = EmbyRoute(baseUri: Uri.parse(bad));
        expect(supportsUhdAccount(badRoute.baseUri), isFalse);
        await expectLater(
          api.uhd.login(badRoute, '01234567'),
          throwsA(isA<UhdFailure>()),
        );
        await expectLater(
          api.uhd.fetch(badRoute, 'secret'),
          throwsA(isA<UhdFailure>()),
        );
      }
      expect(server.calls, isEmpty);
    },
  );

  test('code preserves zeroes, sessions use only Stream headers on the selected proxy', () async {
    const proxy = EmbyProxy(host: 'localhost', port: 8090);
    final proxied = EmbyRoute(baseUri: route.baseUri, proxy: proxy);
    await expectLater(api.uhd.login(route, '1234'), throwsA(isA<UhdFailure>()));
    final token = await api.uhd.login(proxied, '01234567');
    final result = await api.uhd.fetch(proxied, token);
    await api.uhd.logout(proxied, token);
    expect(server.calls.length, 4);
    final login = server.calls.first;
    expect(login.method, 'POST');
    expect(login.headers.containsKey('Authorization'), isFalse);
    expect(jsonDecode(utf8.decode(login.body!)), {'code': '01234567'});
    for (final call in server.calls) {
      expect(call.uri.origin, route.baseUri.origin);
      expect(call.uri.hasQuery, isFalse);
      expect(call.route.allows(call.uri), isTrue);
      expect(call.route.proxy, same(proxy));
      expect(call.headers.containsKey('X-Emby-Token'), isFalse);
    }
    for (final call in server.calls.skip(1)) {
      expect(call.headers['Authorization'], 'uhd-session');
      expect(call.body, isNull);
    }
    expect(server.calls.last.method, 'POST');
    expect(result.remaining, 5 * _gb);
    expect(result.fractionLeft, 0.05);
    expect(result.traffic?.updated?.isUtc, isFalse);
    expect(result.subscription?.name, 'Global');
    expect(result.subscription?.downloads, isFalse);
  });

  test('partial failures, overages, server overrides, malformed and unlimited quota', () async {
    Future<UhdSnapshot> read() => api.uhd.fetch(route, 'token');
    server.subscriptionStatus = 503;
    expect((await read()).remaining, 5 * _gb);
    server.traffic = {'used_bytes': '105', 'limit_bytes': 100};
    expect((await read()).remaining, 0);
    server.traffic = {
      'used_bytes': 105,
      'limit_bytes': 100,
      'remaining_bytes': 20,
    };
    expect((await read()).fractionLeft, 0.2);
    server.traffic = {'used_bytes': -5, 'limit_bytes': 0};
    expect((await read()).remaining, isNull);
    server.traffic = {
      'used_bytes': 0,
      'limit_bytes': 0,
      'display_unlimited_traffic': true,
    };
    final unlimited = await read();
    expect(unlimited.unlimited, isTrue);
    expect(unlimited.fractionLeft, isNull);
    expect(unlimited.remaining, isNull);
    server.trafficStatus = 500;
    server.subscriptionStatus = 200;
    final partial = await read();
    expect(partial.remaining, isNull);
    expect(partial.subscription?.streams, 2);
    expect(partial.traffic, isNull);
    server.trafficStatus = 200;
    server.traffic = {'used_bytes': 12};
    server.subscription = {
      'traffic_limit_bytes': 100,
      'plan': {'traffic_limit': 1},
    };
    expect((await read()).remaining, 88);
    server.subscription = {
      'plan': {'traffic_limit': 1},
    };
    expect((await read()).remaining, isNull);
  });

  test(
    'redirection and business errors do not expose server text or retry a code',
    () async {
      for (final status in [302, 401, 429, 200]) {
        server.loginStatus = status;
        server.ok = false;
        await expectLater(
          api.uhd.login(route, '00112233'),
          throwsA(
            isA<UhdFailure>().having(
              (e) => e.message,
              'message',
              isNot(
                anyOf(contains('00112233'), contains('private-server-text')),
              ),
            ),
          ),
        );
      }
      expect(server.calls.length, 4);
    },
  );

  test('UHD line import deduplicates and filters before probing, uses Emby headers only', () async {
    final choices = await api.uhdDomains(account);
    expect(choices, {Uri.parse('https://v1.uhdgo.com/emby/'): '备用'});
    expect(server.calls.single.headers['X-Emby-Token'], account.token);
    expect(server.calls.single.headers.containsKey('Authorization'), isFalse);
    server.ok = false;
    await expectLater(api.uhdDomains(account), throwsA(isA<EmbyException>()));
  });

  test('removal clears only this account’s local Stream session', () async {
    store = EmbyStore(executor: NativeDatabase.memory());
    addTearDown(store.close);
    await store.saveAccount(account);
    final second = _account('two');
    await store.saveAccount(second);
    await store.setUhdToken(account, 'private');
    expect(await store.uhdToken(second), isNull);
    await store.setUhdToken(second, 'other');
    await store.removeAccount(account);
    expect(await store.uhdToken(account), isNull);
    expect(await store.uhdToken(second), 'other');
    await expectLater(
      store.setUhdToken(account, 'stale'),
      throwsA(isA<EmbyException>()),
    );
  });

  Widget page({bool tv = false}) => MaterialApp(
    theme: maokaiTheme(television: tv),
    home: UhdAccountPage(
      account: account,
      client: api.uhd,
      store: store,
      television: tv,
    ),
  );

  testWidgets('phone authorizes, shows low quota, refreshes and unlinks', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(server.calls, isEmpty);
    await tester.tap(find.text('输入登录码'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    await tester.enterText(find.byType(TextField), '0123 4567');
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('剩余 5.00 GB'), findsOneWidget);
    expect(find.text('已用 95.00 GB'), findsOneWidget);
    expect(find.textContaining('剩余不足'), findsOneWidget);
    expect(find.text('每月 12 日'), findsOneWidget);
    expect(find.text('5 台'), findsOneWidget);
    expect(find.text('不允许'), findsOneWidget);
    server.traffic = {'display_unlimited_traffic': true, 'used_bytes': 0};
    await tester.ensureVisible(find.text('刷新'));
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('不限流量'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.ensureVisible(find.text('解除授权'));
    await tester.tap(find.text('解除授权'));
    await tester.pumpAndSettle();
    expect(find.text('输入登录码'), findsOneWidget);
    expect(await store.uhdToken(account), isNull);
    expect(server.calls.last.uri.path, endsWith('/logout'));
  });

  testWidgets(
    'expired session returns to code entry on TV without Emby signout',
    (tester) async {
      await store.setUhdToken(account, 'old');
      server.trafficStatus = server.subscriptionStatus = 401;
      await tester.pumpWidget(page(tv: true));
      await tester.pumpAndSettle();
      expect(find.textContaining('授权已失效'), findsOneWidget);
      expect(await store.uhdToken(account), isNull);
      expect(find.text('打开 UHDNow 官网'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(
        server.calls.every((c) => c.uri.path.startsWith('/api/v1/stream/')),
        isTrue,
      );
    },
  );
}
