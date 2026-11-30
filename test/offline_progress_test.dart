import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/downloads/download_manager.dart';
import 'package:maokai/downloads/download_models.dart';
import 'package:maokai/downloads/download_repository.dart';
import 'package:maokai/downloads/offline_playback.dart';
import 'package:maokai/emby/emby.dart';

const _minute = 600000000;

final _account = EmbyAccount(
  serverId: 'server',
  userId: 'user',
  serverName: 'Emby',
  userName: 'Viewer',
  token: 'token',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
  deviceId: 'device',
);

void main() {
  late Directory root;
  late _Transport transport;
  late EmbyApi api;
  late MemoryDownloadRepository repository;
  late DateTime now;
  final t0 = DateTime.utc(2026, 11, 1, 20);

  DownloadManager manager({bool observeLifecycle = false}) {
    final created = DownloadManager(
      api: api,
      repository: repository,
      accountFor: (key) => key == _account.key ? _account : null,
      directory: () async => root,
      clock: () => now,
      observeLifecycle: observeLifecycle,
    );
    addTearDown(created.dispose);
    return created;
  }

  Future<DownloadTask> downloaded(
    int number, {
    int positionTicks = 0,
    DateTime? lastPlayed,
    bool file = true,
  }) async {
    final item = EmbyItem.fromJson({
      'Id': 'episode-$number',
      'Name': '第$number集',
      'Type': 'Episode',
      'SeriesId': 'series',
      'SeriesName': '山海',
      'ParentIndexNumber': 1,
      'IndexNumber': number,
      'RunTimeTicks': 24 * _minute,
      'UserData': {
        'PlaybackPositionTicks': positionTicks,
        'LastPlayedDate': ?lastPlayed?.toIso8601String(),
      },
      'MediaSources': [
        {
          'Id': 'source-$number',
          'Container': 'mkv',
          'MediaStreams': [
            {'Index': 0, 'Type': 'Video', 'Codec': 'hevc'},
            {
              'Index': 2,
              'Type': 'Subtitle',
              'Codec': 'srt',
              'IsExternal': true,
            },
            {'Index': 3, 'Type': 'Subtitle', 'Codec': 'ass'},
          ],
        },
      ],
    });
    final video = File('${root.path}/episode-$number.mkv');
    if (file) video.writeAsBytesSync(const [1, 2, 3]);
    final external = File('${root.path}/episode-$number.2.srt')
      ..writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\n你好\n');
    final embedded = File('${root.path}/episode-$number.3.ass')
      ..writeAsStringSync('[Script Info]\n');
    final task = DownloadTask(
      accountKey: _account.key,
      itemId: item.id,
      itemJson: offlineItemJson(item),
      state: DownloadState.completed,
      sortOrder: number,
      createdAt: t0,
      updatedAt: t0,
      filePath: video.path,
      totalBytes: 3,
      receivedBytes: 3,
      subtitles: [
        DownloadedSubtitle(
          index: 2,
          path: external.path,
          format: 'srt',
          label: '简体中文',
          language: 'chi',
          external: true,
        ),
        DownloadedSubtitle(
          index: 3,
          path: embedded.path,
          format: 'ass',
          label: 'English',
        ),
      ],
    )..updateSource(item.mediaSources.single);
    await repository.saveDownload(task);
    return task;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('maokai-offline-');
    transport = _Transport();
    api = EmbyApi(
      transport: transport,
      diagnostics: DiagnosticLog(
        // Lifecycle tests advance a fake clock. Keep their logs in stdout.
        supportDirectory: () async => throw UnsupportedError('Test log sink'),
      ),
    );
    repository = MemoryDownloadRepository();
    now = t0.add(const Duration(days: 1));
  });

  tearDown(() async {
    api.close();
    await root.delete(recursive: true);
  });

  test(
    'downloaded episodes play from their files, the series as the queue',
    () async {
      await downloaded(2, positionTicks: 5 * _minute, lastPlayed: t0);
      await downloaded(1);
      await downloaded(3, file: false);
      final downloads = manager();
      await downloads.load();
      final playback = OfflinePlayback(downloads, _account);

      final media = (await playback.mediaFor(
        downloads.task(_account.key, 'episode-1')!.item,
      ))!;
      expect(media.url, Uri.file('${root.path}/episode-1.mkv'));
      expect(media.isLocalFile, isTrue);
      expect(media.label, '离线');
      expect(media.source?.id, 'source-1');
      expect(media.source?.streams, hasLength(3));
      final subtitle = media.subtitles.single;
      expect(subtitle.url, Uri.file('${root.path}/episode-1.2.srt'));
      expect(subtitle.index, 2, reason: 'embedded subtitles are in the file');
      expect(subtitle.mimeType, 'application/x-subrip');
      expect(
        await playback.mediaFor(
          const EmbyItem(id: 'episode-9', name: '第9集', type: 'Episode'),
        ),
        isNull,
        reason: 'titles that are not downloaded stream from Emby',
      );
      expect(
        await playback.mediaFor(
          downloads.task(_account.key, 'episode-3')!.item,
        ),
        isNull,
        reason: 'a deleted file streams from Emby instead',
      );

      final second = downloads.task(_account.key, 'episode-2')!;
      var session = await OfflinePlayback.session(downloads, second);
      expect(
        [for (final entry in session.queue) entry.id],
        ['episode-1', 'episode-2'],
      );
      expect(session.item.id, 'episode-2');
      expect(session.start, const Duration(minutes: 5));

      await playback.saveProgress(
        session.item,
        const Duration(minutes: 9),
        finished: false,
      );
      expect(repository.progress.values.single.positionTicks, 9 * _minute);
      session = await OfflinePlayback.session(downloads, second);
      expect(session.start, const Duration(minutes: 9));
      expect(session.item.userData.positionTicks, 9 * _minute);

      await playback.saveProgress(
        session.item,
        const Duration(minutes: 24),
        finished: true,
      );
      session = await OfflinePlayback.session(downloads, second);
      expect(session.start, Duration.zero);
      expect(session.item.userData.played, isTrue);

      // Progress saved on the server later than the offline progress wins.
      await downloads.rememberServerState(
        _account,
        EmbyItem.fromJson({
          'Id': 'episode-2',
          'Name': '第2集',
          'Type': 'Episode',
          'UserData': {
            'PlaybackPositionTicks': 15 * _minute,
            'LastPlayedDate': now
                .add(const Duration(hours: 1))
                .toIso8601String(),
          },
        }),
      );
      session = await OfflinePlayback.session(downloads, second);
      expect(session.start, const Duration(minutes: 15));
    },
  );

  test('offline progress reaches Emby; newer server progress wins', () async {
    await downloaded(1);
    await downloaded(2);
    final downloads = manager();
    await downloads.load();
    transport.userData['episode-1'] = {
      'PlaybackPositionTicks': 0,
      'PlayCount': 2,
      'IsFavorite': true,
      'LastPlayedDate': t0.toIso8601String(),
    };
    final later = now.add(const Duration(days: 2));
    transport.userData['episode-2'] = {
      'PlaybackPositionTicks': 20 * _minute,
      'LastPlayedDate': later.toIso8601String(),
    };

    await downloads.recordProgress(
      _account,
      'episode-1',
      const Duration(minutes: 12),
      finished: false,
    );
    await downloads.recordProgress(
      _account,
      'episode-2',
      const Duration(minutes: 3),
      finished: true,
    );
    await downloads.syncProgress();

    expect(transport.posts.keys, ['episode-1']);
    expect(transport.posts['episode-1'], {
      'PlaybackPositionTicks': 12 * _minute,
      'Played': false,
      'PlayCount': 2,
      'IsFavorite': true,
      'LastPlayedDate': now.toUtc().toIso8601String(),
    });
    expect(repository.progress, isEmpty);
    expect(downloads.pendingProgress(_account.key, 'episode-1'), isNull);
    expect(
      (await OfflinePlayback.session(
        downloads,
        downloads.task(_account.key, 'episode-2')!,
      )).start,
      const Duration(minutes: 20),
      reason: 'the newer server progress is kept for offline playback',
    );
    expect(
      downloads.task(_account.key, 'episode-1')!.item.userData.positionTicks,
      12 * _minute,
    );
  });

  test('offline progress waits until Emby can be reached', () async {
    await downloaded(1);
    final downloads = manager();
    await downloads.load();
    transport
      ..offline = true
      ..userData['episode-1'] = {'PlayCount': 1};
    await downloads.recordProgress(
      _account,
      'episode-1',
      const Duration(minutes: 24),
      finished: true,
    );
    await downloads.syncProgress();
    expect(transport.posts, isEmpty);
    expect(repository.progress.values.single.played, isTrue);

    // The app starts again later with a connection.
    transport.offline = false;
    final restarted = manager();
    await restarted.syncProgress();
    expect(transport.posts['episode-1'], {
      'PlaybackPositionTicks': 0,
      'Played': true,
      'PlayCount': 2,
      'IsFavorite': false,
      'LastPlayedDate': now.toUtc().toIso8601String(),
    });
    expect(repository.progress, isEmpty);
  });

  testWidgets(
    'pending progress retries while the app stays in the foreground',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final downloads = manager(observeLifecycle: true);
      transport.offline = true;
      await downloads.start();
      await downloads.recordProgress(
        _account,
        'episode-1',
        const Duration(minutes: 12),
        finished: false,
      );
      await tester.pump(const Duration(seconds: 30));
      expect(repository.progress.values.single.positionTicks, 12 * _minute);

      transport.offline = false;
      await tester.pump(const Duration(seconds: 30));
      expect(transport.posts['episode-1'], isNotNull);
      expect(repository.progress, isEmpty);
    },
  );

  test('sync does not report a completed item twice after a retry', () async {
    final downloads = manager();
    await downloads.recordProgress(
      _account,
      'episode-1',
      const Duration(minutes: 24),
      finished: true,
    );
    transport.userData['episode-1'] = {
      'PlaybackPositionTicks': 0,
      'Played': true,
      'PlayCount': 2,
      'LastPlayedDate': now.toUtc().toIso8601String(),
    };
    await downloads.syncProgress();
    expect(transport.posts, isEmpty);
    expect(repository.progress, isEmpty);
  });
}

class _Transport implements EmbyTransport {
  final userData = <String, Map<String, Object?>>{};
  final posts = <String, Object?>{};
  bool offline = false;

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    if (offline) {
      throw const EmbyException(EmbyErrorKind.network, '无法连接 Emby。');
    }
    final segments = uri.pathSegments;
    if (method == 'POST' && segments.last == 'UserData') {
      posts[segments[segments.length - 2]] = jsonDecode(utf8.decode(body!));
      return EmbyTransportResponse(
        statusCode: 204,
        headers: const {},
        body: Uint8List(0),
      );
    }
    final id = segments.last;
    if (method == 'GET' && segments[segments.length - 2] == 'Items') {
      return EmbyTransportResponse(
        statusCode: 200,
        headers: const {
          'Content-Type': ['application/json'],
        },
        body: Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'Id': id,
              'Name': id,
              'Type': 'Episode',
              'UserData': userData[id] ?? const {},
            }),
          ),
        ),
      );
    }
    return EmbyTransportResponse(
      statusCode: 404,
      headers: const {},
      body: Uint8List(0),
    );
  }

  @override
  void close() {}
}
