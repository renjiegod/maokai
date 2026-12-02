import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/storage/alist_client.dart';
import 'package:maokai/storage/ftp_client.dart';
import 'package:maokai/storage/natural_sort.dart';
import 'package:maokai/storage/storage_client.dart';
import 'package:maokai/storage/storage_models.dart';
import 'package:maokai/storage/stream_server.dart';
import 'package:maokai/storage/webdav_client.dart';

import 'storage_fakes.dart';

StorageConnection _connection(
  StorageProtocol protocol,
  int port, {
  String path = '',
  String username = 'viewer',
  bool anonymous = false,
}) => StorageConnection(
  id: 'conn-${protocol.name}',
  name: '家里的 NAS',
  protocol: protocol,
  host: '127.0.0.1',
  port: port,
  path: path,
  username: username,
  anonymous: anonymous,
);

/// Answers prompts from lists and records what was asked.
class _Prompts implements StoragePrompts {
  _Prompts({List<String?> folders = const [], List<String?> codes = const []})
    : _folders = [...folders],
      _codes = [...codes];

  final List<String?> _folders;
  final List<String?> _codes;
  final folders = <({String folder, bool wrong})>[];

  /// Whether each code asked for followed a refused one.
  final codes = <bool>[];

  @override
  Future<String?> folderPassword(String folder, {required bool wrong}) async {
    folders.add((folder: folder, wrong: wrong));
    return _folders.removeAt(0);
  }

  @override
  Future<String?> otpCode({required bool wrong}) async {
    codes.add(wrong);
    return _codes.removeAt(0);
  }
}

