import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A small FTP server for tests: passive mode (EPSV and PASV), CWD, MLSD or
/// LIST, SIZE, REST and RETR over an in-memory tree.
class FakeFtpServer {
  FakeFtpServer({
    required this.files,
    this.directories = const {},
    this.username = 'viewer',
    this.password = 'secret',
    this.machineListing = true,
    this.extendedPassive = true,
  });

  /// File contents by absolute path.
  final Map<String, Uint8List> files;

  /// Extra empty folders; folders holding files exist implicitly.
  final Set<String> directories;
  final String username;
  final String password;
  final bool machineListing;
  final bool extendedPassive;

  final commands = <String>[];
  final rests = <int>[];
  var logins = 0;
  var abortedTransfers = 0;
  var completedTransfers = 0;
  final _aborted = StreamController<void>.broadcast();
  late final ServerSocket _server;
  final _sockets = <Socket>{};

  int get port => _server.port;

  /// Fires each time a client closes a data connection mid-file.
  Stream<void> get aborted => _aborted.stream;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((socket) => unawaited(_session(socket)));
  }

  Future<void> close() async {
    await _server.close();
    for (final socket in _sockets) {
      socket.destroy();
    }
    await _aborted.close();
  }

  bool _isDirectory(String path) =>
      path == '/' ||
      directories.contains(path) ||
      files.keys.any((file) => file.startsWith('$path/'));

  List<({String name, bool directory, int size})> _children(String path) {
    final prefix = path == '/' ? '/' : '$path/';
    final children = <String, ({String name, bool directory, int size})>{};
    for (final candidate in [...files.keys, ...directories]) {
      if (!candidate.startsWith(prefix)) continue;
      final rest = candidate.substring(prefix.length);
      if (rest.isEmpty) continue;
      final slash = rest.indexOf('/');
      final name = slash < 0 ? rest : rest.substring(0, slash);
      final directory = slash >= 0 || directories.contains(candidate);
      children[name] = (
        name: name,
        directory: directory,
        size: directory ? 0 : files[candidate]!.length,
      );
    }
    return children.values.toList();
  }

  String _resolve(String cwd, String argument) {
    final raw = argument.startsWith('/') ? argument : '$cwd/$argument';
    final parts = raw.split('/').where((part) => part.isNotEmpty).toList();
    return '/${parts.join('/')}';
  }

  Future<void> _session(Socket control) async {
    _sockets.add(control);
    // The client may close control and data sockets after a bounded read.
    // IOSink.done also reports that disconnect independently of flush/close.
    control.done.ignore();
    var cwd = '/';
    var offset = 0;
    var signedIn = false;
    ServerSocket? passive;
    void reply(String line) => control.write('$line\r\n');

    Future<Socket> accept() async {
      final listener = passive!;
      passive = null;
      final socket = await listener.first;
      await listener.close();
      _sockets.add(socket);
      socket.done.ignore();
      return socket;
    }

    reply('220-Fake FTP');
    reply('220 ready');
    final lines = control
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    try {
      await for (final line in lines) {
        final space = line.indexOf(' ');
        final command = (space < 0 ? line : line.substring(0, space))
            .toUpperCase();
        final argument = space < 0 ? '' : line.substring(space + 1);
        commands.add(command == 'PASS' ? 'PASS ***' : line);
        if (!signedIn && !{'USER', 'PASS', 'QUIT'}.contains(command)) {
          reply('530 Please login');
          continue;
        }
        switch (command) {
          case 'USER':
            reply('331 Password required');
          case 'PASS':
            final user = commands.reversed
                .firstWhere((entry) => entry.startsWith('USER '))
                .substring(5);
            if (user == username && argument == password) {
              signedIn = true;
              logins++;
              reply('230 Logged in');
            } else {
              reply('530 Login incorrect');
            }
          case 'OPTS' || 'TYPE' || 'NOOP':
            reply('200 OK');
          case 'EPSV':
            if (!extendedPassive) {
              reply('500 EPSV not understood');
              continue;
            }
            passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            reply('229 Entering Extended Passive Mode (|||${passive!.port}|)');
          case 'PASV':
            passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            final port = passive!.port;
            // An internal address, as servers behind NAT announce.
            reply(
              '227 Entering Passive Mode (10,0,0,9,${port ~/ 256},${port % 256})',
            );
          case 'CWD':
            final target = _resolve(cwd, argument);
            if (_isDirectory(target)) {
              cwd = target;
              reply('250 OK');
            } else {
              reply('550 No such directory');
            }
          case 'PWD':
            reply('257 "$cwd"');
          case 'MLSD' || 'LIST':
            if (command == 'MLSD' && !machineListing) {
              await passive?.close();
              passive = null;
              reply('500 Unknown command');
              continue;
            }
            final children = _children(cwd);
            if (command == 'LIST' && children.isEmpty) {
              await passive?.close();
              passive = null;
              reply('550 No files found');
              continue;
            }
            reply('150 Here comes the listing');
            final data = await accept();
            for (final child in children) {
              data.write(
                command == 'MLSD'
                    ? 'type=${child.directory ? 'dir' : 'file'};'
                          'size=${child.size};modify=20240102030405; '
                          '${child.name}\r\n'
                    : '${child.directory ? 'd' : '-'}rw-r--r--   1 ftp ftp '
                          '${child.size} Jan 02 2024 ${child.name}\r\n',
              );
            }
            await data.close();
            reply('226 Done');
          case 'SIZE':
            final file = files[_resolve(cwd, argument)];
            reply(file == null ? '550 No such file' : '213 ${file.length}');
          case 'REST':
            offset = int.parse(argument);
            rests.add(offset);
            reply('350 Restarting at $offset');
          case 'RETR':
            final file = files[_resolve(cwd, argument)];
            if (file == null) {
              await passive?.close();
              passive = null;
              reply('550 No such file');
              continue;
            }
            reply('150 Opening BINARY mode data connection');
            final data = await accept();
            final start = offset;
            offset = 0;
            unawaited(_send(data, file, start, reply));
          case 'QUIT':
            reply('221 Bye');
            await control.close();
            return;
          default:
            reply('502 Command not implemented');
        }
      }
    } catch (_) {
      // The client went away.
    } finally {
      await passive?.close();
      control.destroy();
    }
  }

  Future<void> _send(
    Socket data,
    Uint8List file,
    int start,
    void Function(String) reply,
  ) async {
    const chunk = 64 * 1024;
    try {
      for (var at = start; at < file.length; at += chunk) {
        final end = at + chunk < file.length ? at + chunk : file.length;
        data.add(Uint8List.sublistView(file, at, end));
        await data.flush();
      }
      await data.close();
      completedTransfers++;
      try {
        reply('226 Transfer complete');
      } catch (_) {}
    } catch (_) {
      abortedTransfers++;
      if (!_aborted.isClosed) _aborted.add(null);
      data.destroy();
    }
  }
}

Uint8List patternBytes(int length) => Uint8List.fromList([
  for (var i = 0; i < length; i++) (i * 7 + i ~/ 256) % 256,
]);

/// Reads [url] with an optional `Range` header.
Future<({int status, Map<String, String> headers, Uint8List body})> fetch(
  Uri url, {
  String method = 'GET',
  String? range,
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, url);
    if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
    final response = await request.close();
    final builder = BytesBuilder(copy: false);
    await response.forEach(builder.add);
    final headers = <String, String>{};
    response.headers.forEach(
      (name, values) => headers[name] = values.join(','),
    );
    return (
      status: response.statusCode,
      headers: headers,
      body: builder.takeBytes(),
    );
  } finally {
    client.close(force: true);
  }
}
