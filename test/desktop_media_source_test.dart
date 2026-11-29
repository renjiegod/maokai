import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/desktop_media_source.dart';

void main() {
  test('private desktop relay sends HLS subresources and Range through configured proxy', () async {
    final requests = <(String, String?, String?)>[];
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => proxy.close(force: true));
    proxy.listen((request) async {
      requests.add((
        request.uri.path,
        request.headers.value('range'),
        request.headers.value('x-emby-token'),
      ));
      final out = request.response;
      switch (request.uri.path) {
        case '/emby/master.m3u8':
          out.statusCode = 302;
          out.headers.set('location', '/emby/hls/live.m3u8');
        case '/emby/hls/live.m3u8':
          out.headers.contentType = ContentType('application', 'x-mpegURL');
          out.write('#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key"\nclip.ts\n');
        case '/emby/hls/clip.ts':
          out.statusCode = 206;
          out.headers.set('content-range', 'bytes 2-3/5');
          out.write('cd');
        case '/emby/hls/key':
          out.write('key-fixture');
        default:
          out.statusCode = 404;
      }
      await out.close();
    });

    final origin = Uri.parse('http://emby-media-test.invalid/emby/');
    final diagnosticId = DiagnosticLog.newId();
    final source = DesktopMediaSource(
      route: EmbyRoute(
        baseUri: origin,
        proxy: EmbyProxy(host: '127.0.0.1', port: proxy.port),
      ),
      headers: const {'X-Emby-Token': 'test-fixture-token'},
      diagnosticId: diagnosticId,
    );
    await source.start();
    addTearDown(source.close);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));

    final manifest = source.expose(origin.resolve('master.m3u8'), hls: true);
    final request = await client.getUrl(manifest);
    final response = await request.close();
    final playlist = await utf8.decoder.bind(response).join();
    expect(response.statusCode, 200);
    expect(playlist, isNot(contains('emby-media-test.invalid')));
    expect(playlist, isNot(contains('test-fixture-token')));
    final urls = RegExp(r'http://127\.0\.0\.1:[^"\s]+')
        .allMatches(playlist)
        .map((m) => Uri.parse(m[0]!))
        .toList();
    final key = await (await client.getUrl(urls.first)).close();
    expect(await utf8.decoder.bind(key).join(), 'key-fixture');
    final clip = await client.getUrl(urls.last);
    clip.headers.set('Range', 'bytes=2-3');
    final range = await clip.close();
    expect(range.statusCode, 206);
    expect(range.headers.value('content-range'), 'bytes 2-3/5');
    expect(await utf8.decoder.bind(range).join(), 'cd');
    expect(requests, [
      ('/emby/master.m3u8', null, 'test-fixture-token'),
      ('/emby/hls/live.m3u8', null, 'test-fixture-token'),
      ('/emby/hls/key', null, 'test-fixture-token'),
      ('/emby/hls/clip.ts', 'bytes=2-3', 'test-fixture-token'),
    ]);

    final missing = source.expose(
      origin.resolve('missing.m3u8?api_key=private-fixture-value'),
      hls: true,
    );
    final missingResponse = await (await client.getUrl(missing)).close();
    expect(missingResponse.statusCode, 404);
    await missingResponse.drain<void>();
    final failure = source.recentFailure!;
    expect(failure.id, diagnosticId);
    expect(failure.statusCode, 404);
    expect(failure.context['resource'], 'playlist');
    final log = await failure.relatedLog();
    expect(log, contains('"id":"$diagnosticId"'));
    expect(log, isNot(contains('private-fixture-value')));
    expect(log, isNot(contains('test-fixture-token')));

    expect(
      () => source.expose(Uri.parse('http://emby-media-test.invalid/private')),
      throwsFormatException,
    );
  });
}
