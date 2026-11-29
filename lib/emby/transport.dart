import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../diagnostics.dart';
import 'desktop_transport.dart';
import 'models.dart';

class EmbyTransportResponse {
  const EmbyTransportResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final Map<String, List<String>> headers;
  final Uint8List body;

  String? header(String name) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == name.toLowerCase()) {
        return entry.value.firstOrNull;
      }
    }
    return null;
  }
}

abstract interface class EmbyTransport {
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  });

  void close();
}

class DioEmbyTransport implements EmbyTransport {
  DioEmbyTransport({bool? useAndroidBridge})
    : _native = (useAndroidBridge ?? Platform.isAndroid)
          ? _dio(_AndroidHttpAdapter())
          : null;

  final Dio? _native;
  final _desktop = <String, ({String? password, Dio dio})>{};
  bool _closed = false;

  static Dio _dio(HttpClientAdapter adapter) {
    return Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 15),
        sendTimeout: const Duration(seconds: 10),
        followRedirects: false,
        validateStatus: (_) => true,
      ),
    )..httpClientAdapter = adapter;
  }

  Dio _client(EmbyRoute route) {
    if (_closed) {
      throw const EmbyException(EmbyErrorKind.cancelled, '请求已取消。');
    }
    final native = _native;
    if (native != null) return native;
    final key = route.proxy == null ? 'direct' : route.key;
    final existing = _desktop[key];
    if (existing != null && existing.password == route.proxy?.password) {
      return existing.dio;
    }
    final dio = _dio(
      IOHttpClientAdapter(
        createHttpClient: () => createDesktopHttpClient(route),
      ),
    );
    existing?.dio.close();
    _desktop[key] = (password: route.proxy?.password, dio: dio);
    return dio;
  }

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    try {
      final response = await _client(route).requestUri<List<int>>(
        uri,
        data: body,
        cancelToken: cancelToken,
        options: Options(
          method: method,
          headers: headers,
          responseType: ResponseType.bytes,
          extra: {'route': route},
        ),
      );
      return EmbyTransportResponse(
        statusCode: response.statusCode ?? 0,
        headers: response.headers.map,
        body: Uint8List.fromList(response.data ?? const []),
      );
    } on DioException catch (error) {
      final cause = error.error;
      final failure = _transportFailure(error, proxied: route.proxy != null);
      Error.throwWithStackTrace(
        EmbyException(
          failure.kind,
          failure.message,
          statusCode:
              failure.statusCode ??
              error.response?.statusCode ??
              (cause is PlatformException
                  ? nativeHttpStatus(cause.details)
                  : null),
          details: {
            ...failure.details,
            'transportCode': error.type.name,
            if (cause != null) ...diagnosticCause(cause),
          },
        ),
        error.stackTrace,
      );
    }
  }

  static EmbyException _transportFailure(
    DioException error, {
    required bool proxied,
  }) {
    final cause = error.error;
    if (cause is PlatformException) {
      return _nativeFailure(cause, proxied: proxied);
    }
    return desktopTransportFailure(cause, proxied: proxied) ??
        switch (error.type) {
          DioExceptionType.badCertificate => const EmbyException(
            EmbyErrorKind.tls,
            'Emby 的 TLS 证书验证失败。',
          ),
          DioExceptionType.cancel => const EmbyException(
            EmbyErrorKind.cancelled,
            '请求已取消。',
          ),
          DioExceptionType.connectionTimeout ||
          DioExceptionType.receiveTimeout ||
          DioExceptionType.sendTimeout => EmbyException(
            EmbyErrorKind.timeout,
            proxied ? '代理或上游 Emby 响应超时。' : '连接 Emby 超时。',
          ),
          _ => const EmbyException(EmbyErrorKind.network, '无法连接 Emby。'),
        };
  }

  @override
  void close() {
    _closed = true;
    _native?.close(force: true);
    for (final client in _desktop.values) {
      client.dio.close(force: true);
    }
    _desktop.clear();
  }

  static EmbyException _nativeFailure(
    PlatformException error, {
    required bool proxied,
  }) => switch (error.code) {
    'cancelled' => const EmbyException(EmbyErrorKind.cancelled, '请求已取消。'),
    'proxy_auth' => const EmbyException(
      EmbyErrorKind.proxyAuth,
      '代理认证失败。请检查电脑 Clash 的代理用户名和密码。',
      statusCode: 407,
    ),
    'proxy_unreachable' => const EmbyException(
      EmbyErrorKind.proxyUnreachable,
      '连接不到代理。请检查电脑 Clash、局域网地址和端口。',
    ),
    'tls' => const EmbyException(EmbyErrorKind.tls, 'Emby 的 TLS 证书验证失败。'),
    'timeout' || 'network_timeout' => EmbyException(
      EmbyErrorKind.timeout,
      proxied ? '代理或上游 Emby 响应超时。' : '连接 Emby 超时。',
    ),
    'proxy_tunnel' => const EmbyException(
      EmbyErrorKind.network,
      '代理无法建立到 Emby 的隧道。请检查 Clash 出站规则。',
    ),
    'redirect' || 'invalid_request' => const EmbyException(
      EmbyErrorKind.invalidAddress,
      '请求地址超出了这条 Emby 连接线路。',
    ),
    'response_too_large' => const EmbyException(
      EmbyErrorKind.invalidResponse,
      'Emby 返回的数据超过 Android 请求大小限制。',
    ),
    _ => const EmbyException(EmbyErrorKind.network, '无法连接 Emby。'),
  };
}

