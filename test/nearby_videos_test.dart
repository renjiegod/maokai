import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/nearby/discovery.dart';
import 'package:maokai/nearby/pairing.dart';
import 'package:maokai/nearby/pairing_store.dart';
import 'package:maokai/nearby/share_entries.dart';
import 'package:maokai/nearby/share_server.dart';
import 'package:maokai/storage/storage_models.dart';
import 'package:maokai/storage/storage_repository.dart';
import 'package:maokai/storage/stream_server.dart';
import 'package:maokai/storage/webdav_client.dart';

class _Bytes implements StreamSource {
  const _Bytes(this.bytes);

  final List<int> bytes;

  @override
  int get length => bytes.length;

  @override
  Future<Stream<List<int>>> open(int start, int? end) async =>
      Stream.value(bytes.sublist(start, end == null ? null : end + 1));
}

/// Route private fixture addresses to loopback even on a runner without LAN.
class _LoopbackHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (uri, _, _) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, uri.port);
}

void main() {
  test('only accepts private IPv4 addresses with a port for nearby shares', () {
    final device = NearbyDevice.fromEndpoint(' 192.168.4.20:32083 ');
    expect(device?.endpoint, '192.168.4.20:32083');
    for (final address in [
      '192.168.4.20',
      '192.168.4.20:0',
      '192.168.4.20:65536',
      '192.168.4.20:32083/other',
      'http://192.168.4.20:32083',
      '8.8.8.8:32083',
      'localhost:32083',
      '127.0.0.1:32083',
    ]) {
      expect(NearbyDevice.fromEndpoint(address), isNull, reason: address);
    }
  });

  test('nearby shares authorize the list and playback independently', () async {
    final identity = await NearbyPairingStore(secrets: MemorySecretStore())
        .shareIdentity(NearbyDeviceKind.mac);
    final share = await NearbyShareServer.start(
      SharedFolder(
        '所选视频',
        () async => const [
          SharedFile('假日 & 家庭.mp4', _Bytes([0, 1, 2, 3, 4, 5])),
          SharedFile('假日 & 家庭.mp4', _Bytes([6, 7])),
          SharedFile('private.txt', _Bytes([8, 9])),
        ],
      ),
      [InternetAddress.loopbackIPv4],
      identity: identity,
    );
    final connection = StorageConnection(
      id: 'test-nearby',
      name: '附近视频',
      protocol: StorageProtocol.webdav,
      host: InternetAddress.loopbackIPv4.address,
      port: share.port,
      path: nearbyRoot,
      username: nearbyUser,
    );
    final http = HttpClient();
    addTearDown(() => http.close(force: true));
    addTearDown(share.close);

    Uri url([String suffix = '']) => Uri.parse(
      'http://${connection.host}:${connection.port}$nearbyRoot/$suffix',
    );
    Future<HttpClientResponse> request(
      String method,
      Uri uri, {
      String? authorization,
      String? range,
    }) async {
      final request = await http.openUrl(method, uri);
      if (authorization != null) {
        request.headers.set(HttpHeaders.authorizationHeader, authorization);
      }
      if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
      return request.close();
    }

    Future<int> status(Future<HttpClientResponse> request) async {
      final response = await request;
      await response.drain<void>();
      return response.statusCode;
    }

    final file = url(Uri.encodeComponent('假日 & 家庭.mp4'));
    expect(await status(request('PROPFIND', url())), HttpStatus.unauthorized);
    expect(await status(request('HEAD', file)), HttpStatus.unauthorized);
    expect(await status(request('GET', file)), HttpStatus.unauthorized);

    final pair = await request(
      'POST',
      url('connect'),
      authorization: 'Bearer ${share.code}',
    );
    expect(pair.statusCode, HttpStatus.ok);
    final password = await ascii.decodeStream(pair);

    final client = WebDavClient(connection, password: password);
    addTearDown(client.close);
    final items = await client.list('/');
    expect(items.map((entry) => entry.name), [
      '假日 & 家庭.mp4',
      '假日 & 家庭 (2).mp4',
    ]);
    expect(items.first.size, 6);
    final stream = await client.stream(items.first);

    for (var attempt = 0; attempt < 5; attempt++) {
      expect(
        await status(
          request('POST', url('connect'), authorization: 'Bearer wrong'),
        ),
        HttpStatus.unauthorized,
      );
    }
    expect(
      await status(
        request('POST', url('connect'), authorization: 'Bearer ${share.code}'),
      ),
      HttpStatus.tooManyRequests,
    );

    final response = await request('GET', stream.url, range: 'bytes=2-4');
    expect(response.statusCode, HttpStatus.partialContent);
    expect(
      response.headers.value(HttpHeaders.contentRangeHeader),
      'bytes 2-4/6',
    );
    expect(await response.expand((bytes) => bytes).toList(), [2, 3, 4]);
    expect(
      await status(request('GET', stream.url, range: 'bytes=6-')),
      HttpStatus.requestedRangeNotSatisfiable,
    );

    final authorization =
        'Basic ${base64Encode(utf8.encode('$nearbyUser:$password'))}';
    expect(
      await status(
        request('GET', url('private.txt'), authorization: authorization),
      ),
      HttpStatus.notFound,
    );
    expect(
      await status(
        request(
          'GET',
          url('a%2f..${Uri.encodeComponent('/假日 & 家庭.mp4')}'),
          authorization: authorization,
        ),
      ),
      HttpStatus.notFound,
    );
    expect(
      await status(request('DELETE', file, authorization: authorization)),
      HttpStatus.methodNotAllowed,
    );

    await share.close();
    await expectLater(
      request('GET', file, authorization: authorization),
      throwsA(isA<IOException>()),
    );
  });

  test(
    'saved pairing works after both apps restart and the endpoint moves',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final hostSecrets = MemorySecretStore();
        final viewerSecrets = MemorySecretStore();
        final folder = SharedFolder(
          '视频',
          () async => const [
            SharedFile('电影.mp4', _Bytes([0, 1, 2, 3])),
          ],
        );
        Future<NearbyShareServer> start({bool legacy = false}) async {
          final identity = legacy
              ? null
              : await NearbyPairingStore(secrets: hostSecrets)
                    .shareIdentity(NearbyDeviceKind.mac);
          final server = await NearbyShareServer.start(folder, [
            InternetAddress.loopbackIPv4,
          ], identity: identity);
          addTearDown(server.close);
          return server;
        }

        final first = await start();
        final viewer = NearbyPairingStore(secrets: viewerSecrets);
        final original = NearbyDevice.fromEndpoint(
          '192.168.4.20:${first.port}',
        )!;
        final paired = await connectNearby(original, first.code);
        await viewer.remember(paired.saved!);

        // Reload the viewer's saved pairing, as a new process would.
        final restartedViewer = NearbyPairingStore(secrets: viewerSecrets);
        final saved = await restartedViewer.saved();
        expect(saved.single.device.id, first.deviceId);
        final resumed = (await resumeNearby(original, saved))!;
        expect(resumed.saved, isNull);

        final second = await start();
        expect(second.deviceId, first.deviceId);
        expect(second.port, isNot(first.port));
        await first.close();
        final moved = NearbyDevice.fromEndpoint('192.168.4.21:${second.port}')!;
        final onNewAddress = (await resumeNearby(moved, saved))!;
        expect(onNewAddress.saved!.device.endpoint, moved.endpoint);

        final stale = WebDavClient(
          onNewAddress.storage,
          password: resumed.password,
        );
        addTearDown(stale.close);
        await expectLater(
          stale.list('/'),
          throwsA(
            isA<StorageException>().having(
              (error) => error.kind,
              'kind',
              EmbyErrorKind.unauthorized,
            ),
          ),
        );
        final client = WebDavClient(
          onNewAddress.storage,
          password: onNewAddress.password,
        );
        addTearDown(client.close);
        expect((await client.list('/')).single.name, '电影.mp4');

        await restartedViewer.remember(onNewAddress.saved!);
        final updated = await restartedViewer.saved();
        expect(updated.single.device.endpoint, moved.endpoint);
        final legacy = await start(legacy: true);
        final legacyDevice = NearbyDevice.fromEndpoint(
          '192.168.4.22:${legacy.port}',
        )!;
        expect(await resumeNearby(legacyDevice, updated), isNull);
        expect((await connectNearby(legacyDevice, legacy.code)).saved, isNull);

        await restartedViewer.forget(second.deviceId!);
        expect(await restartedViewer.saved(), isEmpty);
        expect(
          await resumeNearby(moved, await restartedViewer.saved()),
          isNull,
        );
      }, _LoopbackHttp());
    },
  );

  test('an advertised device ID alone cannot resume a saved pairing', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final identity = await NearbyPairingStore(secrets: MemorySecretStore())
          .shareIdentity(NearbyDeviceKind.mac);
      final impostor = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => impostor.close(force: true));
      final device = NearbyDevice.fromEndpoint(
        '192.168.4.20:${impostor.port}',
        id: identity.id,
      )!;
      final pairing = identity.pairing(newNearbyId());
      final attemptedCredentials = <String?>[];
      impostor.listen((request) async {
        attemptedCredentials.add(
          request.headers.value(HttpHeaders.authorizationHeader),
        );
        final session = newNearbyId();
        request.response.write(
          jsonEncode({
            'id': identity.id,
            'kind': 'mac',
            'session': session,
            'proof': pairing.proof(newNearbyId(), session),
          }),
        );
        await request.response.close();
      });
      await expectLater(
        resumeNearby(device, [SavedNearbyDevice(device, pairing)]),
        throwsA(
          isA<StorageException>().having(
            (error) => error.kind,
            'kind',
            EmbyErrorKind.unauthorized,
          ),
        ),
      );
      expect(attemptedCredentials, [null]);
    }, _LoopbackHttp());
  });

  test(
    'a shared directory lists live subfolders and serves selected media only',
    () async {
      final fixture = await Directory.systemTemp.createTemp('maokai-share-');
      addTearDown(() => fixture.delete(recursive: true));
      final folder = await Directory('${fixture.path}/shared').create();
      final shows = await Directory('${folder.path}/剧集 #1').create();
      final outside = await Directory('${fixture.path}/private').create();
      final outsideFile = await File('${outside.path}/private.mp4')
          .writeAsBytes([92, 93]);
      await File('${shows.path}/第一集.mp4').writeAsBytes([12, 14, 16, 18, 20]);
      await File('${shows.path}/第一集.srt').writeAsString('subtitle');
      await File('${shows.path}/private.txt').writeAsString('hidden');
      if (!Platform.isWindows) {
        await Link('${folder.path}/other').create(outside.path);
        await Link('${shows.path}/other.mp4').create(outsideFile.path);
      }

      final root = await shareLocalFolder(folder.path);
      final server = await NearbyShareServer.start(root, [
        InternetAddress.loopbackIPv4,
      ]);
      addTearDown(server.close);
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final url = Uri.parse(
        'http://127.0.0.1:${server.port}$nearbyRoot/connect',
      );
      final pair = await http.postUrl(url);
      pair.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${server.code}',
      );
      final response = await pair.close();
      expect(response.statusCode, HttpStatus.ok);
      final password = await ascii.decodeStream(response);

      final client = WebDavClient(
        StorageConnection(
          id: 'folder',
          name: '共享目录',
          protocol: StorageProtocol.webdav,
          host: '127.0.0.1',
          port: server.port,
          path: nearbyRoot,
          username: nearbyUser,
        ),
        password: password,
      );
      addTearDown(client.close);
      final folders = await client.list('/');
      expect(folders.map((entry) => entry.name), ['剧集 #1']);
      final series = folders.single;
      expect(series.isDirectory, isTrue);
      final media = await client.list(series.path);
      expect(
        media.map((entry) => entry.name),
        unorderedEquals(['第一集.mp4', '第一集.srt']),
      );
      expect(media.firstWhere((entry) => entry.isVideo).size, 5);
      await File('${shows.path}/第二集.mp4').writeAsBytes([21, 22, 23]);
      final refreshed = await client.list(series.path);
      expect(refreshed.any((entry) => entry.name == '第二集.mp4'), isTrue);

      final published = await client.stream(
        media.firstWhere((entry) => entry.isVideo),
      );
      final seek = await http.getUrl(published.url);
      seek.headers.set(HttpHeaders.rangeHeader, 'bytes=2-');
      final ranged = await seek.close();
      expect(ranged.statusCode, HttpStatus.partialContent);
      expect(await ranged.expand((bytes) => bytes).toList(), [16, 18, 20]);

      for (final suffix in [
        'other/private.mp4',
        '${Uri.encodeComponent(series.name)}/other.mp4',
        '%2E%2E/private/private.mp4',
        '${Uri.encodeComponent(series.name)}%2F..%2Fprivate/private.mp4',
      ]) {
        final get = await http.getUrl(url.resolve(suffix));
        get.headers.set(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode('$nearbyUser:$password'))}',
        );
        final denied = await get.close();
        expect(denied.statusCode, HttpStatus.notFound);
        await denied.drain<void>();
      }
    },
  );
}
