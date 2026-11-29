import 'dart:async';
import 'dart:io';

import 'models.dart';

/// Creates the desktop HTTP client for metadata and for the media relay.
HttpClient createDesktopHttpClient(EmbyRoute route) {
  final proxy = route.proxy;
  if (proxy == null) return HttpClient()..findProxy = (_) => 'DIRECT';

  proxy.validate();
  final username = proxy.username;
  final password = proxy.password;
  final hasCredentials = username != null || password != null;
  if (hasCredentials &&
      (username == null ||
          username.isEmpty ||
          password == null ||
          password.isEmpty ||
          _unsupportedCredential(username) ||
          _unsupportedCredential(password))) {
    throw const EmbyException(
      EmbyErrorKind.invalidAddress,
      '桌面 HTTP Basic 代理需要非空用户名和密码。凭据不能包含分号、控制字符或前后空白。',
    );
  }

  final host = proxy.host;
  final authority = host.contains(':') && !host.startsWith('[')
      ? '[$host]:${proxy.port}'
      : '$host:${proxy.port}';
  // dart:io sends CONNECT credentials directly from the proxy directive.
  // The directive belongs to this client only and must stay out of logs.
  final directive = hasCredentials
      ? 'PROXY $username:$password@$authority'
      : 'PROXY $authority';
  return HttpClient()..findProxy = (_) => directive;
}

EmbyException? desktopTransportFailure(Object? error, {required bool proxied}) {
  if (error is EmbyException) return error;
  if (error is TlsException) {
    return const EmbyException(EmbyErrorKind.tls, 'Emby 的 TLS 证书验证失败。');
  }
  if (error is TimeoutException) {
    return EmbyException(
      EmbyErrorKind.timeout,
      proxied ? '代理或上游 Emby 响应超时。' : '连接 Emby 超时。',
    );
  }
  if (proxied) {
    if (error is HttpException &&
        RegExp(
          r'tunnel\s*\(407(?:\s|\))',
          caseSensitive: false,
        ).hasMatch(error.message)) {
      return const EmbyException(
        EmbyErrorKind.proxyAuth,
        '代理认证失败。请检查电脑 Clash 的代理用户名和密码。',
        statusCode: 407,
      );
    }
    if (error is SocketException) {
      return const EmbyException(
        EmbyErrorKind.proxyUnreachable,
        '代理连接失败。请检查电脑 Clash、局域网地址和端口。',
      );
    }
    if (error is HttpException) {
      return const EmbyException(EmbyErrorKind.network, '代理无法完成到 Emby 的连接。');
    }
  }
  return null;
}

bool _unsupportedCredential(String value) =>
    value.trim() != value || RegExp(r'[;\x00-\x1f\x7f]').hasMatch(value);
