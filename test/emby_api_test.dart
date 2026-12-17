import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/emby/uhd.dart';
import 'package:maokai/playback/media_redirect.dart';

void main() {
  test('UHD grants only the current token at an exact video gateway', () {
    final from = Uri.parse('https://smart.uhdnow.com/emby/Videos/123/stream');
    final to = Uri.parse(
      'https://v1-vod1.uhdnow.com/play/video/a-1?api_key=example',
    );
    for (final host in ['smart.uhdnow.com', 'v1.uhdnow.com', 'v1.uhdgo.com']) {
      for (final vod in [
        host,
        'v1-vod1.uhdnow.com',
        'v1-vod2.uhdnow.com',
        'cu-optimize.uhdnow.online',
      ]) {
        expect(
          isUhdVideoRedirect(
            from.replace(host: host),
            to.replace(host: vod),
            'example',
          ),
          isTrue,
        );
      }
    }
    final clean = resolveMediaRedirect(
      EmbyRoute(baseUri: from.resolve('/emby/')),
      (uri: from, external: false),
      to.toString(),
    );
    expect(clean.external, isTrue);
    expect(clean.uri.hasQuery, isFalse);
    for (final (src, dst) in [
      (from, to.replace(host: 'v1.uhdgo.com')),
      (from, to.replace(host: from.host, query: 'api_key=another')),
      (from, to.replace(host: from.host, path: '/play/image/a')),
      (from.replace(host: 'smart.uhdnow.com.other.test'), to),
      (from.replace(scheme: 'http'), to),
      (from.replace(port: 444), to),
      (from.replace(path: '/emby/Users'), to),
      (from, to.replace(host: 'v1-vod1.uhdnow.com.other.test')),
      (from, to.replace(host: 'fakeuhdnow.online')),
      (from, to.replace(host: 'cu-optimize.uhdnow.online.other.test')),
      (from, to.replace(host: 'other.cu-optimize.uhdnow.online')),
      (from, to.replace(scheme: 'http')),
      (from, to.replace(port: 444)),
      (from, to.replace(userInfo: 'user')),
      (from, to.replace(path: '/play/video/a%2Fb')),
      (from, to.replace(path: '/play/image/a')),
      (from, to.replace(query: 'api_key=another')),
      (from, to.replace(query: 'api_key=example&api_key=example')),
      (from, to.replace(query: 'api_key=example&other=1')),
      (from, to.replace(query: '')),
      (to, to),
    ]) {
      expect(isUhdVideoRedirect(src, dst, 'example'), isFalse);
    }
  });

  test('UHD gateway diagnostics use fixed labels without URLs or tokens', () {
    final origin = Uri.parse('https://smart.uhdnow.com/emby/Videos/42/stream');
    for (final entry in {
      'smart.uhdnow.com': 'same_host',
      'v1-vod1.uhdnow.com': 'vod1',
      'v1-vod2.uhdnow.com': 'vod2',
      'china-vod7.uhdnow.online': 'regional',
      'private.example': 'other',
    }.entries) {
      final uri = Uri.https(entry.key, '/play/video/private', {
        'api_key': 'private',
      });
      expect(uhdGatewayKind(origin, uri), entry.value);
    }
  });

  test(
    'UHD authorization failures explain the gate without printing credentials',
    () {
      final from = Uri.parse('https://smart.uhdnow.com/emby/Videos/42/stream');
      final vod = Uri.parse('https://v1-vod1.uhdnow.com/play/video/42');
      final match = vod.replace(query: 'api_key=private');
      for (final (target, reason) in [
        (vod, UhdVideoAuth.missingApiKey),
        (
          match.replace(host: 'v1-vod3.uhdnow.com'),
          UhdVideoAuth.unknownGateway,
        ),
        (match.replace(path: '/other/private'), UhdVideoAuth.invalidPath),
        (
          match.replace(query: 'api_key=private&sig=secret'),
          UhdVideoAuth.unexpectedQuery,
        ),
        (match.replace(query: 'api_key=secret'), UhdVideoAuth.tokenMismatch),
        (match.replace(port: 8443), UhdVideoAuth.invalidTarget),
      ]) {
        expect(uhdVideoAuth(from, target, 'private'), reason);
      }
      expect(uhdVideoAuth(from, match, null), UhdVideoAuth.missingToken);
    },
  );

  test(
    'UHD image redirects stay on the same host and discard all credentials',
    () async {
      final account = _account(
        EmbyRoute(baseUri: Uri.parse('https://smart.uhdnow.com/emby/')),
      );
      const item = EmbyItem(id: '42', name: 'test', type: 'Movie');
      final transport = _RecordingTransport((request) {
        if (request.uri.path.startsWith('/emby/')) {
          return _redirect('/img/i/poster/a.jpg');
        }
        return EmbyTransportResponse(
          statusCode: 200,
          headers: const {
            'content-type': ['image/jpeg'],
          },
          body: Uint8List.fromList([255, 216]),
        );
      });
      final api = EmbyApi(transport: transport);
      addTearDown(api.close);
      expect(await api.image(account, item), [255, 216]);
      expect(transport.requests.first.headers['X-Emby-Token'], account.token);
      expect(transport.requests.last.headers, {'Accept': 'image/*'});
      for (final location in [
        'https://v1.uhdnow.com/img/i/poster/a.jpg',
        '/img/i/poster/a?api_key=example',
        '/img/i/other%2Fpath',
        '/other',
        'http://smart.uhdnow.com/img/i/poster/a.jpg',
      ]) {
        final blocked = _RecordingTransport((_) => _redirect(location));
        final service = EmbyApi(transport: blocked);
        addTearDown(service.close);
        await expectLater(
          service.image(account, item),
          throwsA(isA<EmbyException>()),
        );
        expect(blocked.requests, hasLength(1));
      }
      final chained = _RecordingTransport(
        (request) => _redirect(
          request.uri.path.startsWith('/emby/')
              ? '/img/i/poster/a'
              : '/emby/Users',
        ),
      );
      final service = EmbyApi(transport: chained);
      addTearDown(service.close);
      await expectLater(
        service.image(account, item),
        throwsA(isA<EmbyException>()),
      );
      expect(chained.requests, hasLength(2));
      await expectLater(service.views(account), throwsA(isA<EmbyException>()));
      expect(chained.requests, hasLength(3));
    },
  );

  test(
    'restored account verifies the server before sending its token',
    () async {
      final transport = _RecordingTransport(
        (_) => _json({'Id': 'wrong-server', 'Version': '4.9.5.0'}),
      );
      final api = EmbyApi(transport: transport);
      addTearDown(api.close);
      final restored = EmbyAccount(
        serverId: 'expected-server',
        userId: 'viewer',
        serverName: 'Family',
        userName: 'Viewer',
        token: 'private-emby-token',
        route: EmbyRoute(
          baseUri: Uri.parse('https://media.example.test/emby/'),
        ),
        deviceId: 'new-device',
        restored: true,
      );
      await expectLater(
        api.views(restored),
        throwsA(
          isA<EmbyException>().having(
            (error) => error.kind,
            'kind',
            EmbyErrorKind.wrongServer,
          ),
        ),
      );
      expect(transport.requests.single.uri.path, '/emby/System/Info/Public');
      expect(
        transport.requests.single.headers,
        isNot(contains('X-Emby-Token')),
      );
    },
  );

  test(
    'failed login matches the local log without recording credentials',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'maokai-diagnostics-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((request) async {
        await request.drain<void>();
        request.response.statusCode = 401;
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"AccessToken":"sensitive-response-token"}');
        await request.response.close();
      });
      final api = EmbyApi(
        transport: DioEmbyTransport(useAndroidBridge: false),
        diagnostics: DiagnosticLog(supportDirectory: () async => directory),
      );
      addTearDown(api.close);
      final server = EmbyServer(
        route: EmbyRoute(
          baseUri: Uri.parse(
            'http://127.0.0.1:${upstream.port}/sensitive-path/',
          ),
        ),
        id: 'server-a',
        name: 'Home',
        version: '4.10.2.0',
      );
      final result = await api
          .login(
            server,
            username: 'sensitive-username',
            password: 'sensitive-password',
            deviceId: 'sensitive-device-id',
          )
          .then<Object?>((_) => null, onError: (Object error) => error);
      expect(result, isA<EmbyException>());
      final error = result as EmbyException;
      expect(error.kind, EmbyErrorKind.unauthorized);
      expect(error.statusCode, 401);
      final failure = error.diagnostic!;
      final log = await failure.relatedLog();
      expect(await File('${directory.path}/diagnostics.jsonl').readAsLines(), [
        log,
      ]);
      final entry = jsonDecode(log) as Map<String, dynamic>;
      expect(entry['id'], failure.id);
      expect(entry['operation'], 'Emby POST Users/AuthenticateByName');
      expect(entry['httpStatus'], 401);
      expect(entry['context']['stage'], 'http_response');
      expect(entry['context']['server'], 'http://127.0.0.1:${upstream.port}');
      expect(entry['stack'], isNotEmpty);
      expect(failure.description, contains('诊断编号 · ${failure.id}'));
      expect(failure.description, contains('HTTP · 401'));
      expect('$log\n${failure.description}', isNot(contains('sensitive-')));
    },
  );

  test(
    'probe links rejected candidates and explains a non-JSON HTTP 200',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'maokai-diagnostics-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final api = EmbyApi(
        diagnostics: DiagnosticLog(supportDirectory: () async => directory),
        transport: _RecordingTransport(
          (request) => request.uri.path.startsWith('/emby/')
              ? EmbyTransportResponse(
                  statusCode: 404,
                  headers: const {},
                  body: Uint8List(0),
                )
              : EmbyTransportResponse(
                  statusCode: 200,
                  headers: const {
                    'Content-Type': ['text/html; charset=utf-8'],
                  },
                  body: Uint8List.fromList(
                    utf8.encode('<html>sensitive-reverse-proxy-page</html>'),
                  ),
                ),
        ),
      );
      addTearDown(api.close);
      final result = await api
          .probe('https://emby.example.test')
          .then<Object?>((_) => null, onError: (Object error) => error);
      expect(result, isA<EmbyException>());
      final failure = (result as EmbyException).diagnostic!;
      expect(failure.code, 'invalidResponse');
      expect(failure.statusCode, 200);
      final log = await failure.relatedLog();
      final entries = const LineSplitter()
          .convert(log)
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .toList();
      expect(entries.map((entry) => entry['id']), [failure.id, failure.id]);
      expect(entries.map((entry) => entry['httpStatus']), [404, 200]);
      expect(entries.map((entry) => entry['context']['candidate']), [1, 2]);
      expect(entries.last['context']['stage'], 'decode_response');
      expect(entries.last['context']['responseType'], 'html');
      expect(log, isNot(contains('sensitive-reverse-proxy-page')));
    },
  );

  test(
    'Emby discovery preserves a reverse-proxy path after HTTPS upgrade',
    () async {
      final transport = _RecordingTransport((request) {
        if (request.uri.scheme == 'http') {
          return _redirect(
            'https://media.example.test/movies/emby/System/Info/Public',
          );
        }
        return _json({'Id': 'server-a', 'Version': '4.10.2.0'});
      });
      final api = EmbyApi(transport: transport);
      const proxy = EmbyProxy(host: '192.168.1.20', port: 7897);
      final server = await api.probe(
        'http://media.example.test/movies',
        proxy: proxy,
      );

      expect(
        server.route.baseUri.toString(),
        'https://media.example.test/movies/emby/',
      );
      expect(transport.requests.map((entry) => entry.uri.path), [
        '/movies/emby/System/Info/Public',
        '/movies/emby/System/Info/Public',
      ]);
      expect(transport.requests.last.route.proxy, same(proxy));
      expect(
        transport.requests.every(
          (request) => !request.headers.containsKey('X-Emby-Token'),
        ),
        isTrue,
      );

      final account = _account(server.route);
      expect(
        api.resolveMediaUri(
          account,
          '/emby/Videos/19/master.m3u8?PlaySessionId=x',
        ),
        Uri.parse(
          'https://media.example.test/movies/emby/Videos/19/master.m3u8?PlaySessionId=x',
        ),
      );
      expect(
        api.resolveMediaUri(account, '/Videos/19/stream?Static=true').path,
        '/movies/emby/Videos/19/stream',
      );
    },
  );

  test('authenticated requests do not follow off-scope redirects', () async {
    for (final target in [
      'https://external.example.test/emby/Users/user/Views',
      'https://media.example.test/other/emby/Users/user/Views',
      'http://media.example.test/movies/emby/Users/user/Views',
    ]) {
      final transport = _RecordingTransport((_) => _redirect(target));
      final api = EmbyApi(transport: transport);
      final account = _account(
        EmbyRoute(
          baseUri: Uri.parse('https://media.example.test/movies/emby/'),
        ),
      );
      await expectLater(
        api.views(account),
        throwsA(
          isA<EmbyException>().having(
            (error) => error.kind,
            'kind',
            EmbyErrorKind.invalidAddress,
          ),
        ),
      );
      expect(transport.requests, hasLength(1));
      expect(transport.requests.single.headers['X-Emby-Token'], account.token);
      expect(
        () => api.resolveMediaUri(account, target),
        throwsA(isA<EmbyException>()),
      );
    }
  });

  test(
    'route latency uses the saved path and proxy without Emby credentials',
    () async {
      final transport = _RecordingTransport(
        (_) => _json({'Id': 'server-a', 'Version': '4.10.2.0'}),
      );
      final api = EmbyApi(transport: transport);
      addTearDown(api.close);
      const proxy = EmbyProxy(host: '192.168.1.20', port: 7897);
      final route = EmbyRoute(
        baseUri: Uri.parse('https://media.example.test/custom/api/'),
        proxy: proxy,
      );

      expect(
        await api.measureRoute(route, serverId: 'server-a'),
        isA<Duration>(),
      );
      final request = transport.requests.single;
      expect(request.route, same(route));
      expect(request.uri.path, '/custom/api/System/Info/Public');
      expect(request.method, 'GET');
      expect(request.headers.keys, isNot(contains('X-Emby-Token')));
      expect(request.headers.keys, isNot(contains('X-Emby-Authorization')));
      await expectLater(
        api.measureRoute(route, serverId: 'another-server'),
        throwsA(
          isA<EmbyException>().having(
            (error) => error.kind,
            'kind',
            EmbyErrorKind.wrongServer,
          ),
        ),
      );
    },
  );

  test(
    'discovery does not downgrade back to HTTP after following HTTPS',
    () async {
      final transport = _RecordingTransport(
        (request) => _redirect(
          request.uri.scheme == 'http'
              ? 'https://media.example.test/movies/emby/System/Info/Public'
              : 'http://media.example.test/movies/System/Info/Public',
        ),
      );
      final api = EmbyApi(transport: transport);
      await expectLater(
        api.probe('http://media.example.test/movies'),
        throwsA(isA<EmbyException>()),
      );
      expect(transport.requests.length, 2);
    },
  );

  test(
    'decoder fallback negotiates a real transcode at the current location',
    () async {
      final transport = _RecordingTransport(
        (request) => _json({
          'PlaySessionId': 'starting-session',
          'MediaSources': [
            {'Id': 'edition-2', 'TranscodingUrl': '/emby/Videos/7/master.m3u8'},
          ],
        }),
      );
      final api = EmbyApi(transport: transport);
      final account = _account(
        EmbyRoute(baseUri: Uri.parse('https://media.example.test/emby/')),
      );
      final playback = await api.playbackInfo(
        account,
        '7',
        deviceProfile: {'Name': 'Media3'},
        mediaSourceId: 'edition-2',
        positionTicks: 123000000,
        forceTranscode: true,
      );
      final request = transport.requests.single;
      final body =
          jsonDecode(utf8.decode(request.body!)) as Map<String, dynamic>;
      expect(request.method, 'POST');
      expect(request.uri.queryParameters['StartTimeTicks'], '123000000');
      expect(body['MediaSourceId'], 'edition-2');
      expect(body['EnableDirectPlay'], false);
      expect(body['EnableDirectStream'], false);
      expect(body['EnableTranscoding'], true);
      expect(body['AllowVideoStreamCopy'], false);
      expect(body['AllowAudioStreamCopy'], false);
      expect(playback.playSessionId, 'starting-session');
    },
  );

  test(
    'desktop requests send Basic authentication through the selected proxy',
    () async {
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxy.close(force: true));
      final expectedAuth =
          'Basic ${base64Encode(utf8.encode('viewer:word@lan'))}';
      final observed = <(Uri, String?)>[];
      proxy.listen((request) async {
        observed.add((
          request.uri,
          request.headers.value(HttpHeaders.proxyAuthorizationHeader),
        ));
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({'Id': 'server-a', 'Version': '4.10.2.0'}),
        );
        await request.response.close();
      });
      final api = EmbyApi(transport: DioEmbyTransport(useAndroidBridge: false));
      addTearDown(api.close);

      await api.probe(
        'http://media-unreachable.invalid',
        proxy: EmbyProxy(
          host: proxy.address.address,
          port: proxy.port,
          username: 'viewer',
          password: 'word@lan',
        ),
      );
      expect(observed, [
        (
          Uri.parse('http://media-unreachable.invalid/emby/System/Info/Public'),
          expectedAuth,
        ),
      ]);
    },
  );

  test('desktop HTTPS uses authenticated CONNECT with no direct retry', () async {
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(proxy.close);
    final accepted = <String>[];
    proxy.listen((client) {
      final received = StringBuffer();
      client.listen((bytes) async {
        received.write(utf8.decode(bytes));
        if (received.toString().contains('\r\n\r\n')) {
          accepted.add(received.toString());
          client.write(
            'HTTP/1.1 407 Proxy Authentication Required\r\n'
            'Proxy-Authenticate: Basic realm="test"\r\n'
            'Content-Length: 0\r\nConnection: close\r\n\r\n',
          );
          await client.close();
        }
      });
    });
    final api = EmbyApi(transport: DioEmbyTransport(useAndroidBridge: false));
    addTearDown(api.close);

    await expectLater(
      api.probe(
        'https://media-unreachable.invalid',
        proxy: EmbyProxy(
          host: proxy.address.address,
          port: proxy.port,
          username: 'viewer',
          password: 'wrong',
        ),
      ),
      throwsA(
        isA<EmbyException>().having(
          (error) => error.kind,
          'kind',
          EmbyErrorKind.proxyAuth,
        ),
      ),
    );
    expect(accepted, hasLength(1));
    final exchange = accepted.single.toLowerCase();
    expect(
      exchange,
      contains('connect media-unreachable.invalid:443 http/1.1'),
    );
    expect(
      exchange,
      contains(
        'proxy-authorization: basic ${base64Encode(utf8.encode('viewer:wrong')).toLowerCase()}',
      ),
    );
    expect(exchange, isNot(contains('x-emby-token')));
  });
}

EmbyAccount _account(EmbyRoute route) => EmbyAccount(
  serverId: 'server-a',
  userId: 'user',
  serverName: 'Home',
  userName: 'Reader',
  token: 'sample-credential',
  route: route,
  deviceId: 'stable-test-device',
);

EmbyTransportResponse _json(Map<String, Object?> payload) =>
    EmbyTransportResponse(
      statusCode: 200,
      headers: const {
        'Content-Type': ['application/json'],
      },
      body: Uint8List.fromList(utf8.encode(jsonEncode(payload))),
    );

EmbyTransportResponse _redirect(String location) => EmbyTransportResponse(
  statusCode: 302,
  headers: {
    'Location': [location],
  },
  body: Uint8List(0),
);

typedef _Request = ({
  EmbyRoute route,
  Uri uri,
  String method,
  Map<String, String> headers,
  Uint8List? body,
});

class _RecordingTransport implements EmbyTransport {
  _RecordingTransport(this.response);

  final EmbyTransportResponse Function(_Request) response;
  final requests = <_Request>[];

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    final request = (
      route: route,
      uri: uri,
      method: method,
      headers: headers,
      body: body,
    );
    requests.add(request);
    return response(request);
  }

  @override
  void close() {}
}
