import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/downloads/download_manager.dart';
import 'package:maokai/downloads/download_models.dart';
import 'package:maokai/downloads/download_repository.dart';
import 'package:maokai/downloads/keep_alive.dart';
import 'package:maokai/emby/emby.dart';

void main() {
  late _EmbyServer server;
  late Directory root;
  late EmbyApi api;
  late DiagnosticLog diagnostics;
  late EmbyAccount account;
  late MemoryDownloadRepository repository;
  final managers = <DownloadManager>[];

  DownloadManager manager({
    DownloadKeepAlive? keepAlive,
    Duration retry = const Duration(hours: 1),
  }) {
    final created = DownloadManager(
      api: api,
      repository: repository,
      accountFor: (key) => key == account.key ? account : null,
      directory: () async => root,
      keepAlive: keepAlive,
      retryDelay: (_) => retry,
      observeLifecycle: false,
    );
    managers.add(created);
    return created;
  }

  Future<EmbyItem> movie(String id, int size) async {
    server.media[id] = Uint8List.fromList(
      List.generate(size, (index) => (index * 7 + id.codeUnitAt(0)) % 256),
    );
    return EmbyItem.fromJson(server.item(id));
  }

  setUp(() async {
    server = await _EmbyServer.start();
    root = await Directory.systemTemp.createTemp('maokai-downloads-');
    diagnostics = DiagnosticLog(supportDirectory: () async => root);
    api = EmbyApi(
      transport: DioEmbyTransport(useAndroidBridge: false),
      diagnostics: diagnostics,
    );
    account = EmbyAccount(
      serverId: 'server',
      userId: 'user',
      serverName: 'Emby',
      userName: 'Viewer',
      token: 'token',
      route: EmbyRoute(baseUri: server.base),
      deviceId: 'device',
    );
    repository = MemoryDownloadRepository();
  });

  tearDown(() async {
    for (final created in managers) {
      created.dispose();
    }
    managers.clear();
    api.close();
    await server.close();
    await diagnostics.flush();
    await root.delete(recursive: true);
  });

  test(
    'downloads the original file with its poster and text subtitles',
    () async {
      server.rejectAss = true;
      final downloads = manager();
      final item = await movie('a', 96 * 1024);

      final task = await downloads.enqueue(account, item);
      await _until(() => task.completed);

      expect(task.filePath, endsWith('media.mkv'));
      expect(await File(task.filePath!).readAsBytes(), server.media['a']);
      expect(File('${task.filePath}.part').existsSync(), isFalse);
      expect(File(task.posterPath!).existsSync(), isTrue);
      expect(task.totalBytes, 96 * 1024);
      expect(task.progress, 1);
      expect(
        [
          for (final subtitle in task.subtitles)
            (subtitle.index, subtitle.format, subtitle.external),
        ],
        [(2, 'srt', true), (3, 'srt', false)],
      );
      expect(
        File(task.subtitles.first.path).readAsStringSync(),
        contains('你好'),
      );
      expect(server.paths.where((path) => path.contains('/Subtitles/3/')), [
        contains('Stream.ass'),
        contains('Stream.srt'),
      ], reason: 'ASS is asked first and SRT is the fallback');
      expect(
        server.paths.where((path) => path.contains('/Subtitles/4/')),
        isEmpty,
        reason: 'image subtitles have no text',
      );
      final saved = await repository.downloads();
      expect(saved.single.state, DownloadState.completed);
      expect(saved.single.source?.streams, hasLength(5));
    },
  );

  test(
    'pausing keeps the partial file and resuming asks for the rest',
    () async {
      server
        ..chunkSize = 4 * 1024
        ..chunkDelay = const Duration(milliseconds: 15);
      final downloads = manager();
      final task = await downloads.enqueue(
        account,
        await movie('a', 160 * 1024),
      );
      await _until(() => task.receivedBytes > 24 * 1024);

      await downloads.pause(task);
      expect(task.state, DownloadState.paused);
      expect(task.error, isNull);
      final part = File(
        '${root.path}/${_folder(account.key)}/a/media.mkv.part',
      );
      final kept = part.lengthSync();
      expect(kept, inInclusiveRange(24 * 1024, 160 * 1024 - 1));

      // A server that ignores the range sends the whole file again.
      server.ignoreRange = true;
      await downloads.resume(task);
      await _until(() => task.completed);
      expect(server.ranges.last, 'bytes=$kept-');
      expect(await File(task.filePath!).readAsBytes(), server.media['a']);

      final second = await downloads.enqueue(
        account,
        await movie('b', 96 * 1024),
      );
      await _until(() => second.receivedBytes > 16 * 1024);
      await downloads.pause(second);
      final partial = File(
        '${root.path}/${_folder(account.key)}/b/media.mkv.part',
      ).lengthSync();
      server.ignoreRange = false;
      await downloads.resume(second);
      await _until(() => second.completed);
      expect(server.ranges.last, 'bytes=$partial-');
      expect(await File(second.filePath!).readAsBytes(), server.media['b']);
    },
  );

  test('a lost connection pauses the download until it is retried', () async {
    server
      ..chunkSize = 8 * 1024
      ..dropAfter = 40 * 1024;
    final downloads = manager();
    final task = await downloads.enqueue(account, await movie('a', 128 * 1024));
    await _until(() => task.waitingForNetwork);
    expect(task.state, DownloadState.paused);
    expect(task.error, '网络连接中断，稍后自动重试。');
    expect(task.active, isTrue, reason: 'it keeps the app alive to retry');
    final kept = File('${root.path}/${_folder(account.key)}/a/media.mkv.part')
        .lengthSync();
    expect(kept, greaterThan(0));

    downloads.retryWaiting();
    await _until(() => task.completed);
    expect(server.ranges.last, 'bytes=$kept-');
    expect(await File(task.filePath!).readAsBytes(), server.media['a']);
  });

  test('a lost connection is retried by itself', () async {
    server.dropAfter = 16 * 1024;
    final downloads = manager(retry: const Duration(milliseconds: 20));
    final task = await downloads.enqueue(account, await movie('a', 64 * 1024));
    await _until(() => task.completed);
    expect(server.ranges.where((range) => range != null), hasLength(1));
    expect(await File(task.filePath!).readAsBytes(), server.media['a']);
  });

  test('refused and missing files fail with a clear message', () async {
    final downloads = manager();
    server.downloadStatus = 403;
    final task = await downloads.enqueue(account, await movie('a', 1024));
    await _until(() => task.state == DownloadState.failed);
    expect(task.error, '服务器不允许这个账号下载。');

    server.downloadStatus = 404;
    await downloads.resume(task);
    await _until(
      () => task.state == DownloadState.failed && task.error == '服务器上找不到这个文件。',
    );

    server.downloadStatus = null;
    await downloads.resume(task);
    await _until(() => task.completed);
  });

  test('no more files download at once than the chosen number', () async {
    server
      ..chunkSize = 8 * 1024
      ..chunkDelay = const Duration(milliseconds: 10);
    final keepAlive = _KeepAlive();
    final downloads = manager(keepAlive: keepAlive);
    await downloads.load();
    expect(downloads.concurrency, DownloadManager.defaultConcurrency);
    final items = [
      for (final id in ['a', 'b', 'c', 'd']) await movie(id, 64 * 1024),
    ];
    expect(await downloads.enqueueAll(account, items), 4);
    expect(
      await downloads.enqueueAll(account, items),
      0,
      reason: 'titles already queued are skipped',
    );
    await _until(() => downloads.tasks.every((task) => task.completed));
    expect(server.maxActive, 2);
    expect(keepAlive.counts.first, greaterThan(0));
    expect(keepAlive.counts.last, 0);
    expect(keepAlive.counts.reduce(math.max), 4);

    await downloads.setConcurrency(1);
    expect(repository.settings['download_concurrency'], '1');
    server.maxActive = 0;
    await downloads.enqueueAll(account, [
      await movie('e', 32 * 1024),
      await movie('f', 32 * 1024),
    ]);
    await _until(() => downloads.tasks.every((task) => task.completed));
    expect(server.maxActive, 1);
  });

  test(
    'unfinished downloads continue after a restart; paused ones wait',
    () async {
      server
        ..chunkSize = 4 * 1024
        ..chunkDelay = const Duration(milliseconds: 15);
      final first = manager();
      await first.setConcurrency(1);
      final running = await first.enqueue(account, await movie('a', 96 * 1024));
      final waiting = await first.enqueue(account, await movie('b', 8 * 1024));
      await first.pause(waiting);
      await _until(() => running.receivedBytes > 16 * 1024);
      // The app closes in the middle of the download.
      first.dispose();
      managers.remove(first);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final kept = File('${root.path}/${_folder(account.key)}/a/media.mkv.part')
          .lengthSync();
      expect(kept, greaterThan(0));

      final second = manager();
      await second.load();
      final resumed = second.task(account.key, 'a')!;
      await _until(() => resumed.completed);
      expect(server.ranges.last, 'bytes=$kept-');
      expect(await File(resumed.filePath!).readAsBytes(), server.media['a']);
      expect(second.task(account.key, 'b')!.state, DownloadState.paused);
    },
  );

  test('removing a download deletes its files', () async {
    final downloads = manager();
    final task = await downloads.enqueue(account, await movie('a', 8 * 1024));
    await _until(() => task.completed);
    final folder = File(task.filePath!).parent;
    expect(downloads.usedBytes, 8 * 1024);

    await downloads.remove(task);
    expect(folder.existsSync(), isFalse);
    expect(repository.rows, isEmpty);
    expect(downloads.task(account.key, 'a'), isNull);
    expect(downloads.usedBytes, 0);

    final again = await downloads.enqueue(account, await movie('b', 8 * 1024));
    await _until(() => again.completed);
    await downloads.clearAll();
    expect(root.existsSync(), isFalse);
    expect(downloads.tasks, isEmpty);
    await root.create();
  });
}

