import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../emby/emby.dart';
import 'storage_client.dart';
import 'storage_models.dart';
import 'stream_server.dart';

/// Where and as whom to sign in to an FTP server.
class FtpEndpoint {
  const FtpEndpoint({
    required this.host,
    required this.port,
    required this.username,
    required this.password,
  });

  factory FtpEndpoint.of(StorageConnection connection, String? password) =>
      FtpEndpoint(
        host: uriHost(connection.host),
        port: connection.port,
        username: connection.anonymous || connection.username.isEmpty
            ? 'anonymous'
            : connection.username,
        password: connection.anonymous || connection.username.isEmpty
            ? 'maokai@'
            : password ?? '',
      );

  final String host;
  final int port;
  final String username;
  final String password;
}

class FtpReply {
  const FtpReply(this.code, this.lines);

  final int code;
  final List<String> lines;

  String get text => lines.join('\n');
  bool get preliminary => code >= 100 && code < 200;
  bool get completion => code >= 200 && code < 300;
}

/// A file or folder from an FTP listing.
class FtpListing {
  const FtpListing(
    this.name, {
    required this.isDirectory,
    this.size,
    this.modified,
  });

  final String name;
  final bool isDirectory;
  final int? size;
  final DateTime? modified;
}

/// One signed-in FTP control connection, in passive mode with UTF-8 names
/// and binary transfers.
class FtpSession {
  FtpSession._(this._socket, this.endpoint) {
    // Command writes handle failures through flush().
    _socket.done.ignore();
    _subscription = _socket.listen(
      _receive,
      onError: (Object error) {
        _failure ??= storageNetworkFailure(error, endpoint.host);
        _wake();
      },
      onDone: () {
        _failure ??= const StorageException(
          EmbyErrorKind.network,
          'FTP 服务器断开了连接。',
        );
        _wake();
      },
    );
  }

  static const replyTimeout = Duration(seconds: 20);

  final Socket _socket;
  final FtpEndpoint endpoint;
  late final StreamSubscription<Uint8List> _subscription;
  final _partial = <int>[];
  final _lines = Queue<String>();
  Completer<void>? _waiting;
  StorageException? _failure;
  bool _extendedPassive = true;
  bool? _machineListing;

  bool get closed => _failure != null;

  static Future<FtpSession> connect(FtpEndpoint endpoint) async {
    if (hasControlCharacters(endpoint.username) ||
        hasControlCharacters(endpoint.password)) {
      throw const StorageException(
        EmbyErrorKind.invalidInput,
        '用户名或密码中包含不支持的字符。',
      );
    }
    final Socket socket;
    try {
      socket = await Socket.connect(
        endpoint.host,
        endpoint.port,
        timeout: const Duration(seconds: 10),
      );
    } catch (error) {
      if (error is SocketException &&
          error.message.toLowerCase().contains('timed out')) {
        throw StorageException(
          EmbyErrorKind.timeout,
          '连接 ${endpoint.host} 超时，请检查地址、端口和网络。',
        );
      }
      throw storageNetworkFailure(error, endpoint.host);
    }
    socket.setOption(SocketOption.tcpNoDelay, true);
    final session = FtpSession._(socket, endpoint);
    try {
      await session._signIn();
      return session;
    } catch (_) {
      session.destroy();
      rethrow;
    }
  }

  Future<void> _signIn() async {
    var greeting = await _reply();
    while (greeting.code == 120) {
      greeting = await _reply();
    }
    if (greeting.code != 220) {
      throw StorageException(
        EmbyErrorKind.server,
        greeting.code == 421
            ? 'FTP 服务器连接数已满，请稍后重试。'
            : 'FTP 服务器拒绝了连接（${greeting.code}）。',
      );
    }
    var reply = await send('USER ${endpoint.username}');
    if (reply.code == 331 || reply.code == 332) {
      reply = await send('PASS ${endpoint.password}');
    }
    if (!reply.completion) {
      throw StorageException(
        EmbyErrorKind.unauthorized,
        reply.code == 530 || reply.code == 331 || reply.code == 332
            ? 'FTP 用户名或密码错误。'
            : 'FTP 服务器拒绝登录（${reply.code}）。',
      );
    }
    // Servers that already use UTF-8 may refuse this; names decode as UTF-8
    // either way.
    await send('OPTS UTF8 ON');
    final type = await send('TYPE I');
    if (!type.completion) {
      throw const StorageException(EmbyErrorKind.server, 'FTP 服务器不支持二进制传输。');
    }
  }