void main() {
  group('natural sort', () {
    test('orders numbers by value and ignores case', () {
      final names = ['第10集.mkv', 'ep9.mp4', '第2集.mkv', 'EP10.mp4', 'ep01.mp4']
        ..sort(naturalCompare);
      expect(names, ['ep01.mp4', 'ep9.mp4', 'EP10.mp4', '第2集.mkv', '第10集.mkv']);
      expect(naturalCompare('a2b', 'a10b'), lessThan(0));
      expect(naturalCompare('file', 'file1'), lessThan(0));
      expect(naturalCompare('S01E02', 's01e02'), isNot(0));
    });

    test('puts folders before files', () {
      final sorted = sortStorageEntries([
        const StorageEntry(name: 'b.mkv', path: '/b.mkv', isDirectory: false),
        const StorageEntry(name: 'Season 10', path: '/s10', isDirectory: true),
        const StorageEntry(name: 'a.mkv', path: '/a.mkv', isDirectory: false),
        const StorageEntry(name: 'Season 2', path: '/s2', isDirectory: true),
      ]);
      expect(sorted.map((entry) => entry.name), [
        'Season 2',
        'Season 10',
        'a.mkv',
        'b.mkv',
      ]);
    });
  });

  group('byte ranges', () {
    test('parses the forms players send', () {
      expect(ByteRange.parse(null, 100), isNull);
      expect(ByteRange.parse('bytes=0-', 100), const ByteRange(0, 99));
      expect(ByteRange.parse('bytes=10-19', 100), const ByteRange(10, 19));
      expect(ByteRange.parse('bytes=90-500', 100), const ByteRange(90, 99));
      expect(ByteRange.parse('bytes=-30', 100), const ByteRange(70, 99));
      expect(ByteRange.parse('bytes=5-1', 100), isNull);
      expect(ByteRange.parse('items=1-2', 100), isNull);
      expect(ByteRange.parse('bytes=1-2', null), isNull);
      expect(
        () => ByteRange.parse('bytes=100-', 100),
        throwsA(isA<RangeNotSatisfiable>()),
      );
    });
  });

  group('WebDAV', () {
    test('parses a multistatus listing with encoded names', () {
      const body = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:" xmlns:lp1="DAV:">
  <D:response>
    <D:href>/dav/%E5%89%A7%E9%9B%86/</D:href>
    <D:propstat><D:prop><lp1:resourcetype><D:collection/></lp1:resourcetype></D:prop>
    <D:status>HTTP/1.1 200 OK</D:status></D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/%E5%89%A7%E9%9B%86/Season%201/</D:href>
    <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype>
    <D:getlastmodified>Tue, 02 Jan 2024 03:04:05 GMT</D:getlastmodified></D:prop>
    <D:status>HTTP/1.1 200 OK</D:status></D:propstat>
  </D:response>
  <D:response>
    <D:href>http://nas.local:5005/dav/%E5%89%A7%E9%9B%86/%E7%AC%AC1%E9%9B%86%20%26%20more.mkv</D:href>
    <D:propstat><D:prop><D:resourcetype/><D:getcontentlength>1048576</D:getcontentlength></D:prop>
    <D:status>HTTP/1.1 200 OK</D:status></D:propstat>
    <D:propstat><D:prop><D:getetag/></D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/%E5%89%A7%E9%9B%86/100%.srt</D:href>
    <D:propstat><D:prop><D:getcontentlength>12</D:getcontentlength></D:prop></D:propstat>
  </D:response>
</D:multistatus>''';
      final entries = parseWebDavListing(
        body,
        requestPath: '/dav/%E5%89%A7%E9%9B%86/',
        parent: '/剧集',
      );
      expect(entries.map((entry) => entry.name), [
        'Season 1',
        '第1集 & more.mkv',
        '100%.srt',
      ]);
      expect(entries[0].isDirectory, isTrue);
      expect(entries[0].path, '/剧集/Season 1');
      expect(entries[0].modified, DateTime.utc(2024, 1, 2, 3, 4, 5));
      expect(entries[1].isDirectory, isFalse);
      expect(entries[1].size, 1048576);
      expect(entries[1].path, '/剧集/第1集 & more.mkv');
      expect(entries[2].size, 12);
    });

    test('skips the folder itself when a proxy rewrites its path', () {
      const body = '''<multistatus xmlns="DAV:">
  <response><href>/Movies/</href><propstat><prop><resourcetype><collection/></resourcetype></prop></propstat></response>
  <response><href>/Movies/a.mp4</href><propstat><prop><getcontentlength>5</getcontentlength></prop></propstat></response>
</multistatus>''';
      final entries = parseWebDavListing(
        body,
        requestPath: '/webdav/Movies/',
        parent: '/Movies',
      );
      expect(entries.single.name, 'a.mp4');
      expect(entries.single.path, '/Movies/a.mp4');
    });

    test('lists with PROPFIND and streams with Basic credentials', () async {
      final media = patternBytes(4096);
      final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final cdnAuthorization = <String?>[];
      cdn.listen((request) async {
        cdnAuthorization.add(
          request.headers.value(HttpHeaders.authorizationHeader),
        );
        request.response
          ..statusCode = 206
          ..headers.set('content-range', 'bytes 0-9/4096')
          ..add(media.sublist(0, 10));
        await request.response.close();
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final seen =
          <
            ({
              String method,
              String path,
              String? depth,
              String? auth,
              String? range,
            })
          >[];
      server.listen((request) async {
        seen.add((
          method: request.method,
          path: request.uri.path,
          depth: request.headers.value('depth'),
          auth: request.headers.value(HttpHeaders.authorizationHeader),
          range: request.headers.value(HttpHeaders.rangeHeader),
        ));
        final response = request.response;
        if (request.method == 'PROPFIND') {
          await utf8.decoder.bind(request).join();
          response
            ..statusCode = 207
            ..headers.contentType = ContentType(
              'application',
              'xml',
              charset: 'utf-8',
            )
            ..write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
<d:response><d:href>/dav/Movies/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
<d:response><d:href>/dav/Movies/Big%20Buck.mkv</d:href><d:propstat><d:prop><d:resourcetype/><d:getcontentlength>4096</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
<d:response><d:href>/dav/Movies/redirected.mkv</d:href><d:propstat><d:prop><d:resourcetype/><d:getcontentlength>4096</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
</d:multistatus>''');
        } else if (request.uri.path.endsWith('redirected.mkv')) {
          response
            ..statusCode = 302
            ..headers.set('location', 'http://127.0.0.1:${cdn.port}/file');
        } else {
          final range = ByteRange.parse(
            request.headers.value(HttpHeaders.rangeHeader),
            media.length,
          )!;
          response
            ..statusCode = 206
            ..headers.set(
              'content-range',
              'bytes ${range.start}-${range.end}/${media.length}',
            )
            ..add(media.sublist(range.start, range.end + 1));
        }
        await response.close();
      });
      final client = WebDavClient(
        _connection(StorageProtocol.webdav, server.port, path: '/dav'),
        password: 'p@ss:word',
      );
      addTearDown(() async {
        await client.close();
        await server.close(force: true);
        await cdn.close(force: true);
      });

      final entries = await client.list('/Movies');
      expect(entries.map((entry) => entry.name), [
        'Big Buck.mkv',
        'redirected.mkv',
      ]);
      expect(seen.first.method, 'PROPFIND');
      expect(seen.first.path, '/dav/Movies/');
      expect(seen.first.depth, '1');
      final basic = 'Basic ${base64Encode(utf8.encode('viewer:p@ss:word'))}';
      expect(seen.first.auth, basic);

      final published = await client.stream(entries.first);
      expect(published.url.host, '127.0.0.1');
      final part = await fetch(published.url, range: 'bytes=100-199');
      expect(part.status, 206);
      expect(part.headers['content-range'], 'bytes 100-199/4096');
      expect(part.body, media.sublist(100, 200));
      expect(seen.last.path, '/dav/Movies/Big%20Buck.mkv');
      expect(seen.last.auth, basic);
      expect(seen.last.range, 'bytes=100-199');

      final moved = await client.stream(entries.last);
      final head = await fetch(moved.url, range: 'bytes=0-9');
      expect(head.body, media.sublist(0, 10));
      expect(seen.last.auth, basic);
      expect(cdnAuthorization, [
        null,
      ], reason: 'no credentials for other hosts');
    });
  });

  group('AList', () {
    late HttpServer server;
    late List<({String path, String? auth, Map<String, dynamic> body})> calls;
    late int logins;
    late bool expireOnce;
    late bool lockedOut;
    final media = patternBytes(2048);

    setUp(() async {
      calls = [];
      logins = 0;
      expireOnce = false;
      lockedOut = false;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final response = request.response;
        final auth = request.headers.value(HttpHeaders.authorizationHeader);
        if (request.uri.path.startsWith('/d/')) {
          calls.add((path: request.uri.toString(), auth: auth, body: const {}));
          final range = ByteRange.parse(
            request.headers.value(HttpHeaders.rangeHeader),
            media.length,
          )!;
          response
            ..statusCode = 206
            ..headers.set(
              'content-range',
              'bytes ${range.start}-${range.end}/2048',
            )
            ..add(media.sublist(range.start, range.end + 1));
          await response.close();
          return;
        }
        final body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, dynamic>;
        calls.add((path: request.uri.path, auth: auth, body: body));
        Object reply;
        if (request.uri.path == '/api/auth/login') {
          if (lockedOut) {
            reply = {
              'code': 429,
              'message':
                  'Too many unsuccessful sign-in attempts have been made '
                  'using an incorrect username or password, Try again later.',
            };
          } else if (body['password'] != 'secret') {
            reply = {
              'code': 400,
              'message': 'username or password is incorrect',
            };
          } else if (body['username'] == 'otp-viewer' &&
              body['otp_code'] != '123456') {
            // AList answers a missing and a wrong code alike.
            reply = {'code': 402, 'message': 'Invalid 2FA code'};
          } else {
            reply = {
              'code': 200,
              'message': 'success',
              'data': {'token': 'token-${++logins}'},
            };
          }
        } else if (auth != 'token-$logins' && auth != null) {
          reply = {'code': 401, 'message': 'token is invalidated'};
        } else if (expireOnce) {
          expireOnce = false;
          reply = {'code': 401, 'message': 'token is expired'};
        } else if ('${body['path']}'.startsWith('/加密')) {
          // A folder whose password also covers its subfolders.
          if (body['password'] != 'open-sesame') {
            reply = {
              'code': 403,
              'message': 'password is incorrect or you have no permission',
              'data': null,
            };
          } else if (request.uri.path == '/api/fs/list') {
            reply = {
              'code': 200,
              'data': {
                'total': 2,
                'content': [
                  {'name': '子目录', 'is_dir': true, 'size': 0, 'sign': ''},
                  {
                    'name': 'secret.mkv',
                    'is_dir': false,
                    'size': 2048,
                    'sign': 'locked-sign',
                  },
                ],
              },
            };
          } else {
            reply = {
              'code': 200,
              'data': {
                'name': 'secret.mkv',
                'size': 2048,
                'is_dir': false,
                'sign': 'fresh-locked-sign',
              },
            };
          }
        } else if (request.uri.path == '/api/fs/list') {
          final page = body['page'] as int;
          final perPage = body['per_page'] as int;
          const total = 750;
          final first = (page - 1) * perPage;
          final count = (total - first).clamp(0, perPage);
          reply = {
            'code': 200,
            'data': {
              'total': total,
              'content': [
                for (var i = first; i < first + count; i++)
                  {
                    'name': i == 0 ? '子目录' : 'clip $i.mp4',
                    'is_dir': i == 0,
                    'size': i == 0 ? 0 : 2048,
                    'modified': '2024-05-01T10:00:00+08:00',
                    'sign': i == 0 ? '' : 'list-sign-$i',
                  },
              ],
            },
          };
        } else if (request.uri.path == '/api/fs/get') {
          reply = {
            'code': 200,
            'data': {
              'name': 'clip 1.mp4',
              'size': 2048,
              'is_dir': false,
              'sign': 'fresh-sign',
              'raw_url': 'http://cdn.invalid/clip',
            },
          };
        } else {
          reply = {'code': 404, 'message': 'not found'};
        }
        response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(reply));
        await response.close();
      });
    });

    tearDown(() => server.close(force: true));

    test(
      'signs in once, pages through big folders and signs in again on 401',
      () async {
        final client = AListClient(
          _connection(StorageProtocol.alist, server.port),
          password: 'secret',
        );
        addTearDown(client.close);

        final entries = await client.list('/影视');
        expect(entries, hasLength(750));
        expect(entries.first.isDirectory, isTrue);
        expect(entries[1].path, '/影视/clip 1.mp4');
        expect(entries[1].sign, 'list-sign-1');
        expect(entries[1].modified, DateTime.utc(2024, 5, 1, 2));
        final lists = calls
            .where((call) => call.path == '/api/fs/list')
            .toList();
        expect(lists.map((call) => call.body['page']), [1, 2]);
        expect(lists.first.body['per_page'], AListClient.pageSize);
        expect(lists.first.body['path'], '/影视');
        expect(lists.every((call) => call.auth == 'token-1'), isTrue);
        expect(calls.first.body, {
          'username': 'viewer',
          'password': 'secret',
          'otp_code': '',
        });

        expireOnce = true;
        await client.list('/');
        expect(logins, 2);
        expect(calls.last.auth, 'token-2');
      },
    );

    test(
      'streams through the signed download route without the token',
      () async {
        final client = AListClient(
          _connection(StorageProtocol.alist, server.port),
          password: 'secret',
        );
        addTearDown(client.close);
        final entries = await client.list('/影视');
        final video = entries[1];
        final subtitle = StorageEntry(
          name: 'clip 1.srt',
          path: '/影视/clip 1.srt',
          isDirectory: false,
          size: 2048,
          sign: 'sub-sign',
        );
        final published = await client.stream(video, subtitles: [subtitle]);
        expect(
          calls.lastWhere((call) => call.path == '/api/fs/get').body['path'],
          '/影视/clip 1.mp4',
        );
        final part = await fetch(published.url, range: 'bytes=10-19');
        expect(part.status, 206);
        expect(part.body, media.sublist(10, 20));
        final download = calls.last;
        expect(Uri.parse(download.path).pathSegments, [
          'd',
          '影视',
          'clip 1.mp4',
        ]);
        expect(Uri.parse(download.path).queryParameters['sign'], 'fresh-sign');
        expect(download.auth, isNull);

        expect(published.subtitles.single.path, startsWith(published.url.path));
        final sub = await fetch(published.subtitles.single);
        expect(sub.status, 200);
        expect(Uri.parse(calls.last.path).queryParameters['sign'], 'sub-sign');
      },
    );

    test('guests list without signing in', () async {
      final client = AListClient(
        _connection(StorageProtocol.alist, server.port, username: ''),
      );
      addTearDown(client.close);
      await client.list('/');
      expect(logins, 0);
      expect(calls.map((call) => call.path), everyElement('/api/fs/list'));
      expect(calls.map((call) => call.auth), everyElement(isNull));
    });

    test(
      'asks for a folder password, saves it and plays signed files inside',
      () async {
        final store = MemoryFolderPasswordStore();
        final prompts = _Prompts(folders: ['open-sesame']);
        final client = AListClient(
          _connection(StorageProtocol.alist, server.port),
          password: 'secret',
          folderPasswords: store,
          prompts: prompts,
        );
        addTearDown(client.close);

        final entries = await client.list('/加密/');
        expect(entries.map((entry) => entry.name), ['子目录', 'secret.mkv']);
        expect(entries.last.sign, 'locked-sign');
        expect(prompts.folders, [(folder: '/加密', wrong: false)]);
        expect(store.passwords, {'/加密': 'open-sesame'});
        expect(
          calls
              .where((call) => call.path == '/api/fs/list')
              .map((call) => call.body['password']),
          ['', 'open-sesame'],
        );

        // The password covers subfolders without asking again.
        await client.list('/加密/子目录');
        expect(prompts.folders, hasLength(1));
        expect(calls.last.body['password'], 'open-sesame');

        final published = await client.stream(entries.last);
        expect(calls.lastWhere((call) => call.path == '/api/fs/get').body, {
          'path': '/加密/secret.mkv',
          'password': 'open-sesame',
        });
        final part = await fetch(published.url, range: 'bytes=0-9');
        expect(part.status, 206);
        expect(part.body, media.sublist(0, 10));
        final download = Uri.parse(calls.last.path);
        expect(download.pathSegments, ['d', '加密', 'secret.mkv']);
        expect(download.queryParameters['sign'], 'fresh-locked-sign');
        expect(calls.last.auth, isNull);

        // A new client reads the saved password instead of asking.
        final again = AListClient(
          _connection(StorageProtocol.alist, server.port),
          password: 'secret',
          folderPasswords: store,
          prompts: _Prompts(),
        );
        addTearDown(again.close);
        expect(await again.list('/加密'), hasLength(2));
      },
    );

    test('forgets a refused saved password and asks until one works', () async {
      final store = MemoryFolderPasswordStore()..passwords['/加密'] = 'old';
      final prompts = _Prompts(folders: ['typo', 'open-sesame']);
      final client = AListClient(
        _connection(StorageProtocol.alist, server.port),
        password: 'secret',
        folderPasswords: store,
        prompts: prompts,
      );
      addTearDown(client.close);

      expect(await client.list('/加密'), hasLength(2));
      expect(prompts.folders, [
        (folder: '/加密', wrong: true),
        (folder: '/加密', wrong: true),
      ]);
      expect(
        calls
            .where((call) => call.path == '/api/fs/list')
            .map((call) => call.body['password']),
        ['old', 'typo', 'open-sesame'],
      );
      expect(store.passwords, {'/加密': 'open-sesame'});
    });

    test('a folder stays locked when nobody answers', () async {
      final store = MemoryFolderPasswordStore();
      final cancelled = AListClient(
        _connection(StorageProtocol.alist, server.port),
        password: 'secret',
        folderPasswords: store,
        prompts: _Prompts(folders: [null]),
      );
      addTearDown(cancelled.close);
      await expectLater(
        cancelled.list('/加密'),
        throwsA(
          isA<StorageFolderLocked>()
              .having((error) => error.folder, 'folder', '/加密')
              .having((error) => error.kind, 'kind', EmbyErrorKind.forbidden),
        ),
      );
      expect(store.passwords, isEmpty);

      final silent = AListClient(
        _connection(StorageProtocol.alist, server.port),
        password: 'secret',
      );
      addTearDown(silent.close);
      await expectLater(
        silent.list('/加密/子目录'),
        throwsA(
          isA<StorageFolderLocked>().having(
            (error) => error.folder,
            'folder',
            '/加密/子目录',
          ),
        ),
      );
    });

    test(
      'signs in with a two-step code, asking again when the token expires',
      () async {
        final store = MemoryFolderPasswordStore();
        final prompts = _Prompts(codes: ['123456', ' 123456 ']);
        final client = AListClient(
          _connection(
            StorageProtocol.alist,
            server.port,
            username: 'otp-viewer',
          ),
          password: 'secret',
          folderPasswords: store,
          prompts: prompts,
        );
        addTearDown(client.close);

        expect(await client.list('/影视'), hasLength(750));
        final logins = calls
            .where((call) => call.path == '/api/auth/login')
            .map((call) => call.body['otp_code']);
        expect(logins, ['', '123456']);
        expect(prompts.codes, [false]);
        expect(calls.last.auth, 'token-1');

        // Renewing the token asks first instead of failing a sign-in.
        expireOnce = true;
        await client.list('/');
        expect(
          calls
              .where((call) => call.path == '/api/auth/login')
              .map((call) => call.body['otp_code']),
          ['', '123456', '123456'],
        );
        expect(prompts.codes, [false, false]);
        expect(calls.last.auth, 'token-2');
        expect(store.passwords, isEmpty, reason: 'codes are never saved');
      },
    );

    test('later clients go on with the kept token and ask for a code only when '
        'AList rejects it', () async {
      final tokens = MemoryTokenStore();
      final connection = _connection(
        StorageProtocol.alist,
        server.port,
        username: 'otp-viewer',
      );
      final first = AListClient(
        connection,
        password: 'secret',
        tokens: tokens,
        prompts: _Prompts(codes: ['123456']),
      );
      await first.list('/');
      await first.close();
      expect(tokens.token, 'token-1');
      Iterable<Object?> logins() => calls
          .where((call) => call.path == '/api/auth/login')
          .map((call) => call.body['otp_code']);
      expect(logins(), ['', '123456']);

      final prompts = _Prompts(codes: ['123456']);
      final second = AListClient(
        connection,
        password: 'secret',
        tokens: tokens,
        prompts: prompts,
      );
      addTearDown(second.close);
      await second.list('/影视');
      expect(logins(), hasLength(2), reason: 'no new sign-in');
      expect(prompts.codes, isEmpty);
      expect(calls.last.auth, 'token-1');

      expireOnce = true;
      await second.list('/');
      expect(prompts.codes, [false]);
      expect(logins(), ['', '123456', '', '123456']);
      expect(tokens.token, 'token-2');
      expect(calls.last.auth, 'token-2');
    });

    test('a rejected kept token is replaced by one sign-in', () async {
      final tokens = MemoryTokenStore()..token = 'stale';
      final client = AListClient(
        _connection(StorageProtocol.alist, server.port),
        password: 'secret',
        tokens: tokens,
      );
      addTearDown(client.close);
      // Both calls send the stale token and share the sign-in that follows.
      await Future.wait([client.list('/'), client.list('/影视')]);
      expect(logins, 1);
      expect(tokens.token, 'token-1');
      final lists = calls.where((call) => call.path == '/api/fs/list');
      expect(lists.take(2).map((call) => call.auth), ['stale', 'stale']);
      expect(lists.skip(2).map((call) => call.auth), everyElement('token-1'));
    });

    test('a guest keeps no token', () async {
      final tokens = MemoryTokenStore();
      final client = AListClient(
        _connection(StorageProtocol.alist, server.port, anonymous: true),
        tokens: tokens,
      );
      addTearDown(client.close);
      await client.list('/');
      expect(calls.map((call) => call.path), everyElement('/api/fs/list'));
      expect(calls.map((call) => call.auth), everyElement(isNull));
      expect(tokens.token, isNull);
    });

    test('a refused two-step code asks again until cancelled', () async {
      final prompts = _Prompts(codes: ['000000', null]);
      final client = AListClient(
        _connection(StorageProtocol.alist, server.port, username: 'otp-viewer'),
        password: 'secret',
        prompts: prompts,
      );
      addTearDown(client.close);
      await expectLater(
        client.list('/'),
        throwsA(
          isA<StorageException>()
              .having((error) => error.kind, 'kind', EmbyErrorKind.unauthorized)
              .having((error) => error.message, 'message', contains('两步验证')),
        ),
      );
      expect(prompts.codes, [false, true]);
      expect(
        calls
            .where((call) => call.path == '/api/auth/login')
            .map((call) => call.body['otp_code']),
        ['', '000000'],
      );

      final silent = AListClient(
        _connection(StorageProtocol.alist, server.port, username: 'otp-viewer'),
        password: 'secret',
      );
      addTearDown(silent.close);
      await expectLater(
        silent.list('/'),
        throwsA(
          isA<StorageException>().having(
            (error) => error.message,
            'message',
            contains('两步验证'),
          ),
        ),
      );
    });

    test('too many failed sign-ins ask to wait', () async {
      lockedOut = true;
      final client = AListClient(
        _connection(StorageProtocol.alist, server.port),
        password: 'secret',
      );
      addTearDown(client.close);
      await expectLater(
        client.list('/'),
        throwsA(
          isA<StorageException>().having(
            (error) => error.message,
            'message',
            'AList 登录失败次数太多，请过几分钟再试。',
          ),
        ),
      );
    });

    test('a wrong password reads as a sign-in failure', () async {
      final client = AListClient(
        _connection(StorageProtocol.alist, server.port),
        password: 'wrong',
      );
      addTearDown(client.close);
      await expectLater(
        client.list('/'),
        throwsA(
          isA<StorageException>().having(
            (error) => error.kind,
            'kind',
            EmbyErrorKind.unauthorized,
          ),
        ),
      );
    });
  });

  group('FTP', () {
    test('parses Unix, Windows and link listings', () {
      final entries = parseFtpList(
        'total 12\r\n'
        'drwxr-xr-x    2 ftp      ftp          4096 Mar 03 12:30 Season 1\r\n'
        '-rw-r--r--    1 1000     1000   1073741824 Dec 31  2023 电影 (2023).mkv\r\n'
        'lrwxrwxrwx    1 ftp      ftp            12 Mar 03 12:30 latest -> Season 1\r\n'
        '-rw-r--r-- 1 owner 734003200 2024-02-03 04:05 dash-format.mp4\r\n'
        '01-15-24  09:30PM       <DIR>          Specials\r\n'
        '01-15-24  09:31AM            123456789 Movie.avi\r\n',
        now: DateTime(2024, 6, 1),
      );
      expect(entries.map((entry) => entry.name), [
        'Season 1',
        '电影 (2023).mkv',
        'latest',
        'dash-format.mp4',
        'Specials',
        'Movie.avi',
      ]);
      expect(entries[0].isDirectory, isTrue);
      expect(entries[0].modified, DateTime(2024, 3, 3, 12, 30));
      expect(entries[1].size, 1073741824);
      expect(entries[1].modified, DateTime(2023, 12, 31));
      expect(entries[2].isDirectory, isTrue);
      expect(entries[3].size, 734003200);
      expect(entries[4].isDirectory, isTrue);
      expect(entries[5].size, 123456789);
      expect(entries[5].modified, DateTime(2024, 1, 15, 9, 31));

      final machine = parseMlsd(
        'type=cdir;modify=20240101000000; .\r\n'
        'type=dir;modify=20240101000000; 动画 片\r\n'
        'Type=file;Size=42;Modify=20240102030405.123; a;b.mkv\r\n',
      );
      expect(machine.map((entry) => entry.name), ['动画 片', 'a;b.mkv']);
      expect(machine.last.size, 42);
      expect(machine.last.modified, DateTime.utc(2024, 1, 2, 3, 4, 5));
    });

    late FakeFtpServer ftp;
    final movie = patternBytes(300000);

    Future<FakeFtpServer> start({
      bool machine = true,
      bool extended = true,
    }) async {
      ftp = FakeFtpServer(
        files: {
          '/share/电影/Big Buck Bunny.mkv': movie,
          '/share/电影/Big Buck Bunny.chs.srt': Uint8List.fromList(
            utf8.encode('1\n00:00:01,000 --> 00:00:02,000\n你好\n'),
          ),
          '/share/huge.mkv': patternBytes(16 * 1024 * 1024),
        },
        directories: {'/share/empty'},
        machineListing: machine,
        extendedPassive: extended,
      );
      await ftp.start();
      addTearDown(ftp.close);
      return ftp;
    }

    test('lists with MLSD below the starting folder', () async {
      await start();
      final client = FtpStorageClient(
        _connection(StorageProtocol.ftp, ftp.port, path: '/share'),
        password: 'secret',
      );
      addTearDown(client.close);
      final root = sortStorageEntries(await client.list('/'));
      expect(root.map((entry) => entry.name), ['empty', '电影', 'huge.mkv']);
      final folder = await client.list('/电影');
      expect(folder.map((entry) => entry.path).toSet(), {
        '/电影/Big Buck Bunny.mkv',
        '/电影/Big Buck Bunny.chs.srt',
      });
      expect(ftp.commands, contains('CWD /share/电影'));
      expect(ftp.commands, contains('MLSD'));
      expect(ftp.logins, 1, reason: 'browsing reuses one connection');
    });

    test('falls back to PASV and LIST', () async {
      await start(machine: false, extended: false);
      final client = FtpStorageClient(
        _connection(StorageProtocol.ftp, ftp.port, path: '/share'),
        password: 'secret',
      );
      addTearDown(client.close);
      final folder = await client.list('/电影');
      final video = folder.firstWhere((entry) => entry.name.endsWith('.mkv'));
      expect(video.size, movie.length);
      expect(await client.list('/empty'), isEmpty);
      expect(ftp.commands, contains('PASV'));
      expect(ftp.commands, contains('LIST'));
    });

    test('rejects a wrong password', () async {
      await start();
      final client = FtpStorageClient(
        _connection(StorageProtocol.ftp, ftp.port),
        password: 'nope',
      );
      addTearDown(client.close);
      await expectLater(
        client.list('/'),
        throwsA(
          isA<StorageException>().having(
            (error) => error.kind,
            'kind',
            EmbyErrorKind.unauthorized,
          ),
        ),
      );
    });

    test('the local proxy turns HTTP ranges into REST and RETR', () async {
      // PASV with an internal address, as servers behind NAT answer.
      await start(extended: false);
      final client = FtpStorageClient(
        _connection(StorageProtocol.ftp, ftp.port, path: '/share'),
        password: 'secret',
      );
      addTearDown(client.close);
      final folder = await client.list('/电影');
      final video = folder.firstWhere((entry) => entry.isVideo);
      final subtitle = folder.firstWhere((entry) => entry.isSubtitle);
      final published = await client.stream(video, subtitles: [subtitle]);
      expect(published.url.host, '127.0.0.1');
      expect(published.url.path, endsWith('/media.mkv'));

      final head = await fetch(published.url, method: 'HEAD');
      expect(head.status, 200);
      expect(head.headers['content-length'], '${movie.length}');
      expect(head.headers['accept-ranges'], 'bytes');
      expect(head.headers['content-type'], 'video/x-matroska');

      final middle = await fetch(published.url, range: 'bytes=1000-1999');
      expect(middle.status, 206);
      expect(
        middle.headers['content-range'],
        'bytes 1000-1999/${movie.length}',
      );
      expect(middle.headers['content-length'], '1000');
      expect(middle.body, movie.sublist(1000, 2000));
      expect(ftp.rests, contains(1000));

      final tail = await fetch(published.url, range: 'bytes=299000-');
      expect(tail.status, 206);
      expect(tail.body, movie.sublist(299000));
      expect(ftp.rests, contains(299000));
      expect(ftp.commands, contains('PASV'));

      final whole = await fetch(published.url);
      expect(whole.status, 200);
      expect(whole.body, movie);

      final beyond = await fetch(published.url, range: 'bytes=300000-');
      expect(beyond.status, 416);
      expect(beyond.headers['content-range'], 'bytes */${movie.length}');

      final sub = await fetch(published.subtitles.single);
      expect(sub.status, 200);
      expect(utf8.decode(sub.body), contains('你好'));
      expect(sub.headers['content-type'], startsWith('application/x-subrip'));

      await client.releaseStreams();
      await expectLater(fetch(published.url), throwsA(isA<SocketException>()));
    });

    test(
      'a player that stops reading closes the FTP data connection',
      () async {
        await start();
        final client = FtpStorageClient(
          _connection(StorageProtocol.ftp, ftp.port, path: '/share'),
          password: 'secret',
        );
        addTearDown(client.close);
        final huge = (await client.list('/'))
            .firstWhere((entry) => entry.name == 'huge.mkv');
        final published = await client.stream(huge);
        final aborted = ftp.aborted.first;

        final http = HttpClient();
        addTearDown(() => http.close(force: true));
        final request = await http.getUrl(published.url);
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=4096-');
        final response = await request.close();
        expect(response.statusCode, 206);
        final first = Completer<int>();
        late StreamSubscription<List<int>> reading;
        reading = response.listen((chunk) {
          if (!first.isCompleted) first.complete(chunk.length);
        });
        expect(await first.future, greaterThan(0));
        await reading.cancel();

        await aborted.timeout(const Duration(seconds: 10));
        expect(ftp.abortedTransfers, 1);
        expect(ftp.rests, contains(4096));
      },
    );

    test('the range source stops at the end of the range', () async {
      await start();
      final source = FtpStreamSource(
        const FtpEndpoint(
          host: '127.0.0.1',
          port: 0,
          username: 'viewer',
          password: 'secret',
        ).copyWithPort(ftp.port),
        '/share/huge.mkv',
        length: 16 * 1024 * 1024,
      );
      final stream = await source.open(100, 199);
      final bytes = await stream.expand((chunk) => chunk).toList();
      expect(bytes, hasLength(100));
      await ftp.aborted.first.timeout(const Duration(seconds: 10));
    });
  });
}

extension on FtpEndpoint {
  FtpEndpoint copyWithPort(int port) => FtpEndpoint(
    host: host,
    port: port,
    username: username,
    password: password,
  );
}
