import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import '../emby/uhd.dart';
import 'media_redirect.dart';
import 'uhd_trace.dart';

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
    DiagnosticLog? log,
    InternetAddress? bindAddress,
    String? advertisedHost,
    this.operation = '桌面媒体转发',
  }) : _log = log ?? DiagnosticLog.shared,
       _diagnosticId = diagnosticId ?? DiagnosticLog.newId(),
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
  final DiagnosticLog _log;
  final String _diagnosticId;
  final HttpClient _client;
  HttpClient? _externalClient;

  final _targets = <String, _MediaResource>{};
  final _localUris = <MediaTarget, Uri>{};
  final _session = const Uuid().v4();
  HttpServer? _server;
  AppDiagnostic? _lastFailure;
  bool _closed = false;
  int _uhdRequests = 0;
  int _uhdReads = 0;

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
    return _expose((uri: upstream, external: false), hls: hls);
  }

  Uri _expose(MediaTarget target, {required bool hls}) {
    final server = _server!;
    return _localUris.putIfAbsent(target, () {
      if (_targets.length >= 24000) {
        throw const FormatException('media_session_limit');
      }
      final key = const Uuid().v4();
      final filename = hls
          ? 'stream.m3u8'
          : target.external
          ? 'stream'
          : target.uri.pathSegments.lastOrNull ?? 'stream';
      _targets[key] = _MediaResource(target, hls);
      return Uri(
        scheme: 'http',
        host: _host,
        port: server.port,
        pathSegments: [_session, key, filename],
      );
    });
  }

  HttpClient _clientFor(MediaTarget target) {
    if (!target.external || route.proxy != null) return _client;
    return _externalClient ??= createDesktopHttpClient(route)
      ..connectionFactory = connectPublicMedia
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 12);
  }

  Future<({HttpClientResponse response, MediaTarget target})> _request(
    MediaTarget target,
    String method,
    String? range,
    UhdRequestTrace? trace,
  ) async {
    final token = headers['X-Emby-Token'];
    final origin = target.uri;
    UhdVideoAuth? decision;
    for (var redirect = 0; redirect <= 5; redirect++) {
      trace?.hop(origin, target.uri, redirect, decision);
      final upstream = await _clientFor(target).openUrl(method, target.uri);
      upstream.followRedirects = false;
      if (!target.external) headers.forEach(upstream.headers.set);
      if (decision == UhdVideoAuth.verified) {
        upstream.headers.set('X-Emby-Token', token!);
      }
      if (range != null) upstream.headers.set(HttpHeaders.rangeHeader, range);
      upstream.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      trace?.requesting();
      final response = await upstream.close().timeout(
        const Duration(seconds: 18),
      );
      if (const [301, 302, 303, 307, 308].contains(response.statusCode)) {
        unawaited(response.listen(null).cancel());
        final locations = response.headers[HttpHeaders.locationHeader];
        if (locations == null || locations.length != 1) {
          throw const MediaRedirectException('invalid_target');
        }
        final next = resolveMediaRedirect(route, target, locations.single);
        decision = !next.external
            ? null
            : redirect == 0 && !target.external
            ? uhdVideoAuth(
                target.uri,
                target.uri.resolve(locations.single),
                token,
              )
            : UhdVideoAuth.indirect;
        target = next;
        continue;
      }
      return (response: response, target: target);
    }
    throw const MediaRedirectException('limit');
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
    UhdRequestTrace? trace;
    try {
      // A playlist must be rewritten in full before it reaches the player.
      final range = media.hls
          ? null
          : request.headers.value(HttpHeaders.rangeHeader);
      if (!media.target.external && isUhdStream(media.target.uri)) {
        trace = UhdRequestTrace(++_uhdRequests, range);
      }
      final result = await _request(media.target, request.method, range, trace);
      final upstream = result.response;
      final target = result.target;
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
          trace: trace,
          code: switch (upstream.statusCode) {
            401 || 403 when target.external => 'external_resource_auth',
            401 => 'http_401',
            403 => 'http_403',
            404 => 'http_404',
            407 => 'proxy_auth',
            502 => 'network',
            _ => 'http_error',
          },
          message: target.external ? '外部媒体请求失败。' : 'Emby 媒体请求失败。',
          statusCode: upstream.statusCode,
        );
      }
      stage = 'relay_response';
      trace?.responding();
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
        response.write(_rewrite(text.toString(), target));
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
          if (trace != null &&
              (upstream.statusCode == 200 || upstream.statusCode == 206)) {
            final current = trace;
            await response.addStream(
              current.observe(upstream, () {
                if (_closed || ++_uhdReads != 1) return;
                _log.event(
                  id: _diagnosticId,
                  level: AppLogLevel.info,
                  operation: operation,
                  code: 'uhd_first_data',
                  context: {
                    ...route.diagnosticContext,
                    ...current.details(_uhdReads),
                    'httpStatus': upstream.statusCode,
                  },
                );
              }),
            );
          } else {
            await response.addStream(upstream);
          }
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
        _
            when error is FormatException &&
                error.message == 'untrusted_media_source' =>
          'media_redirect_blocked',
        _ when error is MediaRedirectException =>
          error.reason == 'limit'
              ? 'media_redirect_limit'
              : 'media_redirect_blocked',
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
        trace: trace,
        code: code,
        message: switch (code) {
          'media_redirect_blocked' => '已阻止不安全或无效的媒体跳转。',
          'media_redirect_limit' => '媒体跳转次数过多。',
          _ => failure?.message ?? '桌面播放器无法读取媒体流。',
        },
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
    UhdRequestTrace? trace,
    Object? cause,
    StackTrace? stack,
  }) {
    if (_closed) return;
    final path = media.target.uri.path.toLowerCase();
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
    final gatewayDetails =
        trace?.details(_uhdReads) ?? const <String, Object>{};
    final previous = recentFailure;
    if (previous?.code == code &&
        previous?.statusCode == statusCode &&
        previous?.context['resource'] == resource &&
        previous?.context['stage'] == stage &&
        previous?.context['gateway'] == gatewayDetails['gateway'] &&
        previous?.context['videoAuth'] == gatewayDetails['videoAuth'] &&
        previous?.context['rangeKind'] == gatewayDetails['rangeKind'] &&
        previous?.context['authDecision'] == gatewayDetails['authDecision']) {
      return;
    }
    _lastFailure = _log.record(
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
        ...gatewayDetails,
        if (cause is MediaRedirectException) ...{
          'relayReason': cause.reason == 'limit'
              ? 'media_redirect_limit'
              : 'untrusted_media_redirect',
          'redirectReason': cause.reason,
        },
        if (cause is FormatException &&
            const {
              'untrusted_media_source',
              'media_playlist_too_large',
              'media_session_limit',
            }.contains(cause.message))
          'relayReason': cause.message,
      },
    );
  }

  String _rewrite(String playlist, MediaTarget base) {
    Uri child(String location) {
      final target = base.external
          ? resolveMediaRedirect(route, base, location)
          : (uri: base.uri.resolve(location), external: false);
      final hls = target.uri.path.toLowerCase().endsWith('.m3u8');
      return target.external
          ? _expose(target, hls: hls)
          : expose(target.uri, hls: hls);
    }

    final uriAttribute = RegExp(r'URI="([^"]+)"');
    final rewritten = const LineSplitter()
        .convert(playlist)
        .map((line) {
          if (line.isEmpty) return line;
          if (!line.startsWith('#')) {
            return child(line.trim()).toString();
          }
          return line.replaceAllMapped(uriAttribute, (match) {
            return 'URI="${child(match.group(1)!)}"';
          });
        })
        .join('\n');
    return '$rewritten\n';
  }

  Future<void> close() async {
    _closed = true;
    _client.close(force: true);
    _externalClient?.close(force: true);
    await _server?.close(force: true);
    _server = null;
    _targets.clear();
    _localUris.clear();
  }
}

class _MediaResource {
  const _MediaResource(this.target, this.hls);

  final MediaTarget target;
  final bool hls;
}
