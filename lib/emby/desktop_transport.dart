import 'dart:async';
import 'dart:io';

import '../network/global_proxy.dart';
import 'models.dart';

/// Creates the desktop HTTP client for metadata and for the media relay.
HttpClient createDesktopHttpClient(EmbyRoute route) {
  final proxy = route.proxy;
  if (proxy == null) return HttpClient()..findProxy = (_) => 'DIRECT';

  final directive = httpProxyDirective(proxy);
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
