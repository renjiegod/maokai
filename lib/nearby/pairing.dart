import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../emby/emby.dart';
import '../storage/storage_models.dart';
import 'discovery.dart';
import 'pairing_store.dart';
import 'share_server.dart';

typedef NearbyConnection = ({
  StorageConnection storage,
  String password,
  SavedNearbyDevice? saved,
});

const _invalidResponse = StorageException(
  EmbyErrorKind.invalidResponse,
  '设备返回了无法识别的响应。请确认对方已在 Maokai 开启共享。',
);

const _deviceChanged = StorageException(
  EmbyErrorKind.invalidAddress,
  '保存的设备地址已变化。请重新搜索，或输入共享页面上的地址。',
);

Future<NearbyConnection> connectNearby(NearbyDevice device, String code) async {
  final body = (await _request(device, 'connect', code: code))!;
  if (_isSessionPassword(body)) return _connection(device, body);
  final response = _decode(body);
  final paired = _identified(device, response);
  final pairing = NearbyPairing.fromValues(response['pair'], response['key']);
  final password = response['password'];
  if (pairing == null || password is! String || !_isSessionPassword(password)) {
    throw _invalidResponse;
  }
  return _connection(
    paired,
    password,
    saved: SavedNearbyDevice(paired, pairing),
  );
}

typedef NearbyProxyAddress = ({NearbyDevice device, int port});

typedef PairedNearbyProxy = ({SavedNearbyDevice saved, int port});

Future<PairedNearbyProxy> pairNearbyProxy(
  NearbyDevice device, {
  required NearbyDeviceKind kind,
  required HttpClient client,
}) async {
  final response = _decode(
    (await _request(
      device,
      'proxy-pair',
      query: {'kind': kind.name},
      timeout: nearbyProxyApprovalTimeout + const Duration(seconds: 6),
      transport: client,
    ))!,
  );
  final paired = _identified(device, response);
  final pairing = NearbyPairing.fromValues(response['pair'], response['key']);
  if (pairing == null || response['proxyPort'] is! int) throw _invalidResponse;
  final saved = SavedNearbyDevice(paired, pairing);
  final address = await verifyNearbyProxy(saved, paired);
  if (address == null) throw _deviceChanged;
  return (saved: saved, port: address.port);
}

Future<NearbyProxyAddress?> verifyNearbyProxy(
  SavedNearbyDevice saved,
  NearbyDevice candidate,
) async {
  if (candidate.id != saved.device.id) return null;
  final challenge = newNearbyId();
  final pairing = saved.pairing;
  try {
    final body = await _request(
      candidate,
      'identity',
      query: {'pair': pairing.id, 'challenge': challenge},
      timeout: const Duration(seconds: 2),
    );
    if (body == null) return null;
    final response = _decode(body);
    final verified = _identified(candidate, response);
    final port = response['proxyPort'];
    final proof = response['proof'];
    if (port is! int ||
        port < 1 ||
        port > 65535 ||
        proof is! String ||
        !matchesNearbyProof(
          pairing.proxyProof(challenge, candidate.address.address, port),
          proof,
        )) {
      return null;
    }
    return (device: verified, port: port);
  } on StorageException {
    return null;
  }
}

Future<NearbyProxyAddress?> resolveNearbyProxy(
  SavedNearbyDevice saved,
  NearbyDevice? lastAddress,
) async {
  final current = lastAddress ?? saved.device;
  final known = await verifyNearbyProxy(saved, current);
  if (known != null) return known;
  final devices = await findNearbyDevices(
    proxy: true,
    exclude: [current.endpoint],
  );
  final matches = devices.where((device) => device.id == saved.device.id);
  final verified = await Future.wait(
    matches.take(8).map((device) => verifyNearbyProxy(saved, device)),
  );
  return verified.nonNulls.firstOrNull;
}

/// A manual address can also reconnect. Its unsigned identity only selects a
/// candidate key, which must verify a fresh challenge before use.
Future<NearbyConnection?> resumeNearby(
  NearbyDevice device,
  List<SavedNearbyDevice> saved,
) async {
  if (saved.isEmpty) return null;
  if (device.id == null) {
    final body = await _request(device, 'identity');
    if (body == null) return null;
    device = _identified(device, _decode(body));
  }
  final remembered = saved
      .where((item) => item.device.id == device.id)
      .firstOrNull;
  if (remembered == null) return null;

  final pairing = remembered.pairing;
  final challenge = newNearbyId();
  final body = await _request(
    device,
    'identity',
    query: {'pair': pairing.id, 'challenge': challenge},
  );
  if (body == null) throw _deviceChanged;
  final response = _decode(body);
  final verified = _identified(device, response);
  final session = response['session'];
  final proof = response['proof'];
  if (session is! String ||
      !isNearbyId(session) ||
      proof is! String ||
      !matchesNearbyProof(pairing.proof(challenge, session), proof)) {
    throw const StorageException(
      EmbyErrorKind.unauthorized,
      '无法验证已配对的设备。请确认共享设备后，忘记连接并重新配对。',
    );
  }
  return _connection(
    verified,
    pairing.playbackPassword(session),
    username: '$nearbyUser-${pairing.id}',
    saved: remembered.device.endpoint == verified.endpoint
        ? null
        : SavedNearbyDevice(verified, pairing),
  );
}

