import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/updates/release.dart';

final _manifestUri = Uri.parse(
  'https://updates.example.test/maokai/latest.json',
);
const _mobile = 'app-arm64-v8a-mobile-release.apk';
const _tv = 'app-arm64-v8a-tv-release.apk';
const _mac = 'Maokai-macOS-arm64.pkg';
const _windowsSetup = 'Maokai-Windows-x64-Setup.exe';
const _windowsZip = 'Maokai-Windows-x64.zip';
const _bytes = [1, 2, 3, 4];
final _checksum = sha256.convert(_bytes).toString();

Map<String, Object> _asset(String name, {String? digest}) => {
  'name': name,
  'size': _bytes.length,
  'sha256': digest ?? _checksum,
};

Map<String, Object> _release(List<Map<String, Object>> assets) => {
  'schema': 1,
  'version': '0.10.0',
  'build': 4,
  'notes': 'Playback improvements',
  'assets': assets,
};

UpdateRelease? _select(
  Object? manifest, {
  String version = '0.9.9',
  String asset = _tv,
}) => selectUpdate(
  manifest,
  manifestUri: _manifestUri,
  installedVersion: version,
  assetName: asset,
);

class _Adapter implements HttpClientAdapter {
  _Adapter(this.response);

  final ResponseBody Function(Uri) response;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => response(options.uri);

  @override
  void close({bool force = false}) {}
}

