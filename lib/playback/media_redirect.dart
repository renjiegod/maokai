import 'dart:io';

import '../emby/models.dart';
import '../network/address_scope.dart';

class MediaRedirectException implements Exception {
  const MediaRedirectException(this.reason);

  final String reason;
}

/// Only an HTTP redirect can leave the configured Emby route. Once outside,
/// a chain (including its playlist children) never regains account headers.
typedef MediaTarget = ({Uri uri, bool external});

MediaTarget resolveMediaRedirect(
  EmbyRoute route,
  MediaTarget from,
  String location,
) {
  try {
    final uri = from.uri.resolve(location).removeFragment();
    if (location.trim().isEmpty ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty) {
      throw const MediaRedirectException('invalid_target');
    }
    if (from.uri.scheme == 'https' && uri.scheme != 'https') {
      throw const MediaRedirectException('https_downgrade');
    }
    if (!from.external && route.allows(uri)) {
      return (uri: uri, external: false);
    }
    if (isLocalHost(uri.host)) {
      throw const MediaRedirectException('local_target');
    }
    return (uri: _withoutEmbyAuth(uri), external: true);
  } on FormatException {
    throw const MediaRedirectException('invalid_target');
  }
}

// Match the Android media interceptor. Keep the signed query's original
// order, duplicate parameters, escaping and valueless flags intact.
Uri _withoutEmbyAuth(Uri uri) {
  if (!uri.hasQuery) return uri;
  const auth = {
    'api_key',
    'access_token',
    'x-emby-authorization',
    'x-mediabrowser-authorization',
    'x-emby-token',
    'x-mediabrowser-token',
  };
  final query = uri.query
      .split('&')
      .where((pair) {
        final key = pair.split('=').first;
        return !auth.contains(Uri.decodeQueryComponent(key).toLowerCase());
      })
      .join('&');
  if (query == uri.query) return uri;
  if (query.isEmpty) return Uri.parse(uri.toString().split('?').first);
  return uri.replace(query: query);
}

/// Direct requests connect to the address we validated. The lookup result
/// retains the host name for TLS. Configured proxies handle their own DNS.
Future<ConnectionTask<Socket>> connectPublicMedia(
  Uri uri,
  String? proxyHost,
  int? proxyPort,
) async {
  final addresses = await InternetAddress.lookup(uri.host)
      .timeout(const Duration(seconds: 12));
  if (addresses.isEmpty || addresses.any(isPrivateAddress)) {
    throw const MediaRedirectException('local_target');
  }
  final address = addresses.first;
  return uri.scheme == 'https'
      ? SecureSocket.startConnect(address, uri.port)
      : Socket.startConnect(address, uri.port);
}
