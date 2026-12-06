import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../network/global_proxy.dart';

import 'remote.dart';

/// maokai-server base URL. Builds can point elsewhere with
/// `--dart-define=MAOKAI_SERVER_URL=https://host/path`.
const cloudServerUrl = String.fromEnvironment(
  'MAOKAI_SERVER_URL',
  defaultValue: 'https://123.57.160.164/maokai',
);

class CloudException implements Exception {
  const CloudException(this.code, this.message, {this.status, this.data});

  final String code;
  final String message;
  final int? status;
  final Object? data;

  bool get unauthorized => status == 401;

  @override
  String toString() => message;
}

class CloudUser {
  const CloudUser({required this.id, required this.username});

  final int id;
  final String username;

  static CloudUser fromJson(Object? value) {
    if (value case {'id': final int id, 'username': final String username}) {
      return CloudUser(id: id, username: username);
    }
    throw _invalid;
  }
}

class CloudDeviceInfo {
  const CloudDeviceInfo({
    required this.id,
    required this.name,
    required this.kind,
    required this.platform,
    this.appVersion = '',
  });

  final String id;
  final String name;
  final String kind;
  final String platform;
  final String appVersion;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'kind': kind,
    'platform': platform,
    'appVersion': appVersion,
  };
}

class CloudDevice {
  const CloudDevice({
    required this.id,
    required this.name,
    required this.kind,
    required this.platform,
    this.appVersion = '',
    this.lastSeen,
    this.online = false,
    this.current = false,
    this.state,
  });

  final String id;
  final String name;
  final String kind;
  final String platform;
  final String appVersion;
  final DateTime? lastSeen;
  final bool online;
  final bool current;
  final RemoteState? state;

  CloudDevice copyWith({String? name, RemoteState? state}) => CloudDevice(
    id: id,
    name: name ?? this.name,
    kind: kind,
    platform: platform,
    appVersion: appVersion,
    lastSeen: lastSeen,
    online: online,
    current: current,
    state: state ?? this.state,
  );

  static CloudDevice? fromJson(Object? value, {DateTime? stateAt}) {
    if (value case {
      'id': final String id,
      'name': final String name,
      'kind': final String kind,
      'platform': final String platform,
    }) {
      final at = DateTime.tryParse('${value['stateAt'] ?? ''}');
      return CloudDevice(
        id: id,
        name: name,
        kind: kind,
        platform: platform,
        appVersion: '${value['appVersion'] ?? ''}',
        lastSeen: DateTime.tryParse('${value['lastSeen'] ?? ''}'),
        online: value['online'] != false,
        current: value['current'] == true,
        state: RemoteState.fromJson(
          value['state'],
          at: stateAt ?? at?.toLocal() ?? DateTime.now(),
        ),
      );
    }
    return null;
  }
}

class CloudDoc {
  const CloudDoc({required this.key, required this.version, this.data});

  final String key;
  final int version;
  final Object? data;

  static CloudDoc fromJson(Object? value) {
    if (value case {'key': final String key, 'version': final int version}) {
      return CloudDoc(key: key, version: version, data: value['data']);
    }
    throw _invalid;
  }
}

class CloudSession {
  const CloudSession({required this.token, required this.user});

  final String token;
  final CloudUser user;
}

/// The stored document changed since [baseVersion]; [current] is the server's copy.
class CloudConflict implements Exception {
  const CloudConflict(this.current);

  final CloudDoc current;
}

const _invalid = CloudException('invalid_response', 'Maokai 服务器返回了无法识别的内容。');

/// Validates a maokai-server base URL: HTTPS, or HTTP on a loopback address.
Uri cloudBaseUri(String value) {
  final uri = Uri.tryParse(value.trim());
  final loopback =
      uri != null &&
      (uri.host == 'localhost' ||
          InternetAddress.tryParse(uri.host)?.isLoopback == true);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      !(uri.scheme == 'https' || (uri.scheme == 'http' && loopback))) {
    throw const CloudException('invalid_server', 'Maokai 服务器地址无效。');
  }
  return uri.replace(path: uri.path.replaceFirst(RegExp(r'/+$'), ''));
}

class CloudApi {
  CloudApi(String baseUrl, {Dio? dio})
    : base = cloudBaseUri(baseUrl),
      _dio = dio ?? globalProxy.dio(_options()),
      _direct =
          dio ??
          (Dio(_options())
            ..httpClientAdapter = IOHttpClientAdapter(
              createHttpClient: () => globalProxy.httpClient(bypassProxy: true),
            ));

