import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import '../emby/emby.dart';
import '../network/global_proxy.dart';
import 'storage_client.dart';
import 'storage_models.dart';
import 'stream_server.dart';

const _dav = 'DAV:';

const _propfind =
    '<?xml version="1.0" encoding="utf-8"?>'
    '<D:propfind xmlns:D="DAV:"><D:prop>'
    '<D:resourcetype/><D:getcontentlength/><D:getlastmodified/>'
    '</D:prop></D:propfind>';

/// Browses a WebDAV server with PROPFIND and streams files with the same
/// Basic credentials.
class WebDavClient extends ProxiedStorageClient {
  WebDavClient(this.connection, {String? password, Dio? dio})
    : _password = password ?? '',
      _dio = dio ?? storageDio();

  final StorageConnection connection;
  final String _password;
  final Dio _dio;
  HttpClient? _http;

  List<String> get _root => storageSegments(connection.path);

  /// The address of [path] under the WebDAV root. Folders end with a slash,
  /// which servers such as Apache require for PROPFIND.
  Uri url(String path, {bool directory = false}) {
    final segments = [..._root, ...storageSegments(path)];
    return Uri(
      scheme: connection.usesHttps ? 'https' : 'http',
      host: uriHost(connection.host),
      port: connection.port,
      pathSegments: [...segments, if (directory || segments.isEmpty) ''],
    );
  }

  Map<String, String> get _credentials => connection.anonymous
      ? const {}
      : {
          HttpHeaders.authorizationHeader:
              'Basic ${base64Encode(utf8.encode('${connection.username}:$_password'))}',
        };

  @override
  Future<List<StorageEntry>> list(String path) async {
    final target = url(path, directory: true);
    final Response<String> response;
    try {
      response = await _dio.requestUri<String>(
        target,
        data: _propfind,
        options: Options(
          method: 'PROPFIND',
          responseType: ResponseType.plain,
          headers: {
            'Depth': '1',
            Headers.contentTypeHeader: 'application/xml; charset=utf-8',
            ..._credentials,
          },
        ),
      );
    } catch (error) {
      throw storageNetworkFailure(error, connection.host);
    }
    final status = response.statusCode ?? 0;
    final redirect = storageRedirectFailure(
      status,
      response.headers.value(HttpHeaders.locationHeader),
      target,
    );
    if (redirect != null) throw redirect;
    if (status == 405 || status == 501) {
      throw const StorageException(
        EmbyErrorKind.invalidAddress,
        '这个地址没有提供 WebDAV 服务，请检查端口和路径。',
      );
    }
    if (status != 207 && status != 200) throw httpStorageFailure(status);
    try {
      return parseWebDavListing(
        response.data ?? '',
        requestPath: target.path,
        parent: path,
      );
    } on XmlException {
      throw const StorageException(
        EmbyErrorKind.invalidResponse,
        '服务器返回的不是 WebDAV 目录，请检查端口和路径。',
      );
    }
  }

  @override
  Future<PublishedStream> stream(
    StorageEntry file, {
    List<StorageEntry> subtitles = const [],
  }) {
    final http = _http ??= globalProxy.httpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    StreamSource source(StorageEntry entry) => HttpStreamSource(
      http,
      url(entry.path),
      headers: _credentials,
      length: entry.size,
    );
    return publish(
      source(file),
      file.name,
      subtitles: [
        for (final subtitle in subtitles)
          (source: source(subtitle), name: subtitle.name),
      ],
    );
  }

  @override
  Future<void> close() async {
    await super.close();
    _http?.close(force: true);
    _http = null;
    _dio.close(force: true);
  }
}

/// The children listed in a PROPFIND `multistatus` reply for the folder at
/// [requestPath] (the encoded URL path that was asked for). [parent] is the
/// folder's storage path, which the children's paths are built on.
List<StorageEntry> parseWebDavListing(
  String body, {
  required String requestPath,
  required String parent,
}) {
  final document = XmlDocument.parse(body);
  final self = _hrefSegments(requestPath);
  final entries = <StorageEntry>[];
  final seen = <String>{};
  var first = true;
  for (final response in document.findAllElements(
    'response',
    namespaceUri: _dav,
  )) {
    final isFirst = first;
    first = false;
    final href = response
        .findElements('href', namespaceUri: _dav)
        .firstOrNull
        ?.innerText
        .trim();
    if (href == null || href.isEmpty) continue;
    final segments = _hrefSegments(href);
    final props = _okProps(response);
    final isDirectory =
        href.endsWith('/') ||
        props.any(
          (prop) =>
              prop.findAllElements('collection', namespaceUri: _dav).isNotEmpty,
        );
    if (listEquals(segments, self) || segments.isEmpty) continue;
    final underSelf =
        segments.length == self.length + 1 &&
        listEquals(segments.sublist(0, self.length), self);
    // Behind a proxy that rewrites paths, the folder itself comes first.
    if (!underSelf && isFirst && isDirectory) continue;
    final name = segments.last;
    if (name == '.' || name == '..' || !seen.add(name)) continue;
    String? text(String element) => props
        .expand((prop) => prop.findElements(element, namespaceUri: _dav))
        .firstOrNull
        ?.innerText
        .trim();
    entries.add(
      StorageEntry(
        name: name,
        path: joinStoragePath(parent, name),
        isDirectory: isDirectory,
        size: isDirectory ? null : int.tryParse(text('getcontentlength') ?? ''),
        modified: _httpDate(text('getlastmodified')),
      ),
    );
  }
  return entries;
}

/// The `prop` elements of propstats that succeeded.
List<XmlElement> _okProps(XmlElement response) => [
  for (final propstat in response.findElements('propstat', namespaceUri: _dav))
    if (_succeeded(propstat))
      ...propstat.findElements('prop', namespaceUri: _dav),
];

bool _succeeded(XmlElement propstat) {
  final status = propstat
      .findElements('status', namespaceUri: _dav)
      .firstOrNull
      ?.innerText;
  return status == null || RegExp(r'\s2\d\d(\s|$)').hasMatch(status);
}

/// Decoded path segments of an href, which may be a full URL, an absolute
/// path, or carelessly encoded.
List<String> _hrefSegments(String href) {
  var path = href;
  final scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://[^/]*').firstMatch(href);
  if (scheme != null) path = href.substring(scheme.end);
  final query = path.indexOf('?');
  if (query >= 0) path = path.substring(0, query);
  return [
    for (final part in path.split('/'))
      if (part.isNotEmpty) _decode(part),
  ];
}

String _decode(String segment) {
  try {
    return Uri.decodeComponent(segment);
  } on ArgumentError {
    return segment;
  } on FormatException {
    return segment;
  }
}

DateTime? _httpDate(String? value) {
  if (value == null || value.isEmpty) return null;
  try {
    return HttpDate.parse(value);
  } on Object {
    return DateTime.tryParse(value);
  }
}