  void _receive(Uint8List data) {
    for (final byte in data) {
      if (byte != 0x0a) {
        _partial.add(byte);
        continue;
      }
      var end = _partial.length;
      if (end > 0 && _partial[end - 1] == 0x0d) end--;
      _lines.add(utf8.decode(_partial.sublist(0, end), allowMalformed: true));
      _partial.clear();
    }
    _wake();
  }

  void _wake() {
    final waiting = _waiting;
    _waiting = null;
    if (waiting != null && !waiting.isCompleted) waiting.complete();
  }

  Future<String> _line() async {
    while (_lines.isEmpty) {
      final failure = _failure;
      if (failure != null) throw failure;
      final waiting = _waiting = Completer<void>();
      try {
        await waiting.future.timeout(replyTimeout);
      } on TimeoutException {
        destroy();
        throw const StorageException(EmbyErrorKind.timeout, 'FTP 服务器响应超时。');
      }
    }
    return _lines.removeFirst();
  }

  Future<FtpReply> _reply() async {
    final first = await _line();
    final code = first.length >= 3 ? int.tryParse(first.substring(0, 3)) : null;
    if (code == null) {
      throw const StorageException(
        EmbyErrorKind.invalidResponse,
        '这个地址不是 FTP 服务，请检查端口。',
      );
    }
    final lines = [first.length > 4 ? first.substring(4) : ''];
    if (first.length > 3 && first[3] == '-') {
      while (true) {
        final line = await _line();
        if (line == '$code' || line.startsWith('$code ')) {
          lines.add(line.length > 4 ? line.substring(4) : '');
          break;
        }
        lines.add(line);
      }
    }
    return FtpReply(code, lines);
  }

  Future<FtpReply> send(String command) {
    if (hasControlCharacters(command)) {
      throw const StorageException(EmbyErrorKind.invalidInput, '文件名中包含不支持的字符。');
    }
    final failure = _failure;
    if (failure != null) throw failure;
    _socket.add(utf8.encode('$command\r\n'));
    return _reply();
  }

  /// Opens a passive data connection: EPSV first, then PASV. Data always
  /// goes to the control connection's address, as PASV answers from behind
  /// NAT often name an internal one.
  Future<Socket> _passive() async {
    if (_extendedPassive) {
      final reply = await send('EPSV');
      final port = reply.code == 229
          ? RegExp(r'\(([^\d\s])\1\1(\d+)\1\)').firstMatch(reply.text)?.group(2)
          : null;
      if (port != null) return _connectData(int.parse(port));
      _extendedPassive = false;
    }
    final reply = await send('PASV');
    final match = RegExp(r'(\d+),\s*(\d+),\s*(\d+),\s*(\d+),\s*(\d+),\s*(\d+)')
        .firstMatch(reply.text);
    if (reply.code != 227 || match == null) {
      throw StorageException(
        EmbyErrorKind.server,
        'FTP 服务器不支持被动模式（${reply.code}）。',
      );
    }
    return _connectData(
      int.parse(match.group(5)!) * 256 + int.parse(match.group(6)!),
    );
  }

  Future<Socket> _connectData(int port) async {
    try {
      return await Socket.connect(
        _socket.remoteAddress,
        port,
        timeout: const Duration(seconds: 10),
      );
    } catch (_) {
      throw const StorageException(
        EmbyErrorKind.network,
        '无法建立 FTP 数据连接，请检查防火墙和被动模式端口。',
      );
    }
  }

  /// The entries of the folder at [path]: MLSD where supported, else LIST.
  Future<List<FtpListing>> list(String path) async {
    final cwd = await send('CWD $path');
    if (!cwd.completion) {
      throw const StorageException(EmbyErrorKind.notFound, '找不到这个文件夹。');
    }
    if (_machineListing != false) {
      final text = await _transfer('MLSD');
      if (text != null) {
        _machineListing = true;
        return parseMlsd(text);
      }
      _machineListing = false;
    }
    // Some servers answer LIST in an empty folder with 550.
    final text = await _transfer('LIST');
    return text == null ? const [] : parseFtpList(text);
  }

