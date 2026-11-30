import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';

/// A private HTTP endpoint keeps Emby credentials inside the app when libmpv
/// opens media, including ranges, HLS children and external subtitles.
///
/// DLNA casting binds it to the local network instead of loopback so a TV can
/// read the stream through this device; paths stay unguessable per session.
class DesktopMediaSource {
  DesktopMediaSource({
    required this.route,
    required this.headers,
    String? diagnosticId,
    InternetAddress? bindAddress,
    String? advertisedHost,
    this.operation = '桌面媒体转发',
  }) : _diagnosticId = diagnosticId ?? DiagnosticLog.newId(),
       _bindAddress = bindAddress ?? InternetAddress.loopbackIPv4,
       _host = advertisedHost ?? '127.0.0.1',
       _client = createDesktopHttpClient(route)
         ..autoUncompress = false
         ..connectionTimeout = const Duration(seconds: 12);

  final EmbyRoute route;
  final Map<String, String> headers;
  final String operation;
  final InternetAddress _bindAddress;
  final String _host;
  final String _diagnosticId;
  final HttpClient _client;
  final _targets = <String, _MediaResource>{};
  final _localUris = <Uri, Uri>{};
  final _session = const Uuid().v4();
  HttpServer? _server;
  AppDiagnostic? _lastFailure;
  bool _closed = false;

  AppDiagnostic? get recentFailure {
    final failure = _lastFailure;
    return failure != null &&
            DateTime.now().toUtc().difference(failure.time) <
                const Duration(seconds: 10)
        ? failure
        : null;
  }

  Future<void> start() async {
    _server = await HttpServer.bind(_bindAddress, 0);
    _server!.listen((request) => unawaited(_serve(request)));
  }

  Uri expose(Uri upstream, {bool hls = false}) {
    if (!route.allows(upstream)) {
      throw const FormatException('untrusted_media_source');
    }
    final server = _server!;
    return _localUris.putIfAbsent(upstream, () {
      if (_targets.length >= 24000) {
        throw const FormatException('media_session_limit');
      }
      final key = const Uuid().v4();
      final filename = hls
          ? 'stream.m3u8'
          : upstream.pathSegments.lastOrNull ?? 'stream';
      _targets[key] = _MediaResource(upstream, hls);
      return Uri(
        scheme: 'http',
        host: _host,
        port: server.port,
        pathSegments: [_session, key, filename],
      );
    });
  }

  Future<({HttpClientResponse response, Uri uri})> _request(
    Uri uri,
    String method,
    String? range,
  ) async {
    for (var redirect = 0; redirect <= 5; redirect++) {
      if (!route.allows(uri)) {
        throw const FormatException('untrusted_media_redirect');
      }
      final upstream = await _client.openUrl(method, uri);
      upstream.followRedirects = false;
      headers.forEach(upstream.headers.set);
      if (range != null) upstream.headers.set(HttpHeaders.rangeHeader, range);
      upstream.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await upstream.close().timeout(
        const Duration(seconds: 18),
      );
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (const [301, 302, 303, 307, 308].contains(response.statusCode) &&
          location != null) {
        uri = uri.resolve(location);
        unawaited(response.listen(null).cancel());
        continue;
      }
      return (response: response, uri: uri);
    }
    throw const FormatException('media_redirect_limit');
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final segments = request.uri.pathSegments;
    final media = segments.length == 3 && segments.first == _session
        ? _targets[segments[1]]
        : null;
    if (media == null || !const ['GET', 'HEAD'].contains(request.method)) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }

