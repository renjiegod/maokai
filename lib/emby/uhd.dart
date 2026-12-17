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

/// The server echoes the current token in Location. Send it in a header
/// for this hop only, keeping it out of the media URL.
bool isUhdVideoRedirect(Uri from, Uri to, String token) =>
    isUhdStream(from) &&
    to.scheme == 'https' &&
    to.port == 443 &&
    to.userInfo.isEmpty &&
    !to.hasFragment &&
    (to.host == from.host ||
        const {'v1-vod1.uhdnow.com', 'v1-vod2.uhdnow.com'}.contains(to.host) ||
        _regionalNode.hasMatch(to.host)) &&
    _video.hasMatch(to.path) &&
    token.isNotEmpty &&
    to.query == 'api_key=${Uri.encodeQueryComponent(token)}';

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