  static BaseOptions _options() => BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    sendTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(seconds: 20),
  );

  final Uri base;
  final Dio _dio;
  final Dio _direct;

  /// Keeps management available when the configured proxy is unreachable.
  bool? directControl;

  Uri endpoint(String path) => base.replace(path: '${base.path}/$path');

  Uri get webSocketUri =>
      endpoint('v1/ws').replace(scheme: base.scheme == 'https' ? 'wss' : 'ws');

  Future<Object?> _request(
    String method,
    String path, {
    String? token,
    Object? body,
  }) async {
    final Response<Object?> response;
    try {
      final useDirect =
          directControl ??
          (globalProxy.connection.value == ProxyConnection.reconnecting);
      final transport = useDirect ? _direct : _dio;
      response = await transport.requestUri<Object?>(
        endpoint(path),
        data: body,
        options: Options(
          method: method,
          responseType: ResponseType.json,
          followRedirects: false,
          validateStatus: (_) => true,
          headers: {
            'accept': 'application/json',
            if (token != null) 'authorization': 'Bearer $token',
          },
        ),
      );
    } on DioException catch (error) {
      throw CloudException(
        'network',
        '无法连接 Maokai 服务器，请检查网络后重试。',
        data: error.message,
      );
    }
    final status = response.statusCode ?? 0;
    final data = response.data;
    if (status >= 200 && status < 300) return data;
    if (data case {
      'error': {'code': final String code, 'message': final String message},
    }) {
      throw CloudException(code, message, status: status, data: data);
    }
    throw CloudException(
      'http_$status',
      'Maokai 服务器暂时不可用（HTTP $status）。',
      status: status,
    );
  }

  Future<CloudSession> _session(Object? value) async {
    if (value case {'token': final String token, 'user': final Object user}) {
      return CloudSession(token: token, user: CloudUser.fromJson(user));
    }
    throw _invalid;
  }

  Future<CloudSession> register(
    String username,
    String password,
    CloudDeviceInfo device,
  ) async => _session(
    await _request(
      'POST',
      'v1/auth/register',
      body: {
        'username': username,
        'password': password,
        'device': device.toJson(),
      },
    ),
  );

  Future<CloudSession> login(
    String username,
    String password,
    CloudDeviceInfo device,
  ) async => _session(
    await _request(
      'POST',
      'v1/auth/login',
      body: {
        'username': username,
        'password': password,
        'device': device.toJson(),
      },
    ),
  );

  Future<void> logout(String token) =>
      _request('POST', 'v1/auth/logout', token: token);

  Future<void> changePassword(String token, String current, String next) =>
      _request(
        'POST',
        'v1/auth/password',
        token: token,
        body: {'current': current, 'next': next},
      );

  /// Deletes the account with its devices and synced data.
  Future<void> deleteAccount(String token, String password) => _request(
    'POST',
    'v1/auth/delete',
    token: token,
    body: {'password': password},
  );

  Future<({CloudUser user, List<CloudDevice> devices})> me(String token) async {
    final value = await _request('GET', 'v1/me', token: token);
    if (value case {'user': final Object user, 'devices': final List devices}) {
      return (
        user: CloudUser.fromJson(user),
        devices: devices.map(CloudDevice.fromJson).nonNulls.toList(),
      );
    }
    throw _invalid;
  }

  Future<void> renameDevice(String token, String name) =>
      _request('PATCH', 'v1/devices/self', token: token, body: {'name': name});

  Future<void> removeDevice(String token, String id) =>
      _request('DELETE', 'v1/devices/${Uri.encodeComponent(id)}', token: token);

  Future<void> reportDiagnostics(
    String token,
    List<Map<String, Object?>> events,
  ) => _request(
    'POST',
    'v1/diagnostics',
    token: token,
    body: {'events': events},
  );

  Future<List<CloudDoc>> docs(String token) async {
    final value = await _request('GET', 'v1/sync', token: token);
    if (value case {'docs': final List docs}) {
      return docs.map(CloudDoc.fromJson).toList();
    }
    throw _invalid;
  }

  Future<List<int>?> embySyncKey(String token) async {
    final Object? value;
    try {
      value = await _request('GET', 'v1/sync/emby-key', token: token);
    } on CloudException catch (error) {
      if (error.status == 404) return null;
      rethrow;
    }
    if (value case {'key': final String key}) {
      try {
        final bytes = base64Decode(key);
        if (bytes.length == 32) return bytes;
      } on FormatException {
        throw _invalid;
      }
    }
    throw _invalid;
  }

  /// Stores [data] if the server still has [baseVersion]; throws [CloudConflict] otherwise.
  Future<CloudDoc> putDoc(
    String token,
    String key,
    int baseVersion,
    Object? data,
  ) async {
    try {
      return CloudDoc.fromJson(
        await _request(
          'PUT',
          'v1/sync/$key',
          token: token,
          body: {'baseVersion': baseVersion, 'data': data},
        ),
      );
    } on CloudException catch (error) {
      if (error.status == 409) {
        if (error.data case {'doc': final Object doc}) {
          throw CloudConflict(CloudDoc.fromJson(doc));
        }
      }
      rethrow;
    }
  }

  void close() {
    _dio.close(force: true);
    if (!identical(_direct, _dio)) _direct.close(force: true);
  }
}