class _AndroidHttpAdapter implements HttpClientAdapter {
  static const _channel = MethodChannel('maokai/network');
  final _active = <String>{};
  bool _closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (_closed) {
      throw const EmbyException(EmbyErrorKind.cancelled, '请求已取消。');
    }
    final requestId = const Uuid().v4();
    final route = options.extra['route'] as EmbyRoute;
    Uint8List? body;
    if (requestStream != null) {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in requestStream) {
        bytes.add(chunk);
      }
      body = bytes.takeBytes();
    }
    if (_closed || options.cancelToken?.isCancelled == true) {
      throw const EmbyException(EmbyErrorKind.cancelled, '请求已取消。');
    }
    _active.add(requestId);
    try {
      final pending = _channel.invokeMapMethod<String, dynamic>('request', {
        'requestId': requestId,
        'route': route.toPlatformMap(),
        'url': options.uri.toString(),
        'method': options.method,
        'headers': options.headers.map(
          (key, value) => MapEntry(key, value.toString()),
        ),
        'body': body,
        'followRedirects': false,
      });
      if (cancelFuture != null) {
        unawaited(cancelFuture.then((_) => _cancel(requestId)));
      }
      final envelope = await pending;
      if (envelope == null || envelope['statusCode'] is! int) {
        throw const EmbyException(
          EmbyErrorKind.invalidResponse,
          'Android 网络层返回了无效响应。',
        );
      }
      final headers = embyObject(envelope['headers']).map(
        (key, value) => MapEntry(
          key,
          value is List
              ? value.map((item) => item.toString()).toList()
              : [value.toString()],
        ),
      );
      return ResponseBody.fromBytes(
        envelope['body'] as Uint8List? ?? Uint8List(0),
        envelope['statusCode'] as int,
        headers: headers,
      );
    } finally {
      _active.remove(requestId);
    }
  }

  Future<void> _cancel(String requestId) async {
    if (!_active.remove(requestId)) return;
    try {
      await _channel.invokeMethod<void>('cancel', {'requestId': requestId});
    } on PlatformException {
      // The engine may have completed or detached while cancellation was queued.
    } on MissingPluginException {
      // The platform channel is no longer connected.
    }
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    if (force) {
      for (final id in _active.toList()) {
        unawaited(_cancel(id));
      }
    }
  }
}
