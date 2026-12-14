import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../network/address_scope.dart';
import '../network/global_proxy.dart';

export '../network/address_scope.dart' show isPrivateAddress;

/// A desktop browser identity, for sites that turn other clients away.
const desktopUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

class WebResponse {
  const WebResponse({
    required this.statusCode,
    required this.url,
    required this.body,
    this.headers = const {},
  });

  final int statusCode;

  /// The address that answered, after redirects.
  final Uri url;

  /// Header names in lower case.
  final Map<String, String> headers;
  final Uint8List body;

  String get text => utf8.decode(body, allowMalformed: true);
  String? get contentType => headers['content-type'];
  bool get ok => statusCode >= 200 && statusCode < 300;
}

class WebException implements Exception {
  const WebException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Fetches pages and files from third-party sites such as the danmaku API
/// and subtitle providers. Tests replace it with a fake.
abstract interface class WebClient {
  /// Reads [url] fully, failing beyond [maxBytes]. With [publicOnly], every
  /// hop must be https on a public address.
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  });
}

/// Whether [url] is an https address whose host is not obviously local.
/// Host names are checked again after they resolve.
bool isPublicHttpsUrl(Uri url) {
  if (url.scheme != 'https' || url.host.isEmpty || url.userInfo.isNotEmpty) {
    return false;
  }
  final host = url.host.toLowerCase();
  if (host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local')) {
    return false;
  }
  final literal = InternetAddress.tryParse(host);
  return literal == null || !isPrivateAddress(literal);
}

class IoWebClient implements WebClient {
  IoWebClient({this._timeout = const Duration(seconds: 20)});

  final Duration _timeout;
  late final HttpClient _client =
      globalProxy.httpClient(directWhenDisabled: true)
        ..connectionTimeout = const Duration(seconds: 12)
        ..userAgent = desktopUserAgent;

  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async {
    var current = url;
    for (var hop = 0; hop <= 5; hop++) {
      if (publicOnly) await _ensurePublic(current);
      final HttpClientResponse response;
      try {
        final request = await _client.getUrl(current).timeout(_timeout);
        request.followRedirects = false;
        headers.forEach(request.headers.set);
        response = await request.close().timeout(_timeout);
      } on TimeoutException {
        throw const WebException('连接超时。');
      } on SocketException {
        throw const WebException('无法连接到服务器。');
      } on HandshakeException {
        throw const WebException('HTTPS 证书校验失败。');
      } on HttpException catch (error) {
        throw WebException('网络请求失败：${error.message}');
      }
      if (response.isRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>().catchError((Object _) {});
        if (location == null) throw const WebException('服务器返回了无效的跳转。');
        current = current.resolve(location);
        continue;
      }
      final body = BytesBuilder(copy: false);
      try {
        await for (final chunk in response.timeout(_timeout)) {
          if (body.length + chunk.length > maxBytes) {
            throw const WebException('文件过大。');
          }
          body.add(chunk);
        }
      } on TimeoutException {
        throw const WebException('下载超时。');
      } on SocketException {
        throw const WebException('下载中断。');
      }
      final names = <String, String>{};
      response.headers.forEach((name, values) {
        names[name.toLowerCase()] = values.join(', ');
      });
      return WebResponse(
        statusCode: response.statusCode,
        url: current,
        headers: names,
        body: body.takeBytes(),
      );
    }
    throw const WebException('跳转次数过多。');
  }

  Future<void> _ensurePublic(Uri url) async {
    if (!isPublicHttpsUrl(url)) throw const WebException('只允许公网 HTTPS 地址。');
    if (InternetAddress.tryParse(url.host) != null) return;
    final List<InternetAddress> addresses;
    try {
      addresses = await InternetAddress.lookup(url.host).timeout(_timeout);
    } on Object {
      throw const WebException('无法解析服务器地址。');
    }
    if (addresses.isEmpty || addresses.any(isPrivateAddress)) {
      throw const WebException('只允许公网 HTTPS 地址。');
    }
  }
}