NearbyConnection _connection(
  NearbyDevice device,
  String password, {
  String username = nearbyUser,
  SavedNearbyDevice? saved,
}) => (
  storage: StorageConnection(
    id: 'nearby:${device.endpoint}',
    name: '${device.name} · ${device.address.address}',
    protocol: StorageProtocol.webdav,
    host: device.address.address,
    port: device.port,
    path: nearbyRoot,
    username: username,
  ),
  password: password,
  saved: saved,
);

NearbyDevice _identified(NearbyDevice device, Map<String, Object?> response) {
  final id = response['id'];
  final value = response['kind'];
  final kind = value is String ? NearbyDeviceKind.fromName(value) : null;
  if (!isNearbyId(id) || kind == null) throw _invalidResponse;
  if (device.id != null && device.id != id) throw _deviceChanged;
  return NearbyDevice.fromEndpoint(
    device.endpoint,
    name: kind.label,
    id: id as String,
  )!;
}

bool _isSessionPassword(String value) =>
    value.length == 36 && _sessionPattern.hasMatch(value);

final _sessionPattern = RegExp(r'^[0-9a-f-]{36}$');

Map<String, Object?> _decode(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map<String, Object?>) return decoded;
  } on FormatException {
    throw _invalidResponse;
  }
  throw _invalidResponse;
}

Future<String?> _request(
  NearbyDevice device,
  String action, {
  String? code,
  Map<String, String>? query,
  Duration timeout = const Duration(seconds: 8),
  HttpClient? transport,
}) async {
  final approval = action == 'proxy-pair';
  final client = (transport ?? HttpClient())
    ..connectionTimeout = const Duration(seconds: 5)
    ..findProxy = (_) => 'DIRECT';
  try {
    final endpoint = Uri(
      scheme: 'http',
      host: device.address.address,
      port: device.port,
      path: '$nearbyRoot/$action',
      queryParameters: query,
    );
    return await (() async {
      final request = await client.openUrl(
        code == null && !approval ? 'GET' : 'POST',
        endpoint,
      );
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (code != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $code');
      }
      final response = await request.close();
      final status = response.statusCode;
      if (approval && status != HttpStatus.ok) {
        throw _proxyApprovalError(status);
      }
      if (code == null &&
          (status == HttpStatus.unauthorized ||
              status == HttpStatus.notFound)) {
        return null;
      }
      if (status != HttpStatus.ok) {
        throw switch (status) {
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
            '这个地址没有可连接的 Maokai 共享。',
          ),
        };
      }
      final buffer = <int>[];
      await for (final chunk in response) {
        if (buffer.length + chunk.length > 512) throw _invalidResponse;
        buffer.addAll(chunk);
      }
      return ascii.decode(buffer);
    })().timeout(timeout);
  } on FormatException {
    throw _invalidResponse;
  } on TimeoutException {
    throw const StorageException(
      EmbyErrorKind.timeout,
      '连接超时。请确认设备在同一 Wi-Fi，且对方已开启共享。',
    );
  } on IOException {
    throw const StorageException(
      EmbyErrorKind.network,
      '无法连接。请确认设备在同一 Wi-Fi，且对方已开启共享。',
    );
  } finally {
    if (transport == null) client.close(force: true);
  }
}

StorageException _proxyApprovalError(int status) => switch (status) {
  HttpStatus.forbidden => const StorageException(
    EmbyErrorKind.forbidden,
    '共享电脑拒绝了这次连接。',
  ),
  HttpStatus.requestTimeout => const StorageException(
    EmbyErrorKind.timeout,
    '等待电脑确认超时，请重新选择代理设备。',
  ),
  HttpStatus.tooManyRequests => const StorageException(
    EmbyErrorKind.network,
    '共享电脑的待处理请求过多，请稍后重试。',
  ),
  HttpStatus.notFound => const StorageException(
    EmbyErrorKind.invalidResponse,
    '请更新共享电脑的 Maokai，再重新连接。',
  ),
  _ => _invalidResponse,
};
