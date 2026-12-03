import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../emby/emby.dart';
import 'storage_models.dart';

/// Bytes of one file that the local stream server can read at any offset.
abstract interface class StreamSource {
  /// The file size in bytes, or null when the share did not report it.
  int? get length;

  /// Opens bytes [start] through [end] inclusive, or to the end of the file
  /// when [end] is null. Completes when the share is ready to send; cancelling
  /// the stream releases the connection behind it.
  Future<Stream<List<int>>> open(int start, int? end);
}

/// Where the player reads a published file and its subtitles.
class PublishedStream {
  const PublishedStream(this.url, this.subtitles);

  final Uri url;
  final List<Uri> subtitles;
}

/// A loopback HTTP server that serves files from a share to the player with
/// byte ranges, so players seek in FTP files and read every share the same
/// way. Paths carry a random token, and subtitle paths sit under the video's
/// path so the player trusts them like the video itself.
class StorageStreamServer {
  StorageStreamServer() : _token = _randomToken();

  final String _token;
  final _media = <String, _Published>{};
  Future<HttpServer>? _server;
  var _next = 0;
  bool _closed = false;

  Future<PublishedStream> publish(
    StreamSource media,
    String name, {
    List<({StreamSource source, String name})> subtitles = const [],
  }) async {
    if (_closed) {
      throw const StorageException(EmbyErrorKind.cancelled, '播放已结束。');
    }
    final server = await (_server ??= _bind());
    final id = (++_next).toString();
    final file = 'media.${_safeExtension(name)}';
    _media[id] = _Published(media, name, [
      for (final subtitle in subtitles) (subtitle.source, subtitle.name),
    ]);
    Uri at(List<String> segments) => Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: server.port,
      pathSegments: [_token, id, file, ...segments],
    );
    return PublishedStream(at(const []), [
      for (final (index, subtitle) in subtitles.indexed)
        at(['$index', 'subtitle.${_safeExtension(subtitle.name)}']),
    ]);
  }

  /// Stops serving and drops every published file.
  Future<void> close() async {
    _closed = true;
    _media.clear();
    final server = _server;
    _server = null;
    if (server != null) await (await server).close(force: true);
  }

  Future<HttpServer> _bind() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    server.listen((request) => unawaited(_serve(request)));
    return server;
  }

  ({StreamSource source, String name})? _resolve(Uri uri) {
    final segments = uri.pathSegments;
    if (segments.length < 3 || segments.first != _token) return null;
    final published = _media[segments[1]];
    if (published == null) return null;
    if (segments.length == 3) {
      return (source: published.source, name: published.name);
    }
    if (segments.length != 5) return null;
    final index = int.tryParse(segments[3]);
    if (index == null || index < 0 || index >= published.subtitles.length) {
      return null;
    }
    final (source, name) = published.subtitles[index];
    return (source: source, name: name);
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      final target = _resolve(request.uri);
      if (target == null) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      await serveStreamSource(request, target.source, target.name);
    } catch (_) {
      // The player went away or the share failed mid-file; closing the
      // response below ends the connection and the player reopens it.
    } finally {
      try {
        await response.close();
      } catch (_) {
        // A short body or a dropped client leaves nothing else to do.
      }
    }
  }
}

