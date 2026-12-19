import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/emby/uhd_account.dart';
import 'package:maokai/emby/uhd_library.dart';
import 'package:maokai/emby/uhd_usage.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/navigation.dart';
import 'package:maokai/ui/uhd_library_view.dart';
import 'package:maokai/ui/uhd_usage_view.dart';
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
      '/img/i/poster/a.jpg' => (200, null),
      '/api/v1/stream/login/code' => (loginStatus, {'token': 'uhd-session'}),
      '/api/v1/stream/traffic/me' => (trafficStatus, traffic),
      '/api/v1/stream/subscriptions/me' => (subscriptionStatus, subscription),
      '/api/v1/stream/logout' => (200, null),
      '/api/v1/stream/library/hot' ||
      '/api/v1/stream/library/calendar/items' => (
        200,
        {
          'items': [
            {
              'title': '远山',
              'type': uri.queryParameters['type'] ?? 'tv',
              'rating': 84,
              'release_year': 2026,
              'genres': [
                {'name': '冒险'},
              ],
              'tmdb_id': 123,
              'schedule': {'air_date': '2026-12-24', 'estimated': true},
            },
          ],
        },
      ),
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
  @override
  Future<void> close() async {}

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
    expect(await store.uhdAutoRoute(account), isFalse);
    await store.setUhdAutoRoute(account, true);
    expect(await store.uhdAutoRoute(account), isTrue);
    expect(await store.uhdAutoRoute(second), isFalse);
    await store.setUhdToken(account, 'private');
    expect(await store.uhdToken(second), isNull);
    await store.setUhdToken(second, 'other');
    await store.removeAccount(account);
    expect(await store.uhdAutoRoute(account), isFalse);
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

  test('budget honors the negotiated version, remaining duration and capped transcode', () {
    const item = EmbyItem(
      id: 'a',
      name: 'movie',
      type: 'Movie',
      runtimeTicks: 100000000,
      mediaSources: [
        EmbyMediaSource(id: 'a', size: 2 * _gb),
        EmbyMediaSource(id: 'b', size: 8 * _gb),
      ],
    );
    expect(
      UhdEstimate.media(item, sourceId: 'b', startTicks: 25000000).bytes,
      6 * _gb,
    );
    expect(
      UhdEstimate.media(
        item,
        source: const EmbyMediaSource(id: 'a'),
        startTicks: 50000000,
      ).bytes,
      _gb,
    );
    expect(
      UhdEstimate.media(
        item,
        transcode: true,
        bitrate: 8000000,
        startTicks: 50000000,
      ).bytes,
      5000000,
    );
    expect(UhdEstimate.media(item, transcode: true).unknown, 1);
    expect(UhdEstimate.media(item, sourceId: 'unknown').unknown, 1);
    final usage = UhdSnapshot(
      UhdTraffic({'used_bytes': 94 * _gb, 'limit_bytes': 100 * _gb}),
      null,
    );
    expect(
      UhdEstimate.media(item, sourceId: 'b').warning(usage, downloading: false),
      contains('超出剩余流量 2.00 GB'),
    );
    expect(
      UhdEstimate.media(item).warning(usage, downloading: true),
      contains('仅剩 4.00 GB'),
    );
    expect(UhdEstimate.media(item).warning(null, downloading: false), isNull);
  });

  test('season excludes queued, virtual and duplicate episodes, unknown sizes are explicit', () {
    EmbyItem episode(String id, {bool virtual = false, bool unknown = false}) =>
        EmbyItem(
          id: id,
          type: 'Episode',
          name: id,
          locationType: virtual ? 'Virtual' : null,
          mediaSources: unknown
              ? []
              : [const EmbyMediaSource(id: 's', size: 2 * _gb)],
        );
    final result = UhdEstimate.season([
      episode('a'),
      episode('b'),
      episode('b'),
      episode('c', virtual: true),
      episode('d', unknown: true),
    ], (id) => id == 'a');
    expect((result.count, result.bytes, result.unknown), (2, 2 * _gb, 1));
    expect(result.label, contains('另有 1 集'));
  });

  test(
    'diagnosis distinguishes subscriptions, transport and authentication',
    () {
      String hint(
        String code, {
        UhdSnapshot? data,
        int? status,
        bool ok = true,
      }) => uhdDiagnosis(
        code: code,
        status: status,
        snapshot: data,
        reachable: ok,
      );
      expect(
        hint(
          'network',
          data: UhdSnapshot(
            null,
            UhdSubscription({'expires_at': '2021-01-01T00:00:00Z'}),
          ),
        ),
        contains('已到期'),
      );
      expect(
        hint(
          'network',
          data: UhdSnapshot(UhdTraffic({'remaining_bytes': 0}), null),
        ),
        contains('用尽'),
      );
      expect(
        hint(
          'network',
          data: UhdSnapshot(
            UhdTraffic({
              'display_unlimited_traffic': true,
              'remaining_bytes': 0,
            }),
            null,
          ),
          ok: false,
        ),
        contains('线路未通过'),
      );
      expect(hint('http_403', status: 403), contains('播放权限'));
      expect(hint('external_resource_auth', status: 401), contains('播放节点'));
      expect(hint('http_401'), contains('Emby 登录'));
      expect(hint('proxy_auth'), contains('代理配置'));
      expect(hint('tls'), contains('证书'));
    },
  );

  test(
    'Stream discovery matches media by provider or unambiguous title and year',
    () {
      final title = UhdTitle.parse([
        {'title': '远山', 'type': 'tv', 'tmdb_id': 123, 'release_year': 2026},
      ], calendar: true).single;
      const exact = EmbyItem(
        id: 'e',
        type: 'Series',
        name: '山',
        providerIds: {'Tmdb': '123'},
      );
      const other = EmbyItem(
        id: 'o',
        type: 'Movie',
        name: '远山',
        providerIds: {'Tmdb': '123'},
      );
      const conflict = EmbyItem(
        id: 'c',
        type: 'Series',
        name: '远山',
        productionYear: 2026,
        providerIds: {'Tmdb': '321'},
      );
      const text = EmbyItem(
        id: 't',
        type: 'Series',
        name: '远山',
        productionYear: 2026,
      );
      expect(title.match([other, conflict]), isNull);
      expect(title.match([text, exact]), same(exact));
      expect(title.match([text]), same(text));
      expect(title.match([text, text]), isNull);
      expect(
        UhdTitle.parse([
          {},
          null,
          {'title': ' ', 'type': 'movie'},
        ], calendar: false),
        isEmpty,
      );
    },
  );

  for (final calendar in [false, true]) {
    testWidgets(
      'UHD library with Stream only, filters and refresh calendar=$calendar',
      (tester) async {
        await tester.binding.setSurfaceSize(
          calendar ? const Size(360, 640) : const Size(960, 540),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final controller = AppController(api, store);
        addTearDown(controller.dispose);
        final scope = BrowseScope(
          controller: controller,
          account: account,
          television: !calendar,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: maokaiTheme(television: !calendar),
            home: UhdLibraryPage(scope: scope, calendar: calendar),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('前往授权'), findsOneWidget);
        expect(server.calls, isEmpty);
        await store.setUhdToken(account, 'session');
        await tester.tap(find.byTooltip('刷新'));
        await tester.pumpAndSettle();
        expect(find.text('远山'), findsOneWidget);
        expect(find.text('★ 8.4'), findsOneWidget);
        final call = server.calls.single;
        expect(call.headers['Authorization'], 'session');
        expect(call.headers['X-Emby-Token'], isNull);
        expect(call.uri.queryParameters['mode'], 'normal');
        expect(
          call.uri.queryParameters[calendar ? 'weekday' : 'type'],
          calendar ? DateTime.now().weekday.toString() : 'movie',
        );
        if (calendar) {
          expect(find.textContaining('预计 2026-12-24'), findsOneWidget);
          final day = DateTime.now().weekday == 1 ? 2 : 1;
          await tester.tap(find.text(day == 2 ? '周二' : '周一'));
          await tester.pumpAndSettle();
          expect(server.calls.last.uri.queryParameters['weekday'], '$day');
        } else {
          await tester.tap(find.text('剧集'));
          await tester.pumpAndSettle();
          expect(server.calls.last.uri.queryParameters['type'], 'tv');
        }
        await tester.tap(find.text('动漫'));
        await tester.pumpAndSettle();
        expect(server.calls.last.uri.queryParameters['mode'], 'anime');
      },
    );
  }

  testWidgets('low budget defaults to cancel and can explicitly continue', (
    tester,
  ) async {
    final controller = AppController(api, store);
    addTearDown(controller.dispose);
    await store.setUhdToken(account, 'session');
    bool? decision;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => decision = await checkUhdUsage(
                context,
                controller,
                account,
                const UhdEstimate(8 * _gb),
              ),
              child: const Text('play'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('play'));
    await tester.pumpAndSettle();
    expect(find.textContaining('超出剩余流量 3.00 GB'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(decision, isFalse);
    await tester.tap(find.text('play'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续播放'));
    await tester.pumpAndSettle();
    expect(decision, isTrue);
  });

  test('UHD library posters stay anonymous and strictly same-origin', () async {
    for (final address in [
      'https://elsewhere.test/img/i/b',
      '/api/v1/stream/traffic/me',
      '/img/i/a?access=secret',
      '//v1.uhdnow.com/img/i/other',
    ]) {
      expect(await api.uhd.poster(route, address), isNull);
    }
    expect(server.calls, isEmpty);
    expect(await api.uhd.poster(route, '/img/i/poster/a.jpg'), isNotNull);
    final headers = server.calls.single.headers;
    expect(headers.keys, unorderedEquals(['Accept', 'User-Agent']));
  });
}
