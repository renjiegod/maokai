import 'dart:io';

import 'package:dio/dio.dart';

import '../emby/emby.dart';
import 'storage_client.dart';
import 'storage_models.dart';
import 'stream_server.dart';

/// Browses an AList server through its JSON API and streams files from its
/// signed `/d/` download route.
///
/// Without a username AList is used as a guest. Tokens last about two days;
/// a 401 code signs in again once.
class AListClient extends ProxiedStorageClient {
  AListClient(this.connection, {String? password, Dio? dio})
    : _password = password ?? '',
      _dio = dio ?? storageDio();

  static const pageSize = 500;
  static const _maxPages = 200;

  final StorageConnection connection;
  final String _password;
  final Dio _dio;
  HttpClient? _http;
  String? _token;
  Future<String>? _signingIn;

  bool get guest => connection.anonymous || connection.username.isEmpty;

  /// The AList site, including the path it is served under, if any.
  Uri get base => Uri(
    scheme: connection.usesHttps ? 'https' : 'http',
    host: uriHost(connection.host),
    port: connection.port,
    pathSegments: storageSegments(connection.path),
  );

  Uri _endpoint(String path) =>
      base.replace(pathSegments: [...base.pathSegments, ...path.split('/')]);

  /// The signed address AList serves [path] from. It needs no token.
  Uri downloadUrl(String path, String? sign) => base.replace(
    pathSegments: [...base.pathSegments, 'd', ...storageSegments(path)],
    queryParameters: sign == null || sign.isEmpty ? null : {'sign': sign},
  );

  @override
  Future<List<StorageEntry>> list(String path) async {
    final folder = normalizeStoragePath(path);
    final entries = <StorageEntry>[];
    for (var page = 1; page <= _maxPages; page++) {
      final data = await _call('api/fs/list', {
        'path': folder,
        'password': '',
        'page': page,
        'per_page': pageSize,
        'refresh': false,
      });
      final content = embyObjects(data['content']);
      for (final item in content) {
        final name = embyString(item['name']);
        if (name == null || name.contains('/')) continue;
        final isDirectory = item['is_dir'] == true;
        entries.add(
          StorageEntry(
            name: name,
            path: joinStoragePath(folder, name),
            isDirectory: isDirectory,
            size: isDirectory ? null : embyInt(item['size']),
            modified: embyDate(item['modified']),
            sign: embyString(item['sign']),
          ),
        );
      }
      final total = embyInt(data['total']) ?? entries.length;
      if (content.isEmpty || entries.length >= total) break;
    }
    return entries;
  }

  @override
  Future<PublishedStream> stream(
    StorageEntry file, {
    List<StorageEntry> subtitles = const [],
  }) async {
    final http = _http ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    // A fresh look-up gives the current signature and size.
    final info = await _call('api/fs/get', {'path': file.path, 'password': ''});
    if (info['is_dir'] == true) {
      throw const StorageException(EmbyErrorKind.invalidInput, '这是一个文件夹。');
    }
    final media = HttpStreamSource(
      http,
      downloadUrl(file.path, embyString(info['sign']) ?? file.sign),
      length: embyInt(info['size']) ?? file.size,
    );
    // Listed signatures are fresh; files listed without one need none.
    final sources = [
      for (final subtitle in subtitles)
        (
          source: HttpStreamSource(
            http,
            downloadUrl(subtitle.path, subtitle.sign),
            length: subtitle.size,
          ),
          name: subtitle.name,
        ),
    ];
    return publish(media, file.name, subtitles: sources);
  }

  @override
  Future<void> close() async {
    await super.close();
    _http?.close(force: true);
    _http = null;
    _dio.close(force: true);
  }

  /// Calls an API that needs the user's token and returns its `data`.
  Future<Map<String, dynamic>> _call(
    String api,
    Map<String, Object?> body,
  ) async {
    if (!guest && _token == null) await _signIn();
    var reply = await _post(api, body, token: _token);
    if (_code(reply) == 401 && !guest) {
      // The token expired or was revoked.
      _token = null;
      await _signIn();
      reply = await _post(api, body, token: _token);
    }
    final code = _code(reply);
    if (code == 200) return embyObject(reply['data']);
    throw _failure(code, reply['message']);
  }

  Future<String> _signIn() => _signingIn ??= () async {
    try {
      final reply = await _post('api/auth/login', {
        'username': connection.username,
        'password': _password,
        'otp_code': '',
      });
      final code = _code(reply);
      if (code != 200) {
        throw switch (code) {
          400 || 401 || 403 => const StorageException(
            EmbyErrorKind.unauthorized,
            'AList 用户名或密码错误。开启了两步验证的账号无法登录。',
          ),
          _ => _failure(code, reply['message']),
        };
      }
      final token = embyString(embyObject(reply['data'])['token']);
      if (token == null) {
        throw const StorageException(
          EmbyErrorKind.invalidResponse,
          'AList 没有返回登录令牌。',
        );
      }
      return _token = token;
    } finally {
      _signingIn = null;
    }
  }();

  Future<Map<String, dynamic>> _post(
    String api,
    Map<String, Object?> body, {
    String? token,
  }) async {
    final Response<Object?> response;
    try {
      response = await _dio.postUri<Object?>(
        _endpoint(api),
        data: body,
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.json,
          headers: {HttpHeaders.authorizationHeader: ?token},
        ),
      );
    } catch (error) {
      throw storageNetworkFailure(error, connection.host);
    }
    final redirect = storageRedirectFailure(
      response.statusCode ?? 0,
      response.headers.value(HttpHeaders.locationHeader),
      _endpoint(api),
    );
    if (redirect != null) throw redirect;
    final data = response.data;
    if (data is Map && data['code'] != null) {
      return Map<String, dynamic>.from(data);
    }
    final status = response.statusCode ?? 0;
    if (status >= 400) throw httpStorageFailure(status);
    throw const StorageException(
      EmbyErrorKind.invalidResponse,
      '这个地址不是 AList 服务，请检查端口和路径。',
    );
  }

  static int _code(Map<String, dynamic> reply) => embyInt(reply['code']) ?? 0;

  StorageException _failure(int code, Object? message) {
    final detail = embyString(message);
    return switch (code) {
      401 => StorageException(
        EmbyErrorKind.unauthorized,
        guest ? 'AList 不允许游客访问，请填写用户名和密码。' : 'AList 登录已失效，请重试。',
        statusCode: 401,
      ),
      403 => StorageException(
        EmbyErrorKind.forbidden,
        detail != null && detail.toLowerCase().contains('password')
            ? '这个文件夹设置了访问密码，暂不支持。'
            : '没有权限访问这个位置。',
        statusCode: 403,
      ),
      404 => const StorageException(
        EmbyErrorKind.notFound,
        '找不到这个文件或文件夹。',
        statusCode: 404,
      ),
      _ =>
        detail != null &&
                (detail.contains('not found') || detail.contains('not exist'))
            ? const StorageException(EmbyErrorKind.notFound, '找不到这个文件或文件夹。')
            : StorageException(
                EmbyErrorKind.server,
                'AList 返回错误（$code）。',
                statusCode: code,
              ),
    };
  }
}
