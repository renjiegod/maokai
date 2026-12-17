import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/desktop_media_source.dart';

// Only the transport is local. Redirect resolution and credential filtering
// see the HTTPS URLs returned by the UHD fixture.
class _Loopback extends Fake implements HttpClient {
  _Loopback(this.server);
  final HttpServer server;
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  @override
  set autoUncompress(bool value) => client.autoUncompress = value;
  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;
  @override
  set findProxy(String Function(Uri)? value) {}
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => client.openUrl(
    method,
    url.replace(scheme: 'http', host: '127.0.0.1', port: server.port),
  );
  @override
  void close({bool force = false}) => client.close(force: force);
}

void main() {
  test(
    'copied UHD log links the first data to later 401s without credentials',
    () async {
      final dir = await Directory.systemTemp.createTemp('uhd-log-');
      addTearDown(() => dir.delete(recursive: true));
      final log = DiagnosticLog(supportDirectory: () async => dir);
      final fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => fixture.close(force: true));
      final upstream = _Loopback(fixture);
      final origin = Uri.parse('https://smart.uhdnow.com/emby/');
      final relay = HttpOverrides.runZoned(
        () => DesktopMediaSource(
          route: EmbyRoute(
            baseUri: origin,
            proxy: EmbyProxy(host: '127.0.0.1', port: fixture.port),
          ),
          headers: const {'X-Emby-Token': 'private-token'},
          log: log,
        ),
        createHttpClient: (_) => upstream,
      );
      await relay.start();
      addTearDown(relay.close);
      final local = relay.expose(
        origin.resolve(
          'Videos/private-id/stream?PlaySessionId=private-session',
        ),
      );
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => client.close(force: true));
      var n = 0;
      final sent = <String?>[];
      fixture.listen((request) async {
        final res = request.response;
        if (request.uri.path.startsWith('/emby/')) {
          n++;
          final key = n == 4 ? 'private-wrong' : 'private-token';
          res.statusCode = 302;
          res.headers.set(
            'Location',
            'https://v1-vod1.uhdnow.com/play/video/private-id?api_key=$key',
          );
        } else {
          sent.add(request.headers.value('X-Emby-Token'));
          expect(request.uri.query, isEmpty);
          res.statusCode = n <= 2 ? 206 : 401;
          res.write(n <= 2 ? 'ok' : 'private-body');
        }
        await res.close();
      });
      for (final offset in [0, 100, 159302045, 319973]) {
        final request = await client.getUrl(local);
        request.headers.set('Range', 'bytes=$offset-');
        final response = await request.close();
        await response.drain<void>();
        expect(response.statusCode, offset <= 100 ? 206 : 401);
      }
      expect(sent, ['private-token', 'private-token', 'private-token', null]);
      final output = await relay.recentFailure!.relatedLog();
      final records = LineSplitter.split(output)
          .map((line) => jsonDecode(line) as Map)
          .toList();
      expect(records.map((l) => l['code']), [
        'uhd_first_data',
        'external_resource_auth',
        'external_resource_auth',
      ]);
      expect(records.map((l) => l['id']).toSet(), hasLength(1));
      final first = records.first['context'];
      expect(first['rangeKind'], 'start');
      expect(first['receivedData'], isTrue);
      final rejected = records[1]['context'];
      expect(rejected['rangeKind'], 'offset');
      expect(rejected['receivedData'], isFalse);
      expect(rejected['mediaRequest'], 3);
      expect(rejected['readsWithData'], 2);
      expect(rejected['requestStep'], 'headers');
      expect(rejected['gateway'], 'vod1');
      expect(rejected['redirects'], 1);
      expect(rejected['videoAuth'], 'header');
      expect(rejected['authDecision'], 'verified');
      final denied = records.last['context'];
      expect(denied['videoAuth'], 'anonymous');
      expect(denied['authDecision'], 'tokenMismatch');
      for (final text in [
        'private-',
        'api_key',
        'PlaySessionId',
        '/play/video',
        '159302045',
        'bytes=',
      ]) {
        expect(output, isNot(contains(text)));
      }
    },
  );
}