  /// Runs a listing command and returns what it sent, or null when the
  /// server refused it.
  Future<String?> _transfer(String command) async {
    final data = await _passive();
    final bytes = BytesBuilder(copy: false);
    final received = Completer<void>();
    data.listen(
      bytes.add,
      onError: (Object error) {
        if (!received.isCompleted) received.completeError(error);
      },
      onDone: () {
        if (!received.isCompleted) received.complete();
      },
      cancelOnError: true,
    );
    final finished = received.future..ignore();
    final FtpReply reply;
    try {
      reply = await send(command);
    } catch (_) {
      data.destroy();
      rethrow;
    }
    if (!reply.preliminary) {
      data.destroy();
      if (reply.code >= 500) return null;
      throw StorageException(
        EmbyErrorKind.server,
        'FTP 服务器无法列出文件夹（${reply.code}）。',
      );
    }
    try {
      await finished.timeout(const Duration(seconds: 60));
    } on TimeoutException {
      data.destroy();
      throw const StorageException(EmbyErrorKind.timeout, 'FTP 列表传输超时。');
    } catch (error) {
      throw storageNetworkFailure(error, endpoint.host);
    }
    final done = await _reply();
    if (!done.completion) {
      throw StorageException(EmbyErrorKind.server, 'FTP 列表传输失败（${done.code}）。');
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  /// The size of the file at [path], or null if the server does not say.
  Future<int?> size(String path) async {
    final reply = await send('SIZE $path');
    return reply.code == 213 ? int.tryParse(reply.text.trim()) : null;
  }

  /// Starts sending [path] from byte [offset] and returns the data
  /// connection that carries it.
  Future<Socket> retrieve(String path, int offset) async {
    final data = await _passive();
    try {
      if (offset > 0) {
        final rest = await send('REST $offset');
        if (rest.code != 350) {
          throw const StorageException(
            EmbyErrorKind.server,
            'FTP 服务器不支持断点续传，无法从中间开始播放。',
          );
        }
      }
      final reply = await send('RETR $path');
      if (!reply.preliminary) {
        throw reply.code == 550
            ? const StorageException(EmbyErrorKind.notFound, '找不到这个文件。')
            : StorageException(
                EmbyErrorKind.server,
                'FTP 服务器无法发送文件（${reply.code}）。',
              );
      }
      return data;
    } catch (_) {
      data.destroy();
      rethrow;
    }
  }

  /// Closes the control connection right away.
  void destroy() {
    _failure ??= const StorageException(EmbyErrorKind.cancelled, 'FTP 连接已关闭。');
    unawaited(_subscription.cancel());
    _socket.destroy();
    _wake();
  }

  /// Says goodbye, then closes.
  Future<void> quit() async {
    if (!closed) {
      try {
        _socket.add(utf8.encode('QUIT\r\n'));
        await _socket.flush().timeout(const Duration(seconds: 2));
      } catch (_) {
        // Closing anyway.
      }
    }
    destroy();
  }
}

/// Reads a range of an FTP file: a new signed-in connection per range,
/// `REST` to the start, `RETR`, and the data connection closed as soon as
/// the range is complete or the player stops reading.
class FtpStreamSource implements StreamSource {
  FtpStreamSource(this.endpoint, this.path, {required this.length});

  final FtpEndpoint endpoint;
  final String path;

  @override
  final int? length;

  @override
  Future<Stream<List<int>>> open(int start, int? end) async {
    final session = await FtpSession.connect(endpoint);
    final Socket data;
    try {
      data = await session.retrieve(path, start);
    } catch (_) {
      session.destroy();
      rethrow;
    }
    var remaining = end == null ? null : end - start + 1;
    StreamSubscription<Uint8List>? input;
    var released = false;
    void release() {
      if (released) return;
      released = true;
      unawaited(input?.cancel());
      data.destroy();
      session.destroy();
    }

    late final StreamController<List<int>> output;
    output = StreamController<List<int>>(
      onListen: () {
        input = data.listen(
          (chunk) {
            final left = remaining;
            if (left != null && chunk.length >= left) {
              output.add(
                chunk.length == left
                    ? chunk
                    : Uint8List.sublistView(chunk, 0, left),
              );
              remaining = 0;
              release();
              unawaited(output.close());
              return;
            }
            if (left != null) remaining = left - chunk.length;
            output.add(chunk);
          },
          onError: (Object error, StackTrace stack) {
            release();
            output.addError(error, stack);
            unawaited(output.close());
          },
          onDone: () {
            release();
            unawaited(output.close());
          },
          cancelOnError: true,
        );
      },
      onPause: () => input?.pause(),
      onResume: () => input?.resume(),
      onCancel: release,
    );
    return output.stream;
  }
}

/// Browses an FTP server and serves its files to the player through the
/// local range proxy.
class FtpStorageClient extends ProxiedStorageClient {
  FtpStorageClient(this.connection, {String? password})
    : endpoint = FtpEndpoint.of(connection, password);

  final StorageConnection connection;
  final FtpEndpoint endpoint;
  FtpSession? _session;
  Future<void> _queue = Future.value();

  /// The server path of [path], which is relative to the starting folder.
  String remote(String path) =>
      normalizeStoragePath('${connection.path}/$path');

  @override
  Future<List<StorageEntry>> list(String path) {
    final folder = normalizeStoragePath(path);
    return _withSession((session) async {
      final listings = await session.list(remote(folder));
      return [
        for (final listing in listings)
          if (!listing.name.contains('/'))
            StorageEntry(
              name: listing.name,
              path: joinStoragePath(folder, listing.name),
              isDirectory: listing.isDirectory,
              size: listing.size,
              modified: listing.modified,
            ),
      ];
    });
  }

  @override
  Future<PublishedStream> stream(
    StorageEntry file, {
    List<StorageEntry> subtitles = const [],
  }) async {
    // Listings can report a link's own size; SIZE reports the file's.
    final size =
        await _withSession((session) => session.size(remote(file.path)))
            .catchError((Object _) => null) ??
        file.size;
    // Playback opens a connection per range; free the browsing one so
    // servers that limit connections per address keep a slot for it.
    await _releaseBrowsing();
    return publish(
      FtpStreamSource(endpoint, remote(file.path), length: size),
      file.name,
      subtitles: [
        for (final subtitle in subtitles)
          (
            source: FtpStreamSource(
              endpoint,
              remote(subtitle.path),
              length: subtitle.size,
            ),
            name: subtitle.name,
          ),
      ],
    );
  }

  @override
  Future<void> close() async {
    await super.close();
    final session = _session;
    _session = null;
    await session?.quit();
  }

  /// Closes the browsing connection; the next listing opens a new one.
  Future<void> _releaseBrowsing() {
    final result = _queue.then((_) async {
      final session = _session;
      _session = null;
      await session?.quit();
    });
    _queue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// Runs [action] on the shared browsing connection, one at a time,
  /// reconnecting once if the server dropped an idle connection.
  Future<T> _withSession<T>(Future<T> Function(FtpSession session) action) {
    final result = _queue.then((_) async {
      for (var attempt = 0; ; attempt++) {
        final reused = _session != null && !_session!.closed;
        final session = reused ? _session! : await FtpSession.connect(endpoint);
        _session = session;
        try {
          return await action(session);
        } on StorageException catch (error) {
          final dropped =
              error.kind == EmbyErrorKind.network ||
              error.kind == EmbyErrorKind.timeout;
          if (dropped) {
            session.destroy();
            _session = null;
          }
          if (!dropped || !reused || attempt > 0) rethrow;
        }
      }
    });
    _queue = result.then((_) {}, onError: (Object _) {});
    return result;
  }
}

/// Parses an MLSD reply: `type=file;size=12;modify=20240101120000; name`.
List<FtpListing> parseMlsd(String text) {
  final entries = <FtpListing>[];
  for (final line in const LineSplitter().convert(text)) {
    final space = line.indexOf(' ');
    if (space <= 0) continue;
    final name = line.substring(space + 1);
    if (name.isEmpty || name == '.' || name == '..') continue;
    final facts = <String, String>{};
    for (final fact in line.substring(0, space).split(';')) {
      final equals = fact.indexOf('=');
      if (equals > 0) {
        facts[fact.substring(0, equals).toLowerCase()] = fact.substring(
          equals + 1,
        );
      }
    }
    final type = (facts['type'] ?? '').toLowerCase();
    if (type == 'cdir' || type == 'pdir') continue;
    final link = type.startsWith('os.unix=slink') || type.contains('symlink');
    final isDirectory = type == 'dir' || (link && !_namesFile(name));
    entries.add(
      FtpListing(
        name,
        isDirectory: isDirectory,
        size: isDirectory ? null : int.tryParse(facts['size'] ?? ''),
        modified: _machineTime(facts['modify']),
      ),
    );
  }
  return entries;
}

final _unixListing = RegExp(
  r'^([\-dlbcps])[rwxsStTlL\-]{9}\S*\s+\d+\s+(?:\S+\s+){1,2}?(\d+)\s+'
  r'([A-Za-z]{3})\s+(\d{1,2})\s+(\d{1,2}:\d{2}|\d{4})\s(.+)$',
);

final _unixIsoListing = RegExp(
  r'^([\-dlbcps])[rwxsStTlL\-]{9}\S*\s+\d+\s+(?:\S+\s+){1,2}?(\d+)\s+'
  r'(\d{4})-(\d{2})-(\d{2})\s+(\d{1,2}):(\d{2})\s(.+)$',
);

final _dosListing = RegExp(
  r'^(\d{2})-(\d{2})-(\d{2,4})\s+(\d{1,2}):(\d{2})\s*([AaPp][Mm])?\s+'
  r'(<DIR>|\d+)\s+(.+)$',
);

const _months = [
  'jan',
  'feb',
  'mar',
  'apr',
  'may',
  'jun',
  'jul',
  'aug',
  'sep',
  'oct',
  'nov',
  'dec',
];

/// Parses LIST output in the Unix `ls -l` and Windows/IIS formats. [now]
/// fixes the year for recent Unix dates, which omit it.
List<FtpListing> parseFtpList(String text, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final entries = <FtpListing>[];
  for (final line in const LineSplitter().convert(text)) {
    FtpListing? entry;
    if (_unixListing.firstMatch(line) case final match?) {
      final month = _months.indexOf(match.group(3)!.toLowerCase()) + 1;
      final day = int.parse(match.group(4)!);
      final clock = match.group(5)!;
      DateTime? modified;
      if (month > 0) {
        if (clock.contains(':')) {
          final [hour, minute] = clock.split(':').map(int.parse).toList();
          modified = DateTime(today.year, month, day, hour, minute);
          if (modified.isAfter(today.add(const Duration(days: 2)))) {
            modified = DateTime(today.year - 1, month, day, hour, minute);
          }
        } else {
          modified = DateTime(int.parse(clock), month, day);
        }
      }
      entry = _unixEntry(
        match.group(1)!,
        int.parse(match.group(2)!),
        match.group(6)!,
        modified,
      );
    } else if (_unixIsoListing.firstMatch(line) case final match?) {
      entry = _unixEntry(
        match.group(1)!,
        int.parse(match.group(2)!),
        match.group(8)!,
        DateTime(
          int.parse(match.group(3)!),
          int.parse(match.group(4)!),
          int.parse(match.group(5)!),
          int.parse(match.group(6)!),
          int.parse(match.group(7)!),
        ),
      );
    } else if (_dosListing.firstMatch(line) case final match?) {
      var year = int.parse(match.group(3)!);
      if (year < 100) year += year < 70 ? 2000 : 1900;
      var hour = int.parse(match.group(4)!);
      final half = match.group(6)?.toLowerCase();
      if (half == 'pm' && hour < 12) hour += 12;
      if (half == 'am' && hour == 12) hour = 0;
      final directory = match.group(7) == '<DIR>';
      entry = FtpListing(
        match.group(8)!,
        isDirectory: directory,
        size: directory ? null : int.parse(match.group(7)!),
        modified: DateTime(
          year,
          int.parse(match.group(1)!),
          int.parse(match.group(2)!),
          hour,
          int.parse(match.group(5)!),
        ),
      );
    }
    if (entry == null || entry.name == '.' || entry.name == '..') continue;
    entries.add(entry);
  }
  return entries;
}

FtpListing _unixEntry(String type, int size, String name, DateTime? modified) {
  if (type == 'l') {
    final arrow = name.indexOf(' -> ');
    final linkName = arrow > 0 ? name.substring(0, arrow) : name;
    final directory = !_namesFile(linkName);
    return FtpListing(
      linkName,
      isDirectory: directory,
      size: directory ? null : size,
      modified: modified,
    );
  }
  final directory = type == 'd';
  return FtpListing(
    name,
    isDirectory: directory,
    size: directory ? null : size,
    modified: modified,
  );
}

/// Links do not say what they point to; names with media extensions are
/// taken as files.
bool _namesFile(String name) {
  final extension = storageExtension(name);
  return videoExtensions.contains(extension) ||
      subtitleExtensions.contains(extension);
}

DateTime? _machineTime(String? value) {
  if (value == null) return null;
  final match = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})')
      .firstMatch(value);
  if (match == null) return null;
  final parts = [for (var i = 1; i <= 6; i++) int.parse(match.group(i)!)];
  return DateTime.utc(
    parts[0],
    parts[1],
    parts[2],
    parts[3],
    parts[4],
    parts[5],
  );
}