/// Writes a seekable file to an HTTP response. The caller authorizes the
/// request, resolves its source, and closes the response.
Future<void> serveStreamSource(
  HttpRequest request,
  StreamSource source,
  String name,
) async {
  final response = request.response;
  if (request.method != 'GET' && request.method != 'HEAD') {
    response.statusCode = HttpStatus.methodNotAllowed;
    response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
    return;
  }
  final size = source.length;
  final ByteRange? range;
  try {
    range = ByteRange.parse(
      request.headers.value(HttpHeaders.rangeHeader),
      size,
    );
  } on RangeNotSatisfiable {
    response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
    response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
    return;
  }
  response.headers
    ..contentType = ContentType.parse(storageMimeType(name))
    ..set(HttpHeaders.acceptRangesHeader, size == null ? 'none' : 'bytes');
  final start = range?.start ?? 0;
  final end = range?.end ?? (size == null ? null : size - 1);
  if (range != null) {
    response.statusCode = HttpStatus.partialContent;
    response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes ${range.start}-${range.end}/$size',
    );
  }
  if (end != null) response.contentLength = end - start + 1;
  if (request.method == 'HEAD' || (end != null && end < start)) return;
  final Stream<List<int>> body;
  try {
    body = await source.open(start, end);
  } catch (error) {
    response.headers.clear();
    response.contentLength = 0;
    response.statusCode = switch (error) {
      StorageException(kind: EmbyErrorKind.notFound) => HttpStatus.notFound,
      StorageException(
        kind: EmbyErrorKind.unauthorized || EmbyErrorKind.forbidden,
      ) =>
        HttpStatus.forbidden,
      StorageException(kind: EmbyErrorKind.timeout) =>
        HttpStatus.gatewayTimeout,
      _ => HttpStatus.badGateway,
    };
    return;
  }
  await response.addStream(body);
}

class _Published {
  _Published(this.source, this.name, this.subtitles);

  final StreamSource source;
  final String name;
  final List<(StreamSource, String)> subtitles;
}

/// One `Range: bytes=…` request clamped to the file size.
class ByteRange {
  const ByteRange(this.start, this.end);

  final int start;

  /// Inclusive.
  final int end;

  /// The range to send, or null to send the whole file. Throws
  /// [RangeNotSatisfiable] for ranges that start past the end. Malformed
  /// headers and files of unknown size get the whole file.
  static ByteRange? parse(String? header, int? size) {
    if (header == null || size == null) return null;
    final value = header.trim().toLowerCase();
    if (!value.startsWith('bytes=')) return null;
    final first = value.substring(6).split(',').first.trim();
    final match = RegExp(r'^(\d*)-(\d*)$').firstMatch(first);
    if (match == null) return null;
    final from = match.group(1)!;
    final to = match.group(2)!;
    if (from.isEmpty) {
      final suffix = int.tryParse(to);
      if (suffix == null) return null;
      if (suffix == 0 || size == 0) throw const RangeNotSatisfiable();
      return ByteRange(max(0, size - suffix), size - 1);
    }
    final start = int.tryParse(from);
    if (start == null) return null;
    final requestedEnd = to.isEmpty ? null : int.tryParse(to);
    if (to.isNotEmpty && (requestedEnd == null || requestedEnd < start)) {
      return null;
    }
    if (start >= size) throw const RangeNotSatisfiable();
    return ByteRange(start, min(requestedEnd ?? size - 1, size - 1));
  }

  @override
  bool operator ==(Object other) =>
      other is ByteRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'bytes $start-$end';
}

class RangeNotSatisfiable implements Exception {
  const RangeNotSatisfiable();
}

