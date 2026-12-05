import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/cloud_api.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/network/global_proxy.dart';
import 'package:maokai/updates/release.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  tearDown(() => globalProxy.save(null, enabled: false));

  test(
    'all Emby probes override saved proxies and restore them when disabled',
    () async {
      final addresses = <String>[];
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxy.close(force: true));
      proxy.listen((request) async {
        addresses.add(request.uri.host);
        expect(
          request.headers.value('proxy-authorization'),
          'Basic ${base64Encode(utf8.encode('lan:proxy-pass'))}',
        );
        request.response.write(jsonEncode({'Id': 'test', 'Version': '4.9.0'}));
        await request.response.close();
      });
      final local = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => local.close(force: true));
      var directCalls = 0;
      local.listen((request) async {
        directCalls++;
        request.response.write(jsonEncode({'Id': 'test', 'Version': '4.9.0'}));
        await request.response.close();
      });
      final api = EmbyApi();
      addTearDown(api.close);
      final direct = EmbyRoute(
        baseUri: Uri.parse('http://127.0.0.1:${local.port}/emby/'),
      );
      const savedProxy = EmbyProxy(host: 'old-proxy.invalid', port: 9090);
      final configured = EmbyRoute(
        baseUri: Uri.parse('http://another-route.invalid/emby/'),
        proxy: savedProxy,
      );
      final settings = EmbyProxy(
        host: '127.0.0.1',
        port: proxy.port,
        username: 'lan',
        password: 'proxy-pass',
      );
      await globalProxy.save(settings, enabled: true);
      final restored = GlobalProxySettings();
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.active?.port, proxy.port);
      expect(restored.active?.username, 'lan');
      expect(restored.active?.password, 'proxy-pass');

      final testConnection = await api.probe(
        configured.baseUri.toString(),
        proxy: savedProxy,
      );
      expect(testConnection.route.proxy, same(savedProxy));
      await api.measureRoute(direct, serverId: 'test');
      await api.measureRoute(configured, serverId: 'test');
      expect(addresses, [
        'another-route.invalid',
        '127.0.0.1',
        'another-route.invalid',
      ]);
      expect(directCalls, 0);

      await proxy.close(force: true);
      await expectLater(
        api.measureRoute(direct, serverId: 'test'),
        throwsA(isA<EmbyException>()),
      );
      expect(directCalls, 0);

      await globalProxy.save(settings, enabled: false);
      expect(globalProxy.routeFor(configured).proxy, same(savedProxy));
      await api.measureRoute(direct, serverId: 'test');
      expect(directCalls, 1);
      await restored.load();
      expect(restored.active, isNull);
      expect(restored.configured?.port, settings.port);
    },
  );

  test(
    'updates use the proxy for the manifest, redirects, and resumed bytes',
    () async {
      const name = 'app-arm64-v8a-tv-release.apk';
      final payload = List<int>.generate(4096, (i) => i % 251);
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxy.close(force: true));
      final requests = <(String, String?)>[];
      proxy.listen((request) async {
        final path = request.uri.path;
        final range = request.headers.value('range');
        requests.add((path, range));
        if (path == '/latest.json') {
          request.response.write(
            jsonEncode({
              'schema': 1,
              'version': '0.11.0',
              'build': 20,
              'assets': [
                {
                  'name': name,
                  'size': payload.length,
                  'sha256': sha256.convert(payload).toString(),
                },
              ],
            }),
          );
        } else if (path.endsWith('.apk')) {
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set('location', '/download');
        } else if (range == null) {
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          socket
            ..add(
              ascii.encode(
                'HTTP/1.1 200 OK\r\ncontent-length: 4096\r\nconnection: close\r\n\r\n',
              ),
            )
            ..add(payload.take(2048).toList());
          await socket.flush();
          socket.destroy();
          return;
        } else {
          request.response
            ..statusCode = HttpStatus.partialContent
            ..headers.set('content-range', 'bytes 2048-4095/4096')
            ..add(payload.sublist(2048));
        }
        await request.response.close();
      });
      final updates = UpdateClient(
        'http://127.0.0.1:9/latest.json',
        retryDelay: Duration.zero,
      );
      addTearDown(updates.close);
      final cache = await Directory.systemTemp.createTemp(
        'maokai-proxy-update-test-',
      );
      addTearDown(() => cache.delete(recursive: true));
      await globalProxy.save(
        EmbyProxy(host: '127.0.0.1', port: proxy.port),
        enabled: true,
      );
      final release = (await updates.check(version: '0.10.0', asset: name))!;
      final downloaded = await updates.download(
        release,
        cache,
        onProgress: (_) {},
        onVerify: () {},
      );
      expect(await downloaded.readAsBytes(), payload);
      expect(requests, [
        ('/latest.json', null),
        ('/releases/0.11.0+20/$name', null),
        ('/download', null),
        ('/releases/0.11.0+20/$name', 'bytes=2048-'),
        ('/download', 'bytes=2048-'),
      ]);
    },
  );

  test('Maokai account and WebSocket handshake use the same proxy', () async {
    final paths = <String>[];
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => proxy.close(force: true));
    proxy.listen((request) async {
      paths.add(request.uri.path);
      expect(request.headers.value('authorization'), 'Bearer test-token');
      if (request.uri.path == '/v1/ws') {
        final websocket = await WebSocketTransformer.upgrade(request);
        websocket.listen((message) => websocket.add(message));
      } else {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'user': {'id': 1, 'username': 'proxy-test'},
            'devices': [],
          }),
        );
        await request.response.close();
      }
    });
    await globalProxy.save(
      EmbyProxy(host: '127.0.0.1', port: proxy.port),
      enabled: true,
    );
    final api = CloudApi('http://127.0.0.1:9');
    addTearDown(api.close);
    expect((await api.me('test-token')).user.username, 'proxy-test');
    final transport = globalProxy.httpClient();
    final websocket = await WebSocket.connect(
      api.webSocketUri.toString(),
      customClient: transport,
      headers: {'authorization': 'Bearer test-token'},
    );
    addTearDown(websocket.close);
    transport.close(force: true);
    websocket.add('catalog-probe');
    expect(await websocket.first, 'catalog-probe');
    expect(paths, ['/v1/me', '/v1/ws']);
  });
}
