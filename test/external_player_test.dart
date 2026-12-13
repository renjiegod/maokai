import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/external_player.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('maokai/player');
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('external viewer receives only a revocable loopback stream with range access', () async {
    final previousHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previousHttp);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final account = EmbyAccount(
      userId: 'viewer',
      serverId: 'server',
      serverName: 'test',
      userName: 'viewer',
      deviceId: 'private-device',
      token: 'test-secret',
      route: EmbyRoute(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/emby/'),
      ),
    );
    server.listen((request) async {
      expect(request.uri.path, '/emby/Videos/title/stream');
      expect(request.uri.queryParameters['MediaSourceId'], 'version-a');
      expect(request.uri.queryParameters['Static'], 'true');
      expect(request.headers.value('X-Emby-Token'), 'test-secret');
      expect(request.headers.value('Range'), 'bytes=3-5');
      request.response.statusCode = HttpStatus.partialContent;
      request.response.headers.set('Content-Range', 'bytes 3-5/12');
      request.response.write('abc');
      await request.response.close();
    });
    late Uri url;
    var closed = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'closeExternal') {
        closed = true;
        return null;
      }
      expect(call.method, 'openExternal');
      final fields = call.arguments as Map;
      expect(fields.keys, unorderedEquals(['url', 'positionMs']));
      expect(fields['positionMs'], 12000);
      url = Uri.parse(fields['url'] as String);
      expect(url.host, '127.0.0.1');
      expect(url.port, isNot(server.port));
      expect(url.hasQuery, isFalse);
      expect(url.pathSegments, hasLength(3));
      for (final value in [
        'private-device',
        'test-secret',
        'version-a',
        'title',
      ]) {
        expect(url.toString(), isNot(contains(value)));
      }
      return true;
    });
    final player = ExternalPlayer();
    addTearDown(player.close);
    Future<bool> launch(bool active) => player.launch(
      api: EmbyApi(),
      account: account,
      route: account.route,
      itemId: 'title',
      sourceId: 'version-a',
      position: const Duration(seconds: 12),
      stillCurrent: () => active,
    );
    expect(await launch(false), isFalse);
    expect(await launch(true), isTrue);
    expect(await launch(true), isFalse);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(url);
    request.headers.set('Range', 'bytes=3-5');
    final response = await request.close();
    expect(response.statusCode, HttpStatus.partialContent);
    expect(response.headers.value('Content-Range'), 'bytes 3-5/12');
    expect(await response.expand((part) => part).toList(), 'abc'.codeUnits);
    await player.close();
    expect(closed, isTrue);
    await expectLater(
      HttpClient().getUrl(url),
      throwsA(isA<SocketException>()),
    );
  });
}
