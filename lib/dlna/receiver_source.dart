import '../emby/emby.dart';
import '../network/address_scope.dart';
import '../network/global_proxy.dart';
import '../playback/direct_media.dart';
import '../ui/app_controller.dart';
import 'renderer_service.dart';

typedef OpenCastReference = Future<Map<String, Object?>?> Function(
  String sealed,
);

/// A controller supplies a media URL, never the receiver's credentials.
/// Only an authenticated reference can select a local Emby account.
Future<DirectMedia> resolveDlnaSource(
  DlnaMedia media, {
  required String udn,
  AppController? controller,
  OpenCastReference? openCast,
  GlobalProxySettings? proxy,
}) async {
  final settings = proxy ?? globalProxy;
  final reference = media.item?.castReference;
  if (controller != null && reference != null && openCast != null) {
    final data = await openCast(reference);
    if (data
        case {
          'udn': final String receiver,
          'relay': final String relay,
          'issued': final int issued,
          'account': final String key,
          'item': final String item,
          'source': final String source,
          'session': final String session,
        }
        when receiver == udn &&
            udn.isNotEmpty &&
            relay == media.uri.toString() &&
            (DateTime.now().millisecondsSinceEpoch - issued).abs() <= 300000 &&
            item.isNotEmpty &&
            source.isNotEmpty &&
            session.isNotEmpty) {
      for (final account in [?controller.account, ...controller.accounts]) {
        if (account.key != key || account.token.isEmpty) continue;
        final url = controller.api.staticMediaUri(
          account,
          item,
          mediaSourceId: source,
          playSessionId: session,
        );
        return DirectMedia(
          url: url,
          headers: controller.api.mediaHeaders(account, url),
          route: settings.routeFor(account.route),
          label: 'DLNA 投屏',
        );
      }
    }
  }

  // Third-party casts keep the supplied address and never inherit Emby
  // headers. A local relay must not go out through the receiver's proxy.
  final url = media.uri;
  var route = EmbyRoute(baseUri: Uri.parse(url.origin));
  if (!isLocalHost(url.host)) {
    if (controller != null) {
      for (final account in [?controller.account, ...controller.accounts]) {
        if (account.route.allows(url)) {
          route = account.route;
          break;
        }
      }
    }
    route = settings.routeFor(route);
  }
  return DirectMedia(
    url: url,
    route: route,
    label: 'DLNA 投屏',
    hls: media.hls,
    // MediaKit uses its private loopback source to apply the HTTP proxy.
    // ExoPlayer uses the same route in OkHttp.
    relay: route.proxy != null,
  );
}
