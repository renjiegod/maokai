import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/network/global_proxy.dart';
import 'package:maokai/playback/direct_media.dart';
import 'package:maokai/playback/playback_controller.dart';
import 'package:maokai/playback/playback_plan.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/player_page.dart';
import 'package:maokai/playback/session_reporter.dart';
import 'package:maokai/playback/uhd_routes.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:material_ui/material_ui.dart';

final account = EmbyAccount(
  serverId: 'test-server',
  userId: 'user',
  serverName: 'Emby Test',
  userName: 'Test Viewer',
  token: 'test-only-token',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/outer/emby')),
  deviceId: 'test-device',
);
const movie = EmbyItem(id: 'movie', name: 'Sample', type: 'Movie');
final alternateRoute = EmbyRoute(
  baseUri: Uri.parse('https://alternate.example/emby/'),
  proxy: const EmbyProxy(host: '192.168.1.20', port: 7897),
);

const original = EmbyMediaSource(
  id: 'original',
  name: 'HEVC',
  bitrate: 12000000,
  supportsDirectPlay: true,
);
const transcode = EmbyMediaSource(
  id: 'convert',
  supportsTranscoding: true,
  transcodingUrl: '/emby/Videos/movie/master.m3u8?PlaySessionId=wire-session',
  streams: [
    EmbyMediaStream(
      index: 4,
      type: 'Subtitle',
      codec: 'srt',
      isExternal: true,
      deliveryMethod: 'External',
      deliveryUrl: '/Videos/movie/convert/Subtitles/4/Stream.srt',
    ),
    EmbyMediaStream(
      index: 5,
      type: 'Subtitle',
      codec: 'srt',
      isExternal: true,
      deliveryUrl: 'https://other.example/track.srt',
    ),
  ],
);