void main() {
  test('maokai-server manifest lists absolute GitHub package URLs', () {
    Map<String, Object> manifest(String name, String url) => {
      'schema': 2,
      'version': '0.10.0',
      'tag': 'v0.10.0',
      'notes': '新版本',
      'assets': [
        {..._asset(name), 'url': url},
      ],
    };
    const github =
        'https://github.com/renjiegod/maokai/releases/download/v0.10.0/';
    final release = _select(manifest(_tv, '$github$_tv'))!;
    expect(release.url.toString(), '$github$_tv');
    expect(release.checksum, _checksum);
    expect(release.notes, '新版本');

    final alias = _select(
      manifest(
        'Maokai-Android-TV-arm64-v8a.apk',
        '${github}Maokai-Android-TV-arm64-v8a.apk',
      ),
    )!;
    expect(alias.name, 'Maokai-Android-TV-arm64-v8a.apk');

    expect(_select(manifest(_tv, '$github$_tv'), version: '0.10.0'), isNull);
    expect(
      () => _select(manifest(_tv, 'https://evil.example/$_tv')),
      throwsA(
        isA<UpdateFailure>().having(
          (e) => e.code,
          'code',
          'missing_update_asset',
        ),
      ),
    );
    expect(
      () => _select(manifest(_tv, 'http://github.com/$_tv')),
      throwsA(isA<UpdateFailure>()),
    );
    expect(
      _select(manifest(_tv, 'https://updates.example.test/files/$_tv'))!
          .url
          .host,
      'updates.example.test',
    );
  });

  test(
    'checks stable versions numerically and selects only the build’s asset',
    () {
      const names = [_mobile, _tv, _mac, _windowsSetup];
      final manifest = _release([...names, _windowsZip].map(_asset).toList());
      for (final name in names) {
        final offer = _select(manifest, asset: name)!;
        expect(offer.name, name);
        expect(offer.version, '0.10.0');
        expect(offer.checksum, _checksum);
        expect(offer.url, _manifestUri.resolve('releases/0.10.0+4/$name'));
      }
      expect(_select(manifest, version: '0.10.0+4'), isNull);
      expect(_select(manifest, version: '0.10.1'), isNull);
      expect(_select(manifest, version: '0.10.0-rc.1'), isNotNull);
    },
  );

  test(
    'rejects invalid manifests and missing or ambiguous platform assets',
    () {
      final asset = _asset(_tv);
      final invalid = [
        _release([asset])..['schema'] = 2,
        _release([asset])..['version'] = '0.10.0-rc.1',
        _release([asset])..['build'] = 0,
        _release([_asset(_mobile)]),
        _release([asset, asset]),
        _release([_asset(_tv, digest: '123')]),
      ];
      for (final manifest in invalid) {
        expect(() => _select(manifest), throwsA(isA<UpdateFailure>()));
      }
      expect(
        () => _select(
          _release([_asset('../update.exe')]),
          asset: '../update.exe',
        ),
        throwsA(isA<UpdateFailure>()),
      );
    },
  );

  test(
    'selects the matching public GitHub Release for older versions',
    () async {
      const repository = 'renjiegod/maokai';
      const publicAsset = 'Maokai-Android-TV-arm64-v8a.apk';
      final dio = Dio()
        ..httpClientAdapter = _Adapter((uri) {
          expect(
            uri.toString(),
            'https://api.github.com/repos/$repository/releases/latest',
          );
          return ResponseBody.fromString(
            jsonEncode({
              'tag_name': 'v0.10.0',
              'draft': false,
              'prerelease': false,
              'assets': [
                {
                  'name': publicAsset,
                  'state': 'uploaded',
                  'size': _bytes.length,
                  'digest': 'sha256:$_checksum',
                },
              ],
            }),
            200,
          );
        });
      final client = UpdateClient.github(repository, dio: dio);
      addTearDown(client.close);
      expect(await client.check(version: '0.10.0', asset: _tv), isNull);
      await expectLater(
        client.check(version: '0.9.9', asset: _mobile),
        throwsA(isA<UpdateFailure>()),
      );
      final release = (await client.check(version: '0.9.9', asset: _tv))!;
      expect(release.name, publicAsset);
      expect(release.checksum, _checksum);
      expect(
        release.url.toString(),
        'https://github.com/$repository/releases/download/v0.10.0/$publicAsset',
      );
    },
  );

  test(
    'checks a static web directory and downloads its matching package',
    () async {
      final cache = await Directory.systemTemp.createTemp(
        'maokai-static-update-',
      );
      addTearDown(() => cache.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        switch (request.uri.path) {
          case '/maokai/latest.json':
            expect(request.headers.value('cache-control'), 'no-cache');
            request.response.headers.contentType = ContentType.json;
            request.response.write(jsonEncode(_release([_asset(_mac)])));
          case '/maokai/releases/0.10.0+4/$_mac':
            request.response.add(_bytes);
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
      final uri = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.port,
        path: '/maokai/latest.json',
      );
      final client = UpdateClient(uri.toString());
      addTearDown(client.close);
      final release = await client.check(version: '0.9.9', asset: _mac);
      final downloaded = await client.download(
        release!,
        cache,
        onProgress: (_) {},
        onVerify: () {},
      );
      expect(await downloaded.readAsBytes(), _bytes);
    },
  );

  test(
    'only exposes the final package after size and SHA-256 verify',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'maokai-update-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final release = _select(_release([_asset(_tv)]))!;
      var served = _bytes;
      var redirect = '/maokai/download/object';
      final requests = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _Adapter((uri) {
          requests.add(uri.path);
          if (uri == release.url) {
            return ResponseBody.fromString(
              '',
              302,
              headers: {
                'location': [redirect],
              },
            );
          }
          expect(uri.host, _manifestUri.host);
          return ResponseBody.fromBytes(served, 200);
        });
      final client = UpdateClient(_manifestUri.toString(), dio: dio);
      addTearDown(client.close);
      Future<File> download() => client.download(
        release,
        directory,
        onProgress: (_) {},
        onVerify: () {},
      );

      final verified = await download();
      expect(requests, [release.url.path, '/maokai/download/object']);
      expect(await verified.readAsBytes(), _bytes);
      expect(await verified.parent.list().toList(), hasLength(1));

      for (final invalid in [
        [1, 9, 3, 4],
        [1],
        [1, 2, 3, 4, 5],
      ]) {
        served = invalid;
        await expectLater(
          download(),
          throwsA(
            isA<UpdateFailure>().having(
              (e) => e.code,
              'code',
              'update_checksum',
            ),
          ),
        );
      }
      redirect = 'https://example.com/object';
      await expectLater(
        download(),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.code,
            'code',
            'invalid_update_url',
          ),
        ),
      );
      expect(await directory.list().toList(), hasLength(1));
    },
  );
  group('interrupted downloads', () {
    final payload = List<int>.generate(64 * 1024, (i) => i * 7 % 251);
    final checksum = sha256.convert(payload).toString();

    Future<(UpdateClient, UpdateRelease, Directory, List<String?>)> serve(
      Future<void> Function(HttpRequest request, int attempt) handle,
    ) async {
      final cache = await Directory.systemTemp.createTemp('maokai-resume-');
      addTearDown(() => cache.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final ranges = <String?>[];
      server.listen((request) async {
        if (request.uri.path == '/maokai/latest.json') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              ..._release([]),
              'assets': [
                {'name': _tv, 'size': payload.length, 'sha256': checksum},
              ],
            }),
          );
          await request.response.close();
          return;
        }
        ranges.add(request.headers.value('range'));
        await handle(request, ranges.length);
      });
      final client = UpdateClient(
        'http://127.0.0.1:${server.port}/maokai/latest.json',
        retryDelay: Duration.zero,
      );
      addTearDown(client.close);
      final release = await client.check(version: '0.9.9', asset: _tv);
      return (client, release!, cache, ranges);
    }

    Future<void> cutOff(HttpRequest request, List<int> body) async {
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket
        ..add(
          utf8.encode(
            'HTTP/1.1 200 OK\r\n'
            'content-length: ${body.length}\r\n'
            'connection: close\r\n\r\n',
          ),
        )
        ..add(body.sublist(0, body.length ~/ 2));
      await socket.flush();
      socket.destroy();
    }

    test('resume with Range from the bytes already written', () async {
      final (client, release, cache, ranges) = await serve((
        request,
        attempt,
      ) async {
        if (attempt == 1) return cutOff(request, payload);
        final start = int.parse(
          RegExp(r'bytes=(\d+)-')
              .firstMatch(request.headers.value('range')!)!
              .group(1)!,
        );
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(
            'content-range',
            'bytes $start-${payload.length - 1}/${payload.length}',
          )
          ..add(payload.sublist(start));
        await request.response.close();
      });
      final progress = <int>[];
      final file = await client.download(
        release,
        cache,
        onProgress: progress.add,
        onVerify: () {},
      );
      expect(await file.readAsBytes(), payload);
      expect(ranges, hasLength(2));
      expect(ranges.first, isNull);
      expect(ranges.last, matches(RegExp(r'^bytes=[1-9]\d*-$')));
      expect(progress.last, payload.length);
    });

    test('start over when the server ignores Range', () async {
      final (client, release, cache, ranges) = await serve((
        request,
        attempt,
      ) async {
        if (attempt == 1) return cutOff(request, payload);
        request.response.add(payload);
        await request.response.close();
      });
      final file = await client.download(
        release,
        cache,
        onProgress: (_) {},
        onVerify: () {},
      );
      expect(await file.readAsBytes(), payload);
      expect(ranges.last, isNotNull);
    });

    test('give up after repeated attempts that receive nothing', () async {
      final (client, release, cache, ranges) = await serve((
        request,
        attempt,
      ) async {
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.destroy();
      });
      await expectLater(
        client.download(release, cache, onProgress: (_) {}, onVerify: () {}),
        throwsA(isA<DioException>()),
      );
      expect(ranges, hasLength(UpdateClient.maxStalls));
      expect(await cache.list().toList(), isEmpty);
    });
  });
}