    var stage = 'upstream_request';
    try {
      final target = await _request(
        media.uri,
        request.method,
        request.headers.value(HttpHeaders.rangeHeader),
      );
      final upstream = target.response;
      final type = upstream.headers.contentType?.mimeType ?? '';
      final isPlaylist =
          media.hls ||
          type.contains('mpegurl') ||
          target.uri.path.toLowerCase().endsWith('.m3u8');
      response.statusCode = upstream.statusCode;
      if (upstream.statusCode >= 400) {
        _recordFailure(
          media,
          request.method,
          stage: 'upstream_response',
          code: switch (upstream.statusCode) {
            401 => 'http_401',
            403 => 'http_403',
            404 => 'http_404',
            407 => 'proxy_auth',
            502 => 'network',
            _ => 'http_error',
          },
          message: 'Emby 媒体请求失败。',
          statusCode: upstream.statusCode,
        );
      }
      stage = 'relay_response';
      if (isPlaylist && upstream.statusCode == 200 && request.method == 'GET') {
        final text = StringBuffer();
        await for (final part in upstream.transform(utf8.decoder)) {
          text.write(part);
          if (text.length > 4 * 1024 * 1024) {
            throw const FormatException('media_playlist_too_large');
          }
        }
        response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        response.write(_rewrite(text.toString(), target.uri));
      } else {
        for (final header in const [
          HttpHeaders.contentTypeHeader,
          HttpHeaders.contentLengthHeader,
          HttpHeaders.contentRangeHeader,
          HttpHeaders.acceptRangesHeader,
          'contentFeatures.dlna.org',
          'transferMode.dlna.org',
        ]) {
          final values = upstream.headers[header];
          if (values != null) response.headers.set(header, values);
        }
        // Some DLNA TVs refuse a stream without these answers.
        if (request.headers.value('getcontentFeatures.dlna.org') == '1' &&
            upstream.headers.value('contentFeatures.dlna.org') == null) {
          response.headers.set(
            'contentFeatures.dlna.org',
            'DLNA.ORG_OP=01;DLNA.ORG_CI=0;'
                'DLNA.ORG_FLAGS=01700000000000000000000000000000',
          );
        }
        if (request.headers.value('transferMode.dlna.org') != null &&
            upstream.headers.value('transferMode.dlna.org') == null) {
          response.headers.set('transferMode.dlna.org', 'Streaming');
        }
        if (request.method == 'GET') {
          await response.addStream(upstream);
        } else {
          await upstream.drain<void>();
        }
      }
      await response.close();
    } catch (error, stack) {
      final failure = desktopTransportFailure(
        error,
        proxied: route.proxy != null,
      );
      final code = switch (failure?.kind) {
        EmbyErrorKind.proxyAuth => 'proxy_auth',
        EmbyErrorKind.proxyUnreachable => 'proxy_unreachable',
        EmbyErrorKind.timeout => 'network_timeout',
        EmbyErrorKind.tls => 'tls',
        EmbyErrorKind.network when route.proxy != null => 'proxy_tunnel',
        _ => 'network',
      };
      _recordFailure(
        media,
        request.method,
        stage: stage,
        code: code,
        message: failure?.message ?? '桌面播放器无法读取媒体流。',
        statusCode: failure?.statusCode,
        cause: error,
        stack: stack,
      );
      try {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
      } catch (_) {
        // An interrupted stream can no longer change its status code.
      }
    }
  }

  void _recordFailure(
    _MediaResource media,
    String method, {
    required String stage,
    required String code,
    required String message,
    int? statusCode,
    Object? cause,
    StackTrace? stack,
  }) {
    if (_closed) return;
    final path = media.uri.path.toLowerCase();
    final resource = switch (path) {
      _ when media.hls || path.endsWith('.m3u8') => 'playlist',
      _ when path.endsWith('.ts') || path.endsWith('.m4s') => 'segment',
      _
          when path.endsWith('.srt') ||
              path.endsWith('.vtt') ||
              path.endsWith('.ass') =>
        'subtitle',
      _ => 'media',
    };
    final previous = recentFailure;
    if (previous?.code == code &&
        previous?.statusCode == statusCode &&
        previous?.context['resource'] == resource &&
        previous?.context['stage'] == stage) {
      return;
    }
    _lastFailure = DiagnosticLog.shared.record(
      id: _diagnosticId,
      operation: operation,
      code: code,
      message: message,
      statusCode: statusCode,
      cause: cause,
      stackTrace: stack,
      context: {
        ...route.diagnosticContext,
        'method': method,
        'resource': resource,
        'stage': stage,
        if (cause is FormatException &&
            const {
              'untrusted_media_source',
              'untrusted_media_redirect',
              'media_redirect_limit',
              'media_playlist_too_large',
              'media_session_limit',
            }.contains(cause.message))
          'relayReason': cause.message,
      },
    );
  }

  String _rewrite(String playlist, Uri baseUri) {
    final uriAttribute = RegExp(r'URI="([^"]+)"');
    final rewritten = const LineSplitter()
        .convert(playlist)
        .map((line) {
          if (line.isEmpty) return line;
          if (!line.startsWith('#')) {
            final upstream = baseUri.resolve(line.trim());
            return expose(
              upstream,
              hls: upstream.path.endsWith('.m3u8'),
            ).toString();
          }
          return line.replaceAllMapped(uriAttribute, (match) {
            final upstream = baseUri.resolve(match.group(1)!);
            return 'URI="${expose(upstream)}"';
          });
        })
        .join('\n');
    return '$rewritten\n';
  }

  Future<void> close() async {
    _closed = true;
    _client.close(force: true);
    await _server?.close(force: true);
    _server = null;
    _targets.clear();
    _localUris.clear();
  }
}

class _MediaResource {
  const _MediaResource(this.uri, this.hls);

  final Uri uri;
  final bool hls;
}
