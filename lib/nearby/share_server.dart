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
import 'discovery.dart';
import 'pairing_store.dart';
import 'share_entries.dart';

const nearbyRoot = '/maokai-nearby/v1';
const nearbyUser = 'maokai';
const nearbyCodeLength = 8;

/// Serves the explicitly selected files or folder. A short-lived code exchanges
/// for a session password so incorrect codes cannot interrupt a valid stream.
class NearbyShareServer {
  NearbyShareServer._(
    this._servers,
    this._root,
    this._identity,
    this._proxyPort,
    this.code,
  );

  static String newCode() => Random.secure()
      .nextInt(100000000)
      .toString()
      .padLeft(nearbyCodeLength, '0');

  final List<HttpServer> _servers;
  final SharedFolder? _root;
  final int? _proxyPort;
  final NearbyShareIdentity? _identity;
  final String code;
  final _clock = Stopwatch()..start();
  final _password = const Uuid().v4();
  final _session = newNearbyId();
  late final _authorization =
      'Basic ${base64Encode(utf8.encode('$nearbyUser:$_password'))}';
  var _invalidCodes = 0;
  var _retryAfter = Duration.zero;

  int get port => _servers.first.port;
  String? get deviceId => _identity?.id;
  List<String> get endpoints => [
    for (final server in _servers) '${server.address.address}:$port',
  ];

  static Future<NearbyShareServer> start(
    SharedFolder folder,
    List<InternetAddress> addresses, {
    NearbyShareIdentity? identity,
  }) => _start(addresses, folder: folder, identity: identity, code: newCode());

  static Future<NearbyShareServer> startProxy(
    List<InternetAddress> addresses, {
    required NearbyShareIdentity identity,
    required int proxyPort,
    required String code,
  }) => _start(addresses, identity: identity, proxyPort: proxyPort, code: code);

  static Future<NearbyShareServer> _start(
    List<InternetAddress> addresses, {
    SharedFolder? folder,
    NearbyShareIdentity? identity,
    int? proxyPort,
    required String code,
  }) async {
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
    final share = NearbyShareServer._(
      servers,
      folder,
      identity,
      proxyPort,
      code,
    );
    for (final server in servers) {
      server.listen(
        (request) => unawaited(share._serve(request, server.address.address)),
      );
    }
    return share;
  }

  Future<void> close() async {
    await Future.wait(_servers.map((server) => server.close(force: true)));
  }

  Future<void> _serve(HttpRequest request, String host) async {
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
      if (request.uri.path == '$nearbyRoot/identity' &&
          request.method == 'GET') {
        _describe(request, host);
        return;
      }
      if (_proxyPort != null) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      if (!_authorized(
        request.headers[HttpHeaders.authorizationHeader]?.singleOrNull,
      )) {
        response.statusCode = HttpStatus.unauthorized;
        return;
      }
      if (!request.uri.path.startsWith('$nearbyRoot/')) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      final path = request.uri.pathSegments.skip(2).toList();
      if (path.lastOrNull == '') path.removeLast();
      final SharedEntry? entry;
      try {
        entry = await _resolve(path);
        if (entry is SharedFolder && request.method == 'PROPFIND') {
          final children = sharedChildren(await entry.list());
          response.statusCode = 207; // WebDAV Multi-Status
          response.headers.contentType = ContentType(
            'application',
            'xml',
            charset: 'utf-8',
          );
          response.write(_listing(path, children));
          return;
        }
      } on StorageException catch (error) {
        response.statusCode = error.kind == EmbyErrorKind.forbidden
            ? HttpStatus.forbidden
            : HttpStatus.notFound;
        return;
      } on IOException {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      if (entry is! SharedFile) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      await serveStreamSource(request, entry.source, entry.name);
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
    final identity = _identity;
    if (identity != null &&
        request.headers.value(HttpHeaders.acceptHeader) == 'application/json') {
      final pairing = identity.pairing(newNearbyId());
      response.headers.contentType = ContentType.json;
      response.write(
        jsonEncode({
          'id': identity.id,
          'kind': identity.kind.name,
          'pair': pairing.id,
          'key': pairing.key,
          if (_proxyPort == null) 'password': _password,
          'proxyPort': ?_proxyPort,
        }),
      );
      return;
    }
    if (_proxyPort != null) {
      response.statusCode = HttpStatus.notAcceptable;
      return;
    }
    response.headers.contentType = ContentType.text;
    response.write(_password);
  }

  void _describe(HttpRequest request, String host) {
    final response = request.response;
    final identity = _identity;
    if (identity == null) {
      response.statusCode = HttpStatus.notFound;
      return;
    }
    final query = request.uri.queryParameters;
    final pair = query['pair'];
    final challenge = query['challenge'];
    if (query.isNotEmpty && (!isNearbyId(pair) || !isNearbyId(challenge))) {
      response.statusCode = HttpStatus.badRequest;
      return;
    }
    // Prove possession of the saved key before the client uses this address.
    response.headers.contentType = ContentType.json;
    response.write(
      jsonEncode({
        'id': identity.id,
        'kind': identity.kind.name,
        if (pair != null && challenge != null)
          if (_proxyPort case final port?) ...{
            'proxyPort': port,
            'proof': identity.pairing(pair).proxyProof(challenge, host, port),
          } else ...{
            'session': _session,
            'proof': identity.pairing(pair).proof(challenge, _session),
          },
      }),
    );
  }

  bool _authorized(String? authorization) {
    if (authorization == _authorization) return true;
    final identity = _identity;
    if (identity == null ||
        authorization == null ||
        !authorization.startsWith('Basic ')) {
      return false;
    }
    try {
      final credentials = ascii
          .decode(base64Decode(authorization.substring(6)))
          .split(':');
      final username = credentials.first;
      if (credentials.length != 2 || !username.startsWith('$nearbyUser-')) {
        return false;
      }
      final id = username.substring(nearbyUser.length + 1);
      if (!isNearbyId(id)) return false;
      return matchesNearbyProof(
        identity.pairing(id).playbackPassword(_session),
        credentials.last,
      );
    } on FormatException {
      return false;
    }
  }

  Future<SharedEntry?> _resolve(List<String> path) async {
    SharedEntry? entry = _root;
    for (final name in path) {
      if (entry is! SharedFolder) return null;
      entry = sharedChildren(await entry.list())[name];
    }
    return entry;
  }

  String _listing(List<String> path, Map<String, SharedEntry> entries) {
    final base = [...Uri.parse(nearbyRoot).pathSegments, ...path];
    final xml = XmlBuilder();
    xml.processing('xml', 'version="1.0" encoding="utf-8"');
    xml.element(
      'multistatus',
      namespaceUris: {null: 'DAV:'},
      nest: () {
        for (final MapEntry(key: name, value: entry) in entries.entries) {
          final directory = entry is SharedFolder;
          final href = Uri(pathSegments: ['', ...base, name, if (directory) ''])
              .toString();
          xml.element(
            'response',
            nest: () {
              xml.element('href', nest: href);
              xml.element(
                'propstat',
                nest: () {
                  xml.element(
                    'prop',
                    nest: () {
                      xml.element(
                        'resourcetype',
                        nest: () {
                          if (directory) xml.element('collection');
                        },
                      );
                      if (entry case SharedFile(source: final source)) {
                        if (source.length case final int length) {
                          xml.element(
                            'getcontentlength',
                            nest: length.toString(),
                          );
                        }
                      }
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