String _folder(String accountKey) =>
    embyStorageKey([accountKey]).substring(0, 32);

Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _KeepAlive implements DownloadKeepAlive {
  final counts = <int>[];

  @override
  Future<void> update({required int count, required int percent}) async =>
      counts.add(count);
}

/// A small Emby server: item details, images, subtitles and range downloads.
class _EmbyServer {
  _EmbyServer._(this._server) {
    _server.listen(_handle);
  }

  static Future<_EmbyServer> start() async =>
      _EmbyServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final media = <String, Uint8List>{};
  final paths = <String>[];

  /// The Range header of each download request.
  final ranges = <String?>[];
  int chunkSize = 16 * 1024;
  Duration chunkDelay = Duration.zero;

  /// Ends the next download response early after this many bytes.
  int? dropAfter;
  bool ignoreRange = false;
  bool rejectAss = false;
  int? downloadStatus;
  int _active = 0;
  int maxActive = 0;

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}/emby/');

  Map<String, Object?> item(String id) => {
    'Id': id,
    'Name': '影片 $id',
    'Type': 'Movie',
    'RunTimeTicks': 72000000000,
    'ImageTags': {'Primary': 'poster-$id'},
    'MediaSources': [
      {
        'Id': 'source-$id',
        'Container': 'mkv',
        'Size': media[id]?.length,
        'MediaStreams': [
          {'Index': 0, 'Type': 'Video', 'Codec': 'h264'},
          {'Index': 1, 'Type': 'Audio', 'Codec': 'aac'},
          {
            'Index': 2,
            'Type': 'Subtitle',
            'Codec': 'srt',
            'Language': 'chi',
            'DisplayTitle': '简体中文',
            'IsExternal': true,
          },
          {
            'Index': 3,
            'Type': 'Subtitle',
            'Codec': 'ass',
            'Language': 'eng',
            'DisplayTitle': 'English',
          },
          {'Index': 4, 'Type': 'Subtitle', 'Codec': 'PGSSUB'},
        ],
      },
    ],
  };

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final segments = request.uri.pathSegments;
    paths.add(path);
    final response = request.response;
    try {
      if (path.endsWith('/Download')) {
        await _download(request, segments[2]);
        return;
      }
      if (segments.length == 5 && segments[3] == 'Items') {
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode(item(segments[4])));
      } else if (path.contains('/Images/')) {
        response.headers.contentType = ContentType('image', 'jpeg');
        response.add(const [0xff, 0xd8, 0xff, 0xd9]);
      } else if (path.contains('/Subtitles/')) {
        if (rejectAss && path.endsWith('.ass')) {
          response.statusCode = 500;
        } else {
          response.headers.contentType = ContentType(
            'text',
            'plain',
            charset: 'utf-8',
          );
          response.write('1\n00:00:01,000 --> 00:00:02,000\n你好\n');
        }
      } else {
        response.statusCode = 404;
      }
      await response.close();
    } on Object {
      // The client went away.
    }
  }

  Future<void> _download(HttpRequest request, String id) async {
    final response = request.response;
    final range = request.headers.value('range');
    ranges.add(range);
    if (downloadStatus case final int status) {
      response.statusCode = status;
      await response.close();
      return;
    }
    final bytes = media[id]!;
    var start = 0;
    final match = RegExp(r'bytes=(\d+)-').firstMatch(range ?? '');
    if (match != null && !ignoreRange) {
      start = int.parse(match.group(1)!);
      if (start >= bytes.length) {
        response
          ..statusCode = 416
          ..headers.set('content-range', 'bytes */${bytes.length}');
        await response.close();
        return;
      }
      response
        ..statusCode = 206
        ..headers.set(
          'content-range',
          'bytes $start-${bytes.length - 1}/${bytes.length}',
        );
    }
    response
      ..contentLength = bytes.length - start
      ..headers.contentType = ContentType('video', 'x-matroska');
    maxActive = math.max(maxActive, ++_active);
    try {
      var sent = 0;
      for (var offset = start; offset < bytes.length; offset += chunkSize) {
        final drop = dropAfter;
        if (drop != null && sent >= drop) {
          dropAfter = null;
          // Closing short of Content-Length drops the connection.
          await response.close();
          return;
        }
        final end = math.min(offset + chunkSize, bytes.length);
        response.add(bytes.sublist(offset, end));
        sent += end - offset;
        await response.flush();
        if (chunkDelay > Duration.zero) await Future<void>.delayed(chunkDelay);
      }
      await response.close();
    } on Object {
      // The client paused or the connection was dropped on purpose.
    } finally {
      _active--;
    }
  }

  Future<void> close() => _server.close(force: true);
}
