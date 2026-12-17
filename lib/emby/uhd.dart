// UHD can serve /play/video on the Emby host or a dedicated gateway.
// Keep the video checks in sync with RouteRequestInterceptor on Android.
bool _uhdOrigin(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    const {
      'smart.uhdnow.com',
      'v1.uhdnow.com',
      'v1.uhdgo.com',
    }.contains(uri.host);

// Smart routing can select a regional node instead of either global VOD host.
final _regionalNode = RegExp(r'^[a-z0-9-]+\.uhdnow\.online$');
final _stream = RegExp(r'^/emby/Videos/[A-Za-z0-9_-]+/stream$');
final _video = RegExp(r'^/play/video/[A-Za-z0-9_-]+$');

bool isUhdStream(Uri uri) => _uhdOrigin(uri) && _stream.hasMatch(uri.path);

bool isUhdRoute(Uri base) =>
    _uhdOrigin(base) && (base.path == '/emby/' || base.path == '/emby');

/// Diagnostic labels only. Never log the destination URL or signed query.
String uhdGatewayKind(Uri from, Uri to) => switch (to.host) {
  final host when host == from.host => 'same_host',
  'v1-vod1.uhdnow.com' => 'vod1',
  'v1-vod2.uhdnow.com' => 'vod2',
  final host when _regionalNode.hasMatch(host) => 'regional',
  _ => 'other',
};

/// The server echoes the current token in Location. Only a direct video
/// hop may receive the token as a header. Log the decision, never its inputs.
enum UhdVideoAuth {
  verified,
  indirect,
  invalidOrigin,
  invalidTarget,
  unknownGateway,
  invalidPath,
  missingToken,
  missingApiKey,
  unexpectedQuery,
  tokenMismatch,
}

UhdVideoAuth uhdVideoAuth(Uri from, Uri to, String? token) {
  if (!isUhdStream(from)) return UhdVideoAuth.invalidOrigin;
  if (to.scheme != 'https' ||
      to.port != 443 ||
      to.userInfo.isNotEmpty ||
      to.hasFragment) {
    return UhdVideoAuth.invalidTarget;
  }
  if (to.host != from.host &&
      !const {'v1-vod1.uhdnow.com', 'v1-vod2.uhdnow.com'}.contains(to.host) &&
      !_regionalNode.hasMatch(to.host)) {
    return UhdVideoAuth.unknownGateway;
  }
  if (!_video.hasMatch(to.path)) return UhdVideoAuth.invalidPath;
  if (token == null || token.isEmpty) return UhdVideoAuth.missingToken;
  if (to.query.isEmpty) return UhdVideoAuth.missingApiKey;
  if (!to.query.startsWith('api_key=') || to.query.contains('&')) {
    return UhdVideoAuth.unexpectedQuery;
  }
  return to.query == 'api_key=${Uri.encodeQueryComponent(token)}'
      ? UhdVideoAuth.verified
      : UhdVideoAuth.tokenMismatch;
}

bool isUhdVideoRedirect(Uri from, Uri to, String token) =>
    uhdVideoAuth(from, to, token) == UhdVideoAuth.verified;

bool isUhdArtworkRedirect(Uri from, Uri to) =>
    _uhdOrigin(from) &&
    _uhdOrigin(to) &&
    to.host == from.host &&
    !to.hasQuery &&
    !to.hasFragment &&
    to.path.startsWith('/img/i/') &&
    to.pathSegments.every(
      (segment) =>
          segment.isNotEmpty &&
          !segment.contains('/') &&
          !segment.contains(r'\'),
    );
