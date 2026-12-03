import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../dlna/network.dart';
import '../emby/emby.dart';
import '../storage/storage_models.dart';
import '../storage/stream_server.dart';

const nearbyRoot = '/maokai-nearby/v1';
const nearbyUser = 'maokai';
const nearbyCodeLength = 8;

typedef SharedVideo = ({String name, StreamSource source});

/// Serves only the explicitly selected videos. A short-lived code exchanges
/// for a session password so incorrect codes cannot interrupt a valid stream.
class NearbyShareServer {
  NearbyShareServer._(this._servers, this._videos)
    : code = Random.secure()
          .nextInt(100000000)
          .toString()
          .padLeft(nearbyCodeLength, '0');

  final List<HttpServer> _servers;
  final Map<String, StreamSource> _videos;
  final String code;
  final _clock = Stopwatch()..start();
  final _password = const Uuid().v4();
  late final _authorization =
      'Basic ${base64Encode(utf8.encode('$nearbyUser:$_password'))}';
  var _invalidCodes = 0;
  var _retryAfter = Duration.zero;

  int get port => _servers.first.port;
  List<String> get endpoints => [
    for (final server in _servers) '${server.address.address}:$port',
  ];
  Iterable<String> get videos => _videos.keys;

  static Future<NearbyShareServer> start(
    List<SharedVideo> videos,
    List<InternetAddress> addresses,
  ) async {
    final entries = <String, StreamSource>{};
    for (final video in videos) {
      final name = video.name.replaceAll(RegExp(r'[/\\\x00-\x1f]'), '_');
      final extension = storageExtension(name);
      if (!videoExtensions.contains(extension) ||
          (video.source.length ?? 0) <= 0) {
        continue;
      }
      final dot = name.lastIndexOf('.');
      var displayName = name;
      for (var n = 2; entries.containsKey(displayName); n++) {
        displayName =
            '${name.substring(0, dot)} ($n).${name.substring(dot + 1)}';
      }
      entries[displayName] = video.source;
    }
    if (entries.isEmpty) {
      throw const StorageException(
        EmbyErrorKind.invalidInput,
        '没有可共享的视频。请选择已保存到本机的视频文件。',
      );
    }
    final servers = <HttpServer>[];
    for (final address in addresses.toSet()) {
      try {
        final server = await HttpServer.bind(
          address,
          servers.firstOrNull?.port ?? 0,
        );
        server.autoCompress = false;
        servers.add(server);
      } on SocketException {
        // An interface may have disconnected after enumerating addresses.
      }
    }
    if (servers.isEmpty) {
      throw const StorageException(
        EmbyErrorKind.network,
        '无法在局域网开启共享。请确认已连接 Wi-Fi 或有线网络。',
      );
    }
    final share = NearbyShareServer._(servers, entries);
    for (final server in servers) {
      server.listen((request) => unawaited(share._serve(request)));
    }
    return share;
  }

  Future<void> close() async {
    _videos.clear();
    await Future.wait(_servers.map((server) => server.close(force: true)));
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      final peer = request.connectionInfo?.remoteAddress;
      if (peer == null || (!LanNetwork.isPrivate(peer) && !peer.isLoopback)) {
        response.statusCode = HttpStatus.forbidden;
        return;
      }
      if (request.uri.path == '$nearbyRoot/connect' &&
          request.method == 'POST') {
        _connect(request);
        return;
      }
      if (request.headers[HttpHeaders.authorizationHeader]?.singleOrNull !=
          _authorization) {
        response.statusCode = HttpStatus.unauthorized;
        return;
      }
      final path = request.uri.pathSegments;
      if (request.method == 'PROPFIND' && request.uri.path == '$nearbyRoot/') {
        response.statusCode = 207; // WebDAV Multi-Status
        response.headers.contentType = ContentType(
          'application',
          'xml',
          charset: 'utf-8',
        );
        response.write(_listing());
        return;
      }
      final name =
          path.length == 3 && path[0] == 'maokai-nearby' && path[1] == 'v1'
          ? path[2]
          : null;
      final source = _videos[name];
      if (source == null || name == null) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      await serveStreamSource(request, source, name);
    } catch (_) {
      // The client may have cancelled a seek or exited playback.
    } finally {
      try {
        await response.close();
      } catch (_) {
        // The socket may already have been closed by the client or by Stop.
      }
    }
  }

  void _connect(HttpRequest request) {
    final response = request.response;
    if (_clock.elapsed < _retryAfter) {
      response.statusCode = HttpStatus.tooManyRequests;
      return;
    }
    if (request.headers[HttpHeaders.authorizationHeader]?.singleOrNull !=
        'Bearer $code') {
      _invalidCodes++;
      if (_invalidCodes >= 5) {
        _retryAfter = _clock.elapsed + const Duration(minutes: 1);
        _invalidCodes = 0;
      }
      response.statusCode = HttpStatus.unauthorized;
      return;
    }
    _invalidCodes = 0;
    response.headers.contentType = ContentType.text;
    response.write(_password);
  }

  String _listing() {
    final xml = XmlBuilder();
    xml.processing('xml', 'version="1.0" encoding="utf-8"');
    xml.element(
      'multistatus',
      namespaceUris: {null: 'DAV:'},
      nest: () {
        for (final entry in _videos.entries) {
          xml.element(
            'response',
            nest: () {
              xml.element(
                'href',
                nest: '$nearbyRoot/${Uri.encodeComponent(entry.key)}',
              );
              xml.element(
                'propstat',
                nest: () {
                  xml.element(
                    'prop',
                    nest: () {
                      xml.element('resourcetype');
                      xml.element(
                        'getcontentlength',
                        nest: entry.value.length.toString(),
                      );
                    },
                  );
                  xml.element('status', nest: 'HTTP/1.1 200 OK');
                },
              );
            },
          );
        }
      },
    );
    return xml.buildDocument().toXmlString();
  }
}
