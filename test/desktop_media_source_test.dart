import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/desktop_media_source.dart';
import 'package:maokai/playback/media_redirect.dart';

void main() {
  test('HTTPS is required after an upgrade, even on return to the route', () {
    final origin = Uri.parse('http://origin.example/emby/');
    final route = EmbyRoute(baseUri: origin);
    final cdn = resolveMediaRedirect(route, (
      uri: origin,
      external: false,
    ), 'https://cdn.example/video?sig=ok&X-Emby-Authorization=private');
    expect(cdn, (
      uri: Uri.parse('https://cdn.example/video?sig=ok'),
      external: true,
    ));
    expect(
      () => resolveMediaRedirect(route, cdn, origin.toString()),
      throwsA(
        isA<MediaRedirectException>().having(
          (e) => e.reason,
          'reason',
          'https_downgrade',
        ),
      ),
    );
  });

  test('direct media connections reject loopback DNS results', () async {
    await expectLater(
      connectPublicMedia(Uri.parse('https://localhost/movie'), null, null),
      throwsA(
        isA<MediaRedirectException>().having(
          (e) => e.reason,
          'reason',
          'local_target',
        ),
      ),
    );
  });

  group('redirected media', () {
    final origin = Uri.parse('http://origin.example/emby/');
    late HttpServer proxy;
    late DesktopMediaSource source;
    late HttpClient client;
    late List<HttpRequest> requests;
    late void Function(HttpRequest) reply;

    setUp(() async {
      requests = [];
      proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxy.close(force: true));
      proxy.listen((request) async {
        requests.add(request);
        reply(request);
        await request.response.close();
      });
      source = DesktopMediaSource(
        route: EmbyRoute(
          baseUri: origin,
          proxy: EmbyProxy(host: '127.0.0.1', port: proxy.port),
        ),
        headers: const {
          'X-Emby-Token': 'private-token',
          'X-Emby-Authorization': 'private-id',
          'Authorization': 'private-auth',
          'Cookie': 'private-cookie',
        },
      );
      addTearDown(source.close);
      await source.start();
      client = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => client.close(force: true));
    });

    void redirect(HttpRequest request, String location, {int status = 302}) {
      request.response.statusCode = status;
      request.response.headers.set('location', location);
    }

    test('closing the relay interrupts a stalled upstream request', () async {
      final stalled = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => stalled.close(force: true));
      final waiting = Completer<void>();
      stalled.listen((request) {
        waiting.complete();
      });
      final base = Uri.parse('http://127.0.0.1:${stalled.port}/emby/');
      final relay = DesktopMediaSource(
        route: EmbyRoute(baseUri: base),
        headers: const {},
      );
      await relay.start();
      final request = await client.getUrl(relay.expose(base.resolve('video')));
      final done = request
          .close()
          .then<void>((response) => response.drain<void>())
          .onError<IOException>((_, _) {});
      await waiting.future.timeout(const Duration(seconds: 2));
      await relay.close().timeout(const Duration(seconds: 2));
      await done.timeout(const Duration(seconds: 2));
      expect(relay.recentFailure, isNull);
    });

    test('GET ranges and HEAD follow signed redirects anonymously', () async {
      const signed = 'sig=a%2Bb+z&k=1&k=2&flag&encoded=%2F';
      reply = (request) {
        switch (request.uri.path) {
          case '/emby/movie':
            redirect(request, '/emby/next', status: 307);
          case '/emby/next':
            redirect(
              request,
              '//cdn.example/file?Api_Key=private-token&$signed'
              '&x-emby-token=bad&X-MediaBrowser-Token=bad&access%5Ftoken=bad',
            );
          case '/file':
            redirect(request, 'video?$signed&api_key=bad', status: 308);
          case '/video':
            request.response.statusCode = 206;
            request.response.headers.set('Content-Range', 'bytes 3-4/8');
            request.response.contentLength = 2;
            if (request.method == 'GET') request.response.write('de');
        }
      };
      final movie = source.expose(origin.resolve('movie'));
      for (final method in ['GET', 'HEAD']) {
        requests.clear();
        final request = await client.openUrl(method, movie);
        request.headers.set('Range', 'bytes=3-4');
        final response = await request.close();
        expect(response.statusCode, 206);
        expect(response.headers.value('content-range'), 'bytes 3-4/8');
        expect(
          await utf8.decoder.bind(response).join(),
          method == 'GET' ? 'de' : '',
        );
        expect(requests, hasLength(4));
        for (final sent in requests) {
          expect(sent.method, method);
          expect(sent.headers.value('range'), 'bytes=3-4');
          expect(sent.headers.value('accept-encoding'), 'identity');
        }
        for (final trusted in requests.take(2)) {
          expect(trusted.headers.value('X-Emby-Token'), 'private-token');
        }
        for (final external in requests.skip(2)) {
          expect(external.uri.host, 'cdn.example');
          expect(external.uri.query, signed);
          expect(external.headers.toString(), isNot(contains('private-')));
        }
      }
      expect(source.recentFailure, isNull);
      expect(
        () => source.expose(Uri.parse('http://cdn.example/video')),
        throwsFormatException,
      );
    });

    test(
      'leaving the Emby path does not restore auth on a bounce back',
      () async {
        reply = (request) {
          switch (request.uri.path) {
            case '/emby/movie':
              redirect(request, '/other?api_key=private-token');
            case '/other':
              redirect(request, '/emby/return?x-emby-token=bad');
            default:
              request.response.statusCode = 403;
          }
        };
        final response = await (await client.getUrl(
          source.expose(origin.resolve('movie')),
        )).close();
        await response.drain<void>();
        expect(response.statusCode, 403);
        expect(requests, hasLength(3));
        for (final sent in requests.skip(1)) {
          expect(sent.uri.query, isEmpty);
          expect(sent.headers.toString(), isNot(contains('private-')));
        }
        expect(source.recentFailure?.code, 'external_resource_auth');
      },
    );

    test('redirected HLS children stay anonymous and local to the player', () async {
      final key = origin.resolve('key');
      final trustedKey = source.expose(key);
      reply = (request) {
        switch (request.uri.path) {
          case '/emby/start':
            redirect(request, 'http://cdn.example/folder/list.m3u8?sig=secret');
          case '/folder/list.m3u8':
            request.response.write(
              '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="$key"\npart.ts?sig=secret&api_key=bad\n',
            );
          default:
            request.response.write('ok');
        }
      };
      final start = source.expose(origin.resolve('start'), hls: true);
      final request = await client.getUrl(start);
      request.headers.set('Range', 'bytes=0-');
      final response = await request.close();
      expect(requests[1].headers.value('range'), isNull);
      final playlist = await utf8.decoder.bind(response).join();
      expect(response.statusCode, 200);
      expect(playlist, isNot(contains('secret')));
      expect(playlist, isNot(contains('.example')));
      final urls = RegExp(r'http://127\.0\.0\.1:[^"\s]+')
          .allMatches(playlist)
          .map((m) => Uri.parse(m[0]!))
          .toList();
      expect(urls, hasLength(2));
      expect(urls.first, isNot(trustedKey));
      for (final uri in [...urls, trustedKey]) {
        final resource = await (await client.getUrl(uri)).close();
        expect(await utf8.decoder.bind(resource).join(), 'ok');
      }
      expect(requests[2].headers.value('X-Emby-Token'), isNull);
      expect(
        requests[3].uri.toString(),
        'http://cdn.example/folder/part.ts?sig=secret',
      );
      expect(requests[3].headers.value('X-Emby-Token'), isNull);
      expect(requests.last.headers.value('X-Emby-Token'), 'private-token');
    });

    for (final location in [
      'file:///invalid',
      'http://name:private-password@cdn.example/video',
      'http://127.0.0.1/secret',
      'http://[::1]/secret',
      'http://[::ffff:192.168.0.1]/secret',
      'http://169.254.169.254/secret',
      'http://router.local/secret',
      'http://cdn.example:99999/secret',
      'http://[invalid',
    ]) {
      test('rejects unsafe media location $location', () async {
        reply = (request) => redirect(request, '$location?sig=private-value');
        final response = await (await client.getUrl(
          source.expose(origin.resolve('movie')),
        )).close();
        await response.drain<void>();
        expect(response.statusCode, 502);
        expect(requests, hasLength(1));
        final error = source.recentFailure!;
        expect(error.code, 'media_redirect_blocked');
        expect(error.context['relayReason'], 'untrusted_media_redirect');
        expect(await error.relatedLog(), isNot(contains('private-')));
      });
    }

    test('redirect loops stop at five hops', () async {
      reply = (request) => redirect(request, '/emby/loop');
      final response = await (await client.getUrl(
        source.expose(origin.resolve('movie')),
      )).close();
      await response.drain<void>();
      expect(response.statusCode, 502);
      expect(requests, hasLength(6));
      expect(source.recentFailure?.code, 'media_redirect_limit');
    });
  });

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