void main() {
  group('automatic Emby routes', () {
    final slow = EmbyRoute(baseUri: Uri.parse('https://slow.example/emby/'));
    final invalid = EmbyRoute(
      baseUri: Uri.parse('https://wrong.example/emby/'),
    );
    const at = Duration(seconds: 48);
    late _Engine engine;
    late _RouteStore store;
    late _RouteApi api;
    late PlaybackController player;

    Future<void> start(
      WidgetTester tester, {
      DirectPlayback? direct,
      EmbyRoute? initial,
    }) async {
      engine = _Engine();
      store = _RouteStore([account.route, slow, invalid, alternateRoute]);
      api = _RouteApi()
        ..delays[slow] = const Duration(milliseconds: 400)
        ..wrong = invalid;
      player = PlaybackController(
        api: api,
        store: store,
        account: initial == null ? account : account.withRoute(initial),
        engine: engine,
        item: movie,
        queue: const [],
        originalOnly: true,
        bitrate: null,
        clock: tester.binding.clock.now,
        direct: direct,
      );
      addTearDown(() {
        player.dispose();
        api.close();
      });
      await player.begin(resume: false);
    }

    Future<void> finish(WidgetTester tester) async {
      final closed = player.close();
      // StreamSubscription.cancel completes on the real event loop.
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      await closed;
    }

    Future<void> emit(
      WidgetTester tester,
      EngineState state, {
      String? code,
      int? status,
      String? resource,
      Duration position = at,
    }) async {
      engine.events.add(
        PlayerSnapshot(
          generation: engine.opens.last.generation,
          state: state,
          position: position,
          duration: const Duration(minutes: 10),
          firstFrame: code == null,
          errorCode: code,
          errorStatus: status,
          errorDetails: {'resource': ?resource},
        ),
      );
      await tester.pump();
    }

    testWidgets(
      'sustained buffering chooses the fastest verified route once and resumes the same source',
      (tester) async {
        await start(tester);
        await emit(tester, EngineState.playing);
        await tester.pump(const Duration(minutes: 1));
        await emit(tester, EngineState.buffering);
        await tester.pump(const Duration(seconds: 7));
        await emit(tester, EngineState.buffering);
        expect(api.measured, isEmpty);
        await tester.pump(const Duration(seconds: 1));
        expect(api.measured, [slow, invalid, alternateRoute]);
        expect(engine.opens, hasLength(2));
        final resumed = engine.opens.last;
        expect(resumed.route, same(alternateRoute));
        expect(resumed.url.queryParameters['MediaSourceId'], original.id);
        expect(resumed.position, at);
        expect(resumed.diagnosticId, engine.opens.first.diagnosticId);
        expect(resumed.playWhenReady, isTrue);
        expect(store.selected, isNull);
        expect(player.autoRoute, isTrue);
        await finish(tester);
      },
    );

    testWidgets(
      'short pauses do not switch, repeated rebuffering shortens the deadline',
      (tester) async {
        await start(tester);
        await emit(tester, EngineState.paused);
        await emit(tester, EngineState.buffering);
        await tester.pump(const Duration(seconds: 12));
        for (var i = 0; i < 3; i++) {
          await emit(tester, EngineState.playing);
          await emit(tester, EngineState.buffering);
          await tester.pump(const Duration(seconds: 2));
          expect(api.measured, isEmpty);
        }
        await tester.pump(const Duration(seconds: 1));
        expect(engine.opens.last.route, same(alternateRoute));
        await finish(tester);
      },
    );

    testWidgets(
      'network loss preserves position and exhausts each route before retrying in place',
      (tester) async {
        await start(tester);
        await emit(tester, EngineState.playing);
        for (final route in [alternateRoute, slow, slow]) {
          await emit(
            tester,
            EngineState.error,
            code: 'network_timeout',
            position: Duration.zero,
          );
          expect(engine.opens.last.route, same(route));
          expect(engine.opens.last.position, at);
        }
        await emit(tester, EngineState.error, code: 'network_timeout');
        expect(engine.opens, hasLength(4));
        expect(player.error?.code, 'network_timeout');
        expect(api.measured, isNot(contains(account.route)));
        expect(
          api.measured.where((route) => route == alternateRoute),
          hasLength(1),
        );
        await finish(tester);
      },
    );

    final smart = EmbyRoute(
      baseUri: Uri.parse('https://smart.uhdnow.com/emby/'),
    );
    final global = EmbyRoute(baseUri: Uri.parse('https://v1.uhdnow.com/emby/'));
    final independent = EmbyRoute(
      baseUri: Uri.parse('https://v1.uhdgo.com/emby/'),
    );

    testWidgets(
      'UHD startup chooses a verified fast route, learns failures and expires them',
      (tester) async {
        final who = account.withRoute(smart);
        final policy = UhdRoutes(clock: tester.binding.clock.now);
        api = _RouteApi()
          ..wrong = independent
          ..delays[smart] = const Duration(milliseconds: 450);
        store = _RouteStore([
          smart,
          global,
          independent,
          alternateRoute,
          global,
        ]);
        addTearDown(api.close);
        Future<EmbyRoute?> pick() =>
            policy.preferred(who, store, api, globalProxy, CancelToken());
        expect(await pick(), isNull);
        expect(api.measured, isEmpty);
        store.automatic = true;
        expect(await pick(), same(global));
        expect(api.measured, [smart, global, independent]);
        policy.record(who, global, firstFrameMs: 5200);
        expect(await pick(), isNull);
        policy.record(who, global, firstFrameMs: 400);
        expect(await pick(), same(global));
        policy.record(who, global);
        expect(await pick(), isNull);
        await tester.pump(const Duration(minutes: 16));
        expect(await pick(), same(global));
        api.delays[smart] = const Duration(milliseconds: 40);
        expect(await pick(), isNull);
        api.block = Completer<void>();
        final pending = pick();
        await tester.pump(const Duration(milliseconds: 1500));
        expect(await pending, isNull);
        expect(api.token!.isCancelled, isTrue);
        api.block!.complete();
      },
    );

    testWidgets(
      'startup selection stays local, budget checks the negotiated source before opening',
      (tester) async {
        engine = _Engine();
        store = _RouteStore([smart, global])..automatic = true;
        api = _RouteApi()..delays[smart] = const Duration(milliseconds: 500);
        final checked = <String>[];
        player = PlaybackController(
          api: api,
          store: store,
          account: account.withRoute(smart),
          engine: engine,
          item: movie,
          queue: const [],
          originalOnly: true,
          bitrate: null,
          uhdRoutes: UhdRoutes(),
          checkUhdBudget: (who, estimate, quota, current) async {
            expect(current(), isTrue);
            expect(who.route, same(global));
            expect(estimate.bytes, 3456);
            expect(engine.opens, isEmpty);
            checked.add(player.item.id);
            return true;
          },
        );
        addTearDown(() {
          player.dispose();
          api.close();
        });
        await player.begin(resume: false);
        expect(checked, [movie.id]);
        expect(engine.opens.single.route, same(global));
        expect(store.selected, isNull);
        await player.retry();
        expect(checked, [movie.id]);
        await finish(tester);
      },
    );

    testWidgets(
      'manual playback bypasses automatic probes and declined budget never opens media',
      (tester) async {
        engine = _Engine();
        store = _RouteStore([smart, global])..automatic = true;
        api = _RouteApi();
        var checked = false;
        player = PlaybackController(
          api: api,
          store: store,
          account: account.withRoute(smart),
          engine: engine,
          item: movie,
          queue: const [],
          originalOnly: true,
          bitrate: null,
          autoRoute: false,
          uhdRoutes: UhdRoutes(),
          checkUhdBudget: (who, estimate, quota, current) async {
            checked = true;
            return false;
          },
        );
        addTearDown(() {
          player.dispose();
          api.close();
        });
        await player.begin(resume: false);
        expect(api.measured, isEmpty);
        expect(checked, isTrue);
        expect(engine.opens, isEmpty);
        await finish(tester);
      },
    );

    testWidgets(
      'UHD video 401 changes gateways once per verified route, retaining the seek',
      (tester) async {
        await start(tester, initial: smart);
        store.savedRoutes.addAll([smart, global, independent]);
        api.delays[independent] = const Duration(seconds: 1);
        const resume = Duration(milliseconds: 128942);
        await emit(tester, EngineState.playing, position: resume);
        Future<void> rejected() => emit(
          tester,
          EngineState.error,
          code: 'external_resource_auth',
          status: 401,
          resource: 'media',
          position: Duration.zero,
        );
        for (final expected in [independent, global]) {
          await rejected();
          expect(player.error, isNull);
          final opened = engine.opens.last;
          expect(opened.route, same(expected));
          expect(opened.position, resume);
          expect(opened.url.queryParameters['MediaSourceId'], original.id);
          expect(opened.diagnosticId, engine.opens.first.diagnosticId);
          expect(opened.playWhenReady, isTrue);
        }
        await rejected();
        expect(engine.opens, hasLength(3));
        expect(api.measured, [global, independent, global]);
        expect(player.error?.code, 'external_resource_auth');
        expect(player.error?.statusCode, 401);
        expect(store.selected, isNull);
        await finish(tester);
      },
    );

    testWidgets('UHD subtitle rejection does not switch the video route', (
      tester,
    ) async {
      await start(tester, initial: smart);
      store.savedRoutes.add(independent);
      await emit(
        tester,
        EngineState.error,
        code: 'external_resource_auth',
        status: 401,
        resource: 'subtitle',
      );
      expect(api.measured, isEmpty);
      expect(engine.opens, hasLength(1));
      await finish(tester);
    });

    for (final (code, status, automatic) in [
      ('external_resource_auth', 401, false),
      ('external_resource_auth', 403, true),
      ('http_401', 401, true),
    ]) {
      testWidgets(
        'UHD keeps the selected route for $code $status auto=$automatic',
        (tester) async {
          await start(tester, initial: smart);
          store.savedRoutes.add(independent);
          player.setAutoRoute(automatic);
          await emit(tester, EngineState.error, code: code, status: status);
          expect(api.measured, isEmpty);
          expect(engine.opens, hasLength(1));
          expect(player.error?.code, code);
          await finish(tester);
        },
      );
    }

    testWidgets(
      'UHD never sends playback to a saved route with a different server ID',
      (tester) async {
        await start(tester, initial: smart);
        store.savedRoutes.add(independent);
        api.wrong = independent;
        await emit(
          tester,
          EngineState.error,
          code: 'external_resource_auth',
          status: 401,
        );
        expect(api.measured, [independent]);
        expect(engine.opens, hasLength(1));
        expect(player.error?.statusCode, 401);
        await finish(tester);
      },
    );

    testWidgets('a healthy minute makes a recovered route eligible again', (
      tester,
    ) async {
      await start(tester);
      store.savedRoutes.remove(slow);
      await emit(tester, EngineState.error, code: 'network');
      expect(player.account.route, same(alternateRoute));
      await emit(tester, EngineState.playing);
      await tester.pump(const Duration(minutes: 1));
      await emit(
        tester,
        EngineState.playing,
        position: at + const Duration(minutes: 1),
      );
      await emit(tester, EngineState.error, code: 'network');
      expect(player.account.route, same(account.route));
      await finish(tester);
    });

    for (final action in ['resume', 'manual', 'pause', 'disable', 'close']) {
      testWidgets('$action supersedes an in-flight buffer check', (
        tester,
      ) async {
        await start(tester);
        api.block = Completer<void>();
        await emit(tester, EngineState.playing);
        await emit(tester, EngineState.buffering);
        await tester.pump(const Duration(seconds: 8));
        expect(player.checkingRoutes, isTrue);
        switch (action) {
          case 'resume':
            await emit(tester, EngineState.playing);
          case 'manual':
            await player.changeRoute(slow);
            expect(player.autoRoute, isFalse);
          case 'pause':
            await player.pause();
          case 'disable':
            player.setAutoRoute(false);
          case 'close':
            await finish(tester);
        }
        expect(api.token!.isCancelled, isTrue);
        api.block!.complete();
        await tester.pump(const Duration(seconds: 5));
        expect(engine.opens, hasLength(action == 'manual' ? 2 : 1));
        expect(
          player.account.route,
          same(action == 'manual' ? slow : account.route),
        );
        await finish(tester);
      });
    }

    testWidgets('an unreachable alternative does not cause unbounded probing', (
      tester,
    ) async {
      await start(tester);
      api.block = Completer<void>();
      await emit(tester, EngineState.playing);
      await emit(tester, EngineState.buffering);
      await tester.pump(const Duration(seconds: 8));
      await tester.pump(const Duration(seconds: 3));
      expect(api.token!.isCancelled, isTrue);
      await emit(tester, EngineState.buffering);
      await tester.pump(const Duration(seconds: 20));
      expect(api.measured, hasLength(3));
      expect(player.checkingRoutes, isFalse);
      expect(engine.opens, hasLength(1));
      api.block!.complete();
      await finish(tester);
    });

    testWidgets('local media never requests Emby probes', (tester) async {
      await start(tester, direct: _FilePlayback());
      await emit(tester, EngineState.playing);
      await emit(tester, EngineState.buffering);
      await tester.pump(const Duration(seconds: 10));
      await emit(tester, EngineState.error, code: 'network');
      expect(api.measured, isEmpty);
      await finish(tester);
    });

    for (final code in [
      'decode',
      'http_403',
      'tls',
      'external_resource_auth',
      'media_redirect_blocked',
      'media_redirect_limit',
    ]) {
      testWidgets('$code is not a route problem', (tester) async {
        await start(tester);
        await emit(
          tester,
          EngineState.error,
          code: code,
          status: code == 'external_resource_auth' ? 401 : null,
        );
        expect(api.measured, isEmpty);
        expect(player.error?.code, code);
        expect(engine.opens, hasLength(1));
        if (code.startsWith('media_redirect_')) {
          expect(player.error?.message, contains('媒体跳转'));
          expect(player.error?.context, isNot(contains('recovery')));
        }
        await finish(tester);
      });
    }
  });

  test(
    'a faster original stream wins over a faster public endpoint',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      EmbyRoute route(String name) => EmbyRoute(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/$name/emby/'),
      );
      final primary = route('primary');
      final fastApi = route('fast-api');
      final fastMedia = route('fast-media');
      final wrong = route('wrong');
      final sampled = <String, String?>{};
      final credentials = <String>{};
      final verified = <String>[];
      server.listen((request) async {
        final name = request.uri.pathSegments.first;
        final path = request.uri.path;
        if (request.headers.value('X-Emby-Token') != null) {
          credentials.add(name);
        }
        final response = request.response;
        await request.drain<void>();
        if (path.endsWith('/System/Info/Public')) {
          if (name == 'fast-media') {
            await Future<void>.delayed(const Duration(milliseconds: 120));
          }
          verified.add(name);
          response.write(
            jsonEncode({
              'Id': name == 'wrong' ? 'another-server' : account.serverId,
              'Version': '4.10.2.0',
            }),
          );
        } else if (path.endsWith('/stream')) {
          sampled[name] = request.headers.value(HttpHeaders.rangeHeader);
          if (name == 'fast-api') {
            await Future<void>.delayed(const Duration(milliseconds: 250));
          }
          response.statusCode = HttpStatus.partialContent;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-262143/999999',
          );
          response.contentLength = 262144;
          response.add(Uint8List(262144));
        } else if (path.endsWith('/PlaybackInfo')) {
          response.write(
            jsonEncode({
              'PlaySessionId': 'session-$name',
              'MediaSources': [
                {'Id': original.id, 'SupportsDirectPlay': true},
              ],
            }),
          );
        } else {
          response.statusCode = HttpStatus.noContent;
        }
        await response.close();
      });
      final engine = _Engine();
      final api = EmbyApi();
      final player = PlaybackController(
        api: api,
        store: _RouteStore([primary, wrong, fastApi, fastMedia, fastApi]),
        account: account.withRoute(primary),
        engine: engine,
        item: movie,
        queue: const [],
        originalOnly: true,
        bitrate: null,
      );
      addTearDown(() async {
        await player.close();
        player.dispose();
        api.close();
      });
      const at = Duration(seconds: 25);
      await player.begin(resume: false, start: at);
      final next = engine.opened.stream.first;
      engine.events.add(
        PlayerSnapshot(
          generation: engine.opens.single.generation,
          state: EngineState.error,
          errorCode: 'network',
        ),
      );
      final resumed = await next.timeout(const Duration(seconds: 8));
      expect(verified, unorderedEquals(['fast-api', 'fast-media', 'wrong']));
      expect(
        verified.indexOf('fast-api'),
        lessThan(verified.indexOf('fast-media')),
      );
      expect(credentials, isNot(contains('wrong')));
      expect(sampled, {
        'fast-api': 'bytes=0-262143',
        'fast-media': 'bytes=0-262143',
      });
      expect(resumed.route, same(fastMedia));
      expect(resumed.position, at);
      expect(resumed.headers['X-Emby-Token'], account.token);
    }, _RealHttpOverrides()),
  );

  test(
    'restoring the same proxy reopens a failed player at its paused position',
    () => HttpOverrides.runWithHttpOverrides(() async {
      FlutterSecureStorage.setMockInitialValues({});
      Future<HttpServer> startProxy(int port) async {
        final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          port,
          shared: true,
        );
        server.listen((request) => request.response.close());
        addTearDown(() => server.close(force: true));
        return server;
      }

      final originalProxy = await startProxy(0);
      final port = originalProxy.port;
      final proxy = GlobalProxySettings();
      addTearDown(proxy.dispose);
      final configured = EmbyProxy(host: '127.0.0.1', port: port);
      await proxy.save(configured, enabled: true);
      final connected = Completer<void>();
      proxy.connection.addListener(() {
        if (!connected.isCompleted &&
            proxy.connection.value == ProxyConnection.reachable) {
          connected.complete();
        }
      });
      proxy.startMonitoring(
        () => Uri.parse('http://fixture.invalid/System/Info/Public'),
      );
      await connected.future.timeout(const Duration(seconds: 5));

      final api = EmbyApi(transport: _Transport());
      addTearDown(api.close);
      final engine = _Engine();
      final controller = PlaybackController(
        api: api,
        store: _RouteStore([account.route]),
        account: account,
        engine: engine,
        item: movie,
        queue: const [],
        originalOnly: true,
        bitrate: null,
        proxy: proxy,
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
      });
      await controller.begin(resume: false);
      final first = engine.opens.single;
      const position = Duration(seconds: 48);
      engine.events.add(
        PlayerSnapshot(
          generation: first.generation,
          state: EngineState.paused,
          position: position,
          duration: const Duration(minutes: 5),
          firstFrame: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await originalProxy.close(force: true);
      await proxy.checkNow();
      expect(proxy.connection.value, ProxyConnection.reconnecting);
      expect(proxy.active, same(configured));
      engine.events.add(
        PlayerSnapshot(
          generation: first.generation,
          state: EngineState.error,
          position: position,
          errorCode: 'proxy_unreachable',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.error?.code, 'proxy_unreachable');
      expect(engine.opens, hasLength(1));

      await startProxy(port);
      final reopened = engine.opened.stream.first;
      await proxy.checkNow();
      final resumed = await reopened.timeout(const Duration(seconds: 5));
      expect(resumed.route.proxy, same(configured));
      expect(resumed.position, position);
      expect(resumed.playWhenReady, isFalse);
      expect(resumed.diagnosticId, first.diagnosticId);
    }, _RealHttpOverrides()),
  );

  testWidgets(
    'the player resumes a paused episode on the chosen route and keeps it for the next episode',
    (tester) async {
      const firstEpisode = EmbyItem(
        id: 'episode-1',
        name: '第一集',
        type: 'Episode',
      );
      const nextEpisode = EmbyItem(
        id: 'episode-2',
        name: '第二集',
        type: 'Episode',
      );
      const position = Duration(seconds: 48);
      const duration = Duration(minutes: 15);
      final transport = _Transport();
      final engine = _Engine();
      final store = _RouteStore([account.route, alternateRoute]);
      final app = AppController(EmbyApi(transport: transport), store)
        ..account = account
        ..accounts = [account];
      addTearDown(app.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerPage(
            controller: app,
            account: account,
            item: firstEpisode,
            queue: const [firstEpisode, nextEpisode],
            originalOnly: true,
            resume: false,
            engine: engine,
          ),
        ),
      );
      await tester.pump();
      final first = engine.opens.single;
      engine.events.add(
        PlayerSnapshot(
          generation: first.generation,
          state: EngineState.paused,
          position: position,
          duration: duration,
          firstFrame: true,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('线路'));
      await tester.pumpAndSettle();
      expect(find.text('切换线路'), findsOneWidget);
      final auto = find.widgetWithText(SwitchListTile, '自动切换线路');
      expect(tester.widget<SwitchListTile>(auto).value, isTrue);
      await tester.tap(auto);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(auto).value, isFalse);
      await tester.tap(auto);
      await tester.pumpAndSettle();
      expect(
        transport.paths.where((path) => path.endsWith('/System/Info/Public')),
        hasLength(2),
      );
      final alternate = find.text('HTTP 代理 · 192.168.1.20:7897');
      await tester.tap(alternate);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final switched = engine.opens.last;
      expect(engine.opens, hasLength(2));
      expect(switched.url.host, alternateRoute.baseUri.host);
      expect(switched.url.path, '/emby/Videos/episode-1/stream');
      expect(switched.url.queryParameters['MediaSourceId'], original.id);
      expect(switched.route, same(alternateRoute));
      expect(switched.position, position);
      expect(switched.playWhenReady, isFalse);
      expect(app.account!.route, same(alternateRoute));
      expect(store.selected!.route, same(alternateRoute));
      final stopped = transport.paths.indexWhere(
        (path) => path.endsWith('/Sessions/Playing/Stopped'),
      );
      expect(transport.routes[stopped], same(account.route));
      expect(transport.payloads[stopped]?['PositionTicks'], toTicks(position));
      expect(transport.paths.last, '/emby/Items/episode-1/PlaybackInfo');
      expect(transport.routes.last, same(alternateRoute));
      expect(transport.payloads.last?['MediaSourceId'], original.id);

      engine.events.add(
        PlayerSnapshot(
          generation: switched.generation,
          state: EngineState.paused,
          duration: duration,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('00:48'), findsOneWidget);

      engine.events.add(
        PlayerSnapshot(
          generation: switched.generation,
          state: EngineState.ended,
          position: duration,
          duration: duration,
        ),
      );
      await tester.pump();
      final next = engine.opens.last;
      expect(engine.opens, hasLength(3));
      expect(next.route, same(alternateRoute));
      expect(next.url.path, '/emby/Videos/episode-2/stream');
      engine.events.add(
        PlayerSnapshot(
          generation: next.generation,
          state: EngineState.error,
          errorCode: 'http_403',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsOneWidget);
      await tester.tap(find.text('线路'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(auto).value, isFalse);
      expect(
        tester
            .widget<ListTile>(
              find.ancestor(of: alternate, matching: find.byType(ListTile)),
            )
            .selected,
        isTrue,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final moveFirst in [false, true]) {
    test(
      moveFirst
          ? 'switching during a stalled episode change keeps the queued episode'
          : 'a stalled stop report on the old route cannot block the switch',
      () async {
        const nextEpisode = EmbyItem(
          id: 'episode-2',
          name: '第二集',
          type: 'Episode',
        );
        const position = Duration(seconds: 15);
        final transport = _Transport(waitForStop: true);
        final api = EmbyApi(transport: transport);
        final engine = _Engine();
        final controller = PlaybackController(
          api: api,
          store: _RouteStore([account.route, alternateRoute]),
          account: account,
          engine: engine,
          item: movie,
          queue: const [movie, nextEpisode],
          originalOnly: true,
          bitrate: null,
        );
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          api.close();
        });
        await controller.begin(resume: false);
        engine.events.add(
          PlayerSnapshot(
            generation: engine.opens.single.generation,
            state: EngineState.playing,
            position: position,
            firstFrame: true,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        final moving = moveFirst ? controller.moveEpisode(1) : null;
        if (moveFirst) await transport.stopping.future;
        final switching = controller.changeRoute(alternateRoute);
        final token = await transport.stopping.future;
        await switching;
        await moving;
        expect(token.isCancelled, isTrue);
        expect(engine.opens, hasLength(2));
        expect(engine.opens.last.route, same(alternateRoute));
        expect(controller.item, moveFirst ? nextEpisode : movie);
        expect(
          engine.opens.last.position,
          moveFirst ? Duration.zero : position,
        );
      },
    );
  }

  test('the controller honors the engine first-frame deadline', () async {
    final api = EmbyApi(transport: _Transport());
    final engine = _Engine(startupTimeout: const Duration(seconds: 60));
    final controller = PlaybackController(
      api: api,
      store: _UnusedStore(),
      account: account,
      engine: engine,
      item: movie,
      queue: const [],
      originalOnly: true,
      bitrate: null,
    );
    addTearDown(() async {
      await controller.close();
      controller.dispose();
      api.close();
    });
    final deadlines = <Duration>[];
    await runZoned(
      () => controller.begin(resume: false),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          deadlines.add(duration);
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );
    expect(deadlines, contains(engine.startupTimeout));
  });

  test(
    'playback retry keeps its diagnostic ID and the final native error',
    () async {
      final api = EmbyApi(transport: _Transport());
      addTearDown(api.close);
      final engine = _Engine();
      final controller = PlaybackController(
        api: api,
        store: _UnusedStore(),
        account: account,
        engine: engine,
        item: movie,
        queue: const [],
        originalOnly: false,
        bitrate: null,
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
      });
      final firstOpen = engine.opened.stream.first;
      await controller.begin(resume: false);
      final first = await firstOpen;
      final nextOpen = engine.opened.stream.first;
      engine.events.add(
        PlayerSnapshot(
          generation: first.generation,
          state: EngineState.error,
          errorCode: 'network_timeout',
        ),
      );
      final retry = await nextOpen;
      expect(retry.generation, greaterThan(first.generation));
      expect(retry.diagnosticId, first.diagnosticId);

      final observed = Completer<AppDiagnostic>();
      controller.addListener(() {
        if (controller.error case final failure? when !observed.isCompleted) {
          observed.complete(failure);
        }
      });
      engine.events.add(
        PlayerSnapshot(
          generation: retry.generation,
          state: EngineState.error,
          errorCode: 'http_403',
          errorStatus: 403,
          errorDetails: const {'engineCode': 'ERROR_CODE_IO_BAD_HTTP_STATUS'},
        ),
      );
      final failure = await observed.future;
      expect(failure.id, first.diagnosticId);
      expect(failure.code, 'http_403');
      expect(failure.statusCode, 403);
      expect(failure.context['engineCode'], 'ERROR_CODE_IO_BAD_HTTP_STATUS');
      expect(failure.context['stage'], 'engine_event');
    },
  );

  test('uses eligible original before transcode and pins its media source', () {
    final plan = PlaybackPlan.resolve(
      api: EmbyApi(transport: _Transport()),
      account: account,
      item: movie,
      info: const EmbyPlaybackInfo(
        playSessionId: 'original-session',
        mediaSources: [transcode, original],
      ),
    );
    expect(plan.mode, DeliveryMode.original);
    expect(plan.url.path, '/outer/emby/Videos/movie/stream');
    expect(plan.url.queryParameters['MediaSourceId'], 'original');
    expect(plan.url.queryParameters['PlaySessionId'], 'original-session');
    expect(plan.url.queryParameters['Static'], 'true');
  });

  test('uses transcoder session and excludes external-host subtitle', () {
    final api = EmbyApi(transport: _Transport());
    final plan = PlaybackPlan.resolve(
      api: api,
      account: account,
      item: movie,
      info: const EmbyPlaybackInfo(
        playSessionId: 'response-session',
        mediaSources: [original, transcode],
      ),
      sourceId: 'convert',
    );
    expect(plan.hls, isTrue);
    expect(plan.url.path, '/outer/emby/Videos/movie/master.m3u8');
    expect(plan.playSessionId, 'wire-session');
    expect(
      plan.subtitles.single.url.path,
      '/outer/emby/Videos/movie/convert/Subtitles/4/Stream.srt',
    );
    expect(
      () => PlaybackPlan.resolve(
        api: api,
        account: account,
        item: movie,
        info: const EmbyPlaybackInfo(
          playSessionId: null,
          mediaSources: [original, transcode],
        ),
        sourceId: 'convert',
        originalOnly: true,
      ),
      throwsA(isA<EmbyException>()),
    );
  });

  test('terminal report follows started, drops stale heartbeats, then releases encoding', () async {
    final transport = _Transport(waitForStart: true);
    final api = EmbyApi(transport: transport);
    final plan = PlaybackPlan.resolve(
      api: api,
      account: account,
      item: movie,
      info: const EmbyPlaybackInfo(
        playSessionId: null,
        mediaSources: [transcode],
      ),
    );
    final reporter = SessionReporter(api, account, movie, plan);

    final body = reporter.payload(
      position: const Duration(seconds: 12),
      paused: false,
      canSeek: true,
      speed: 1.25,
      subtitleIndex: -1,
    );
    reporter.start(body);
    await transport.firstRequest.future;
    reporter.progress(body, 'TimeUpdate');
    reporter.progress({
      ...body,
      'PositionTicks': toTicks(const Duration(seconds: 14)),
    }, 'TimeUpdate');
    final done = reporter.stop(body);
    reporter.progress(body, 'Pause');
    transport.startMayFinish.complete();
    await done;

    expect(transport.paths, [
      '/outer/emby/Sessions/Playing',
      '/outer/emby/Sessions/Playing/Stopped',
      '/outer/emby/Videos/ActiveEncodings',
    ]);
    expect(transport.payloads.first?['PositionTicks'], 120000000);
    expect(transport.payloads.first?['SubtitleStreamIndex'], -1);
    expect(transport.payloads.first?['PlayMethod'], 'Transcode');
    expect(transport.payloads.first?['PlaySessionId'], 'wire-session');
  });
}

class _Transport implements EmbyTransport {
  _Transport({this.waitForStart = false, this.waitForStop = false});

  final bool waitForStart;
  final bool waitForStop;
  final firstRequest = Completer<void>();
  final startMayFinish = Completer<void>();
  final stopping = Completer<CancelToken>();
  final paths = <String>[];
  final payloads = <Map<String, dynamic>?>[];
  final routes = <EmbyRoute>[];

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    paths.add(uri.path);
    routes.add(route);
    payloads.add(
      body == null
          ? null
          : jsonDecode(utf8.decode(body)) as Map<String, dynamic>,
    );
    if (!firstRequest.isCompleted) {
      firstRequest.complete();
      if (waitForStart) await startMayFinish.future;
    }
    if (waitForStop && uri.path.endsWith('/Sessions/Playing/Stopped')) {
      stopping.complete(cancelToken!);
      await cancelToken.whenCancel;
      throw const EmbyException(EmbyErrorKind.cancelled, '请求已取消。');
    }
    if (uri.path.endsWith('/System/Info/Public')) {
      return EmbyTransportResponse(
        statusCode: 200,
        headers: const {},
        body: Uint8List.fromList(
          utf8.encode(
            jsonEncode({'Id': account.serverId, 'Version': '4.10.2.0'}),
          ),
        ),
      );
    }
    if (uri.path.endsWith('/PlaybackInfo')) {
      return EmbyTransportResponse(
        statusCode: 200,
        headers: const {},
        body: Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'PlaySessionId': 'fixture-session',
              'MediaSources': [
                {'Id': original.id, 'SupportsDirectPlay': true, 'Size': 3456},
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

class _UnusedStore extends Fake implements EmbyStore {
  @override
  Future<void> saveWatchEntry(EmbyAccount account, WatchEntry entry) async {}

  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => [account.route];
}

class _RealHttpOverrides extends HttpOverrides {}

class _RouteStore extends Fake implements EmbyStore {
  _RouteStore(this.savedRoutes);
  bool automatic = false;
  @override
  Future<String?> uhdToken(EmbyAccount account) async => null;
  @override
  Future<bool> uhdAutoRoute(EmbyAccount account) async => automatic;

  final List<EmbyRoute> savedRoutes;
  EmbyAccount? selected;

  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => savedRoutes;

  @override
  Future<void> setActive(EmbyAccount account) async => selected = account;

  @override
  Future<List<EmbyAccount>> accounts() async => [?selected];

  @override
  Future<void> saveWatchEntry(EmbyAccount account, WatchEntry entry) async {}

  @override
  Future<void> saveResumePoint(
    EmbyAccount account,
    String itemId,
    int positionTicks,
  ) async {}

  @override
  Future<void> close() async {}
}

class _Engine extends PlayerEngine {
  _Engine({this.startupTimeout = const Duration(seconds: 35)});

  @override
  final Duration startupTimeout;
  final opened = StreamController<PlayerOpen>.broadcast();
  final events = StreamController<PlayerSnapshot>.broadcast();
  final opens = <PlayerOpen>[];

  @override
  Stream<PlayerSnapshot> get snapshots => events.stream;
  @override
  Widget surface() => const SizedBox.shrink();
  @override
  Future<Map<String, Object?>> capabilities() async => const {};
  @override
  Future<void> open(PlayerOpen request) async {
    opens.add(request);
    opened.add(request);
  }

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<bool> seek(Duration position) async => false;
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
    await events.close();
    await opened.close();
  }
}

class _RouteApi extends EmbyApi {
  _RouteApi() : super(transport: _Transport());

  final delays = <EmbyRoute, Duration>{};
  final measured = <EmbyRoute>[];
  EmbyRoute? wrong;
  Completer<void>? block;
  CancelToken? token;

  @override
  Future<Duration> measureRoute(
    EmbyRoute route, {
    required String serverId,
    CancelToken? cancelToken,
  }) async {
    if (serverId != account.serverId) throw StateError("unexpected server");
    measured.add(route);
    token = cancelToken;
    await block?.future;
    if (route == wrong) {
      throw const EmbyException(EmbyErrorKind.wrongServer, '服务器不匹配');
    }
    return delays[route] ?? const Duration(milliseconds: 20);
  }
}

class _FilePlayback extends DirectPlayback {
  @override
  bool get persistResume => false;

  @override
  Future<DirectMedia?> mediaFor(EmbyItem item) async =>
      DirectMedia(url: Uri.file('/sample.mp4'));
}