String _randomToken() {
  final random = Random.secure();
  return [
    for (var i = 0; i < 16; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

String _safeExtension(String name) {
  final extension = storageExtension(name);
  return RegExp(r'^[a-z0-9]{1,8}$').hasMatch(extension) ? extension : 'bin';
}

/// Reads a file over HTTP(S) with ranges, e.g. from WebDAV or AList.
/// Redirects are followed by hand so credentials only go to the share's own
/// host, never to a CDN it redirects to.
class HttpStreamSource implements StreamSource {
  HttpStreamSource(
    this._client,
    this.uri, {
    this.headers = const {},
    required this.length,
  });

  final HttpClient _client;
  final Uri uri;
  final Map<String, String> headers;

  @override
  final int? length;

  @override
  Future<Stream<List<int>>> open(int start, int? end) async {
    final response = await _request(start, end);
    var skip = 0;
    if (response.statusCode == HttpStatus.ok) {
      // The server ignored the range: drop the bytes before it.
      skip = start;
    } else if (response.statusCode != HttpStatus.partialContent) {
      unawaited(response.drain<void>().catchError((Object _) {}));
      throw httpStorageFailure(response.statusCode);
    }
    var remaining = end == null ? null : end - start + 1;
    late final StreamController<List<int>> output;
    StreamSubscription<List<int>>? input;
    output = StreamController<List<int>>(
      onListen: () {
        input = response.listen(
          (chunk) {
            var bytes = chunk;
            if (skip > 0) {
              if (bytes.length <= skip) {
                skip -= bytes.length;
                return;
              }
              bytes = bytes.sublist(skip);
              skip = 0;
            }
            final left = remaining;
            if (left != null && bytes.length >= left) {
              output.add(bytes.length == left ? bytes : bytes.sublist(0, left));
              remaining = 0;
              unawaited(input?.cancel());
              unawaited(output.close());
              return;
            }
            if (left != null) remaining = left - bytes.length;
            output.add(bytes);
          },
          onError: (Object error, StackTrace stack) {
            output.addError(error, stack);
            unawaited(output.close());
          },
          onDone: () => unawaited(output.close()),
          cancelOnError: true,
        );
      },
      onPause: () => input?.pause(),
      onResume: () => input?.resume(),
      onCancel: () => input?.cancel(),
    );
    return output.stream;
  }

  Future<HttpClientResponse> _request(int start, int? end) async {
    var target = uri;
    for (var redirect = 0; redirect <= 5; redirect++) {
      final response = await _get(target, start, end);
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (response.isRedirect && location != null) {
        unawaited(response.drain<void>().catchError((Object _) {}));
        target = target.resolve(location);
        continue;
      }
      return response;
    }
    throw const StorageException(EmbyErrorKind.server, '存储服务器跳转次数过多。');
  }

  Future<HttpClientResponse> _get(Uri target, int start, int? end) async {
    HttpClientRequest? request;
    try {
      request = await _client.getUrl(target);
      request.followRedirects = false;
      if (_sameOrigin(target, uri)) headers.forEach(request.headers.set);
      request.headers
        ..set(HttpHeaders.acceptEncodingHeader, 'identity')
        ..set(HttpHeaders.rangeHeader, 'bytes=$start-${end ?? ''}');
      return await request.close().timeout(const Duration(seconds: 20));
    } on TimeoutException {
      request?.abort();
      throw const StorageException(EmbyErrorKind.timeout, '存储服务器响应超时。');
    } on HandshakeException {
      throw const StorageException(
        EmbyErrorKind.tls,
        '无法建立安全连接，请检查证书或关闭 HTTPS。',
      );
    } on IOException {
      throw StorageException(
        EmbyErrorKind.network,
        '无法连接 ${target.host}，请检查网络。',
      );
    }
  }
}

bool _sameOrigin(Uri a, Uri b) =>
    a.scheme == b.scheme && a.host == b.host && a.port == b.port;

/// The message for an HTTP status a share answered with.
StorageException httpStorageFailure(int status) => switch (status) {
  401 => const StorageException(
    EmbyErrorKind.unauthorized,
    '用户名或密码错误。',
    statusCode: 401,
  ),
  403 => const StorageException(
    EmbyErrorKind.forbidden,
    '没有权限访问这个位置。',
    statusCode: 403,
  ),
  404 || 410 => StorageException(
    EmbyErrorKind.notFound,
    '找不到这个文件或文件夹。',
    statusCode: status,
  ),
  416 => const StorageException(
    EmbyErrorKind.server,
    '存储服务器无法读取请求的位置。',
    statusCode: 416,
  ),
  _ => StorageException(
    EmbyErrorKind.server,
    '存储服务器返回错误（HTTP $status）。',
    statusCode: status,
  ),
};
