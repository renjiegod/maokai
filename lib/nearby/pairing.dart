import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../emby/emby.dart';
import '../storage/storage_models.dart';
import 'discovery.dart';
import 'share_server.dart';

Future<({StorageConnection storage, String password})> connectNearby(
  NearbyDevice device,
  String code,
) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..findProxy = (_) => 'DIRECT';
  try {
    final endpoint = Uri(
      scheme: 'http',
      host: device.address.address,
      port: device.port,
      path: '$nearbyRoot/connect',
    );
    final password = await (() async {
      final request = await client.postUrl(endpoint);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $code');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw switch (response.statusCode) {
          HttpStatus.unauthorized => const StorageException(
            EmbyErrorKind.unauthorized,
            '连接码不正确。请核对共享设备显示的连接码。',
          ),
          HttpStatus.tooManyRequests => const StorageException(
            EmbyErrorKind.unauthorized,
            '连接码尝试次数过多。请等一分钟后重试。',
          ),
          _ => const StorageException(
            EmbyErrorKind.invalidAddress,
            '这个地址没有可连接的 Maokai 视频共享。',
          ),
        };
      }
      final buffer = <int>[];
      await for (final chunk in response) {
        if (buffer.length + chunk.length > 36) {
          throw const FormatException('Invalid share response');
        }
        buffer.addAll(chunk);
      }
      final value = ascii.decode(buffer);
      if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(value)) {
        throw const FormatException('Invalid share response');
      }
      return value;
    })().timeout(const Duration(seconds: 8));
    return (
      storage: StorageConnection(
        id: 'nearby:${device.endpoint}',
        name: '${device.name} · ${device.address.address}',
        protocol: StorageProtocol.webdav,
        host: device.address.address,
        port: device.port,
        path: nearbyRoot,
        username: nearbyUser,
      ),
      password: password,
    );
  } on FormatException {
    throw const StorageException(
      EmbyErrorKind.invalidResponse,
      '设备返回了无法识别的响应。请确认对方已在 Maokai 开启共享。',
    );
  } on TimeoutException {
    throw const StorageException(
      EmbyErrorKind.timeout,
      '连接超时。请确认设备在同一 Wi-Fi，且共享页面仍打开。',
    );
  } on IOException {
    throw const StorageException(
      EmbyErrorKind.network,
      '无法连接共享设备。请确认地址正确、设备在同一 Wi-Fi，且共享页面仍打开。',
    );
  } finally {
    client.close(force: true);
  }
}
