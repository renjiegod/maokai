import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/downloads/download_models.dart';
import 'package:maokai/downloads/download_repository.dart';
import 'package:maokai/emby/emby.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a version 1 database gains the download tables and keeps its data',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'emby.token.${embyStorageKey(['home', 'user'])}': 'token',
      });
      final folder = await Directory.systemTemp.createTemp('maokai-store-');
      addTearDown(() => folder.delete(recursive: true));
      final file = File('${folder.path}/maokai.sqlite3');
      final old = _VersionOne(NativeDatabase(file));
      await old.customStatement(
        "INSERT INTO emby_servers (server_id, name) VALUES ('home', '家庭')",
      );
      await old.customStatement('''
      INSERT INTO emby_routes (server_id, route_id, base_url)
      VALUES ('home', 'lan', 'http://192.168.1.25:8096/emby/')
    ''');
      await old.customStatement('''
      INSERT INTO emby_accounts (server_id, user_id, user_name, route_id)
      VALUES ('home', 'user', 'Viewer', 'lan')
    ''');
      await old.customStatement('''
      INSERT INTO emby_resume (server_id, user_id, item_id, position_ticks)
      VALUES ('home', 'user', 'movie', 1234)
    ''');
      await old.close();

      final store = EmbyStore(executor: NativeDatabase(file));
      addTearDown(store.close);
      final account = (await store.accounts()).single;
      expect(account.userName, 'Viewer');
      expect(await store.resumePoint(account, 'movie'), 1234);
      final version = await store.withDatabase(
        (db) => db.customSelect('PRAGMA user_version').getSingle(),
      );
      expect(version.read<int>('user_version'), 4);
      expect(await store.watchDays(account), isEmpty);

      await _roundTrip(StoreDownloadRepository(store), account);
    },
  );

  test('a new database has the download tables', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = EmbyStore(executor: NativeDatabase.memory());
    addTearDown(store.close);
    final account = EmbyAccount(
      serverId: 'home',
      userId: 'user',
      serverName: '家庭',
      userName: 'Viewer',
      token: 'token',
      route: EmbyRoute(baseUri: Uri.parse('http://192.168.1.25:8096/emby/')),
      deviceId: await store.deviceId(),
    );
    await _roundTrip(StoreDownloadRepository(store), account);
  });
}

Future<void> _roundTrip(
  DownloadRepository repository,
  EmbyAccount account,
) async {
  final item = EmbyItem.fromJson({
    'Id': 'episode',
    'Name': '第一集',
    'Type': 'Episode',
    'SeriesId': 'series',
    'SeriesName': '山海',
    'ParentIndexNumber': 2,
    'IndexNumber': 5,
    'UserData': {'PlaybackPositionTicks': 42, 'PlayCount': 3},
    'Chapters': [
      {'StartPositionTicks': 0, 'Name': '片头'},
      {'StartPositionTicks': 900000000, 'Name': '正片'},
    ],
    'MediaSources': [
      {
        'Id': 'source',
        'Container': 'mkv,webm',
        'Size': 2048,
        'MediaStreams': [
          {'Index': 3, 'Type': 'Subtitle', 'Codec': 'ass', 'Language': 'chi'},
        ],
      },
    ],
  });
  final created = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  final task = DownloadTask(
    accountKey: account.key,
    itemId: item.id,
    itemJson: offlineItemJson(item),
    state: DownloadState.paused,
    sortOrder: 4,
    createdAt: created,
    updatedAt: created,
    receivedBytes: 1024,
    totalBytes: 2048,
    error: '网络连接中断，稍后自动重试。',
    subtitles: const [
      DownloadedSubtitle(
        index: 3,
        path: '/downloads/subtitle-3.ass',
        format: 'ass',
        label: '中文',
        language: 'chi',
      ),
    ],
  )..updateSource(item.mediaSources.single);
  await repository.saveDownload(task);
  task
    ..receivedBytes = 2048
    ..state = DownloadState.completed;
  await repository.saveDownload(task);

  final saved = (await repository.downloads()).single;
  expect(saved.state, DownloadState.completed);
  expect(saved.receivedBytes, 2048);
  expect(saved.totalBytes, 2048);
  expect(saved.extension, 'mkv');
  expect(saved.item.seriesName, '山海');
  expect(saved.item.seasonNumber, 2);
  expect(saved.item.episodeNumber, 5);
  expect(saved.item.userData.positionTicks, 42);
  expect(saved.item.mediaSegments.map((chapter) => chapter.name), ['片头', '正片']);
  expect(saved.source?.streams.single.codec, 'ass');
  expect(saved.subtitles.single.mimeType, 'text/x-ssa');
  expect(saved.createdAt, created);

  final progress = PendingProgress(
    accountKey: account.key,
    itemId: item.id,
    positionTicks: 600,
    played: true,
    updatedAt: created,
  );
  await repository.savePendingProgress(progress);
  await repository.deletePendingProgress(
    PendingProgress(
      accountKey: account.key,
      itemId: item.id,
      positionTicks: 1,
      played: false,
      updatedAt: created.subtract(const Duration(seconds: 1)),
    ),
  );
  expect(
    (await repository.pendingProgress()).single.played,
    isTrue,
    reason: 'newer progress is not deleted by an older sync',
  );
  await repository.deletePendingProgress(progress);
  expect(await repository.pendingProgress(), isEmpty);

  await repository.saveSetting('download_concurrency', '3');
  expect(await repository.setting('download_concurrency'), '3');
  await repository.deleteDownload(saved);
  expect(await repository.downloads(), isEmpty);
}

/// The schema as Maokai 0.4.0 created it.
class _VersionOne extends GeneratedDatabase {
  _VersionOne(super.executor);

  @override
  int get schemaVersion => 1;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {
      await customStatement('''
        CREATE TABLE app_settings (
          entry_key TEXT PRIMARY KEY NOT NULL,
          entry_value TEXT NOT NULL
        )
      ''');
      await customStatement('''
        CREATE TABLE emby_servers (
          server_id TEXT PRIMARY KEY NOT NULL,
          name TEXT NOT NULL
        )
      ''');
      await customStatement('''
        CREATE TABLE emby_routes (
          server_id TEXT NOT NULL REFERENCES emby_servers(server_id) ON DELETE CASCADE,
          route_id TEXT NOT NULL,
          base_url TEXT NOT NULL,
          proxy_host TEXT,
          proxy_port INTEGER,
          proxy_user TEXT,
          PRIMARY KEY (server_id, route_id)
        )
      ''');
      await customStatement('''
        CREATE TABLE emby_accounts (
          server_id TEXT NOT NULL REFERENCES emby_servers(server_id) ON DELETE CASCADE,
          user_id TEXT NOT NULL,
          user_name TEXT NOT NULL,
          route_id TEXT NOT NULL,
          PRIMARY KEY (server_id, user_id),
          FOREIGN KEY (server_id, route_id) REFERENCES emby_routes(server_id, route_id)
        )
      ''');
      await customStatement('''
        CREATE TABLE emby_resume (
          server_id TEXT NOT NULL,
          user_id TEXT NOT NULL,
          item_id TEXT NOT NULL,
          position_ticks INTEGER NOT NULL,
          PRIMARY KEY (server_id, user_id, item_id),
          FOREIGN KEY (server_id, user_id)
            REFERENCES emby_accounts(server_id, user_id) ON DELETE CASCADE
        )
      ''');
    },
  );
}
