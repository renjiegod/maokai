import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/nearby/discovery.dart';
import 'package:maokai/nearby/share_server.dart';
import 'package:maokai/storage/storage_models.dart';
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
    final share = await NearbyShareServer.start(
      [
        (name: '假日 & 家庭.mp4', source: const _Bytes([0, 1, 2, 3, 4, 5])),
        (name: '假日 & 家庭.mp4', source: const _Bytes([6, 7])),
        (name: 'private.txt', source: const _Bytes([8, 9])),
      ],
      [InternetAddress.loopbackIPv4],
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
}
