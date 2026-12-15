import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';

import 'library_fakes.dart';

WatchEntry _entry(int day, int hour, {int episode = 1}) => WatchEntry(
  item: fakeEpisode('e$episode', episode),
  watchedAt: DateTime(2025, 12, day, hour),
  positionTicks: hour * 600000000,
  runtimeTicks: 36000000000,
  finished: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'reopening after a v3 client keeps the existing history table',
    () async {
      final folder = await Directory.systemTemp.createTemp('maokai-reopen-');
      addTearDown(() => folder.delete(recursive: true));
      final file = File('${folder.path}/db.sqlite3');
      final store = EmbyStore(executor: NativeDatabase(file));
      await store.saveAccount(libraryAccount);
      await store.saveWatchEntry(libraryAccount, _entry(12, 1));
      // Drift updates user_version when an older client opens this database.
      // The previous release leaves newer tables untouched.
      await store.withDatabase(
        (db) => db.customStatement('PRAGMA user_version = 3'),
      );
      await store.close();
      final reopened = EmbyStore(executor: NativeDatabase(file));
      addTearDown(reopened.close);
      expect(await reopened.watchDays(libraryAccount), ['2025-12-12']);
    },
  );

  test(
    'one record per day and episode survives a restart and stays private',
    () async {
      final folder = await Directory.systemTemp.createTemp('maokai-history-');
      addTearDown(() => folder.delete(recursive: true));
      final file = File('${folder.path}/maokai.sqlite3');
      final account = libraryAccount;
      final other = EmbyAccount(
        serverId: account.serverId,
        userId: 'other',
        serverName: 'test',
        userName: 'other',
        token: 'other',
        deviceId: 'test',
        route: account.route,
      );
      final before = EmbyStore(executor: NativeDatabase(file));
      await before.saveAccount(account);
      await before.saveAccount(other);
      await before.saveWatchEntry(account, _entry(11, 5));
      await before.saveWatchEntry(account, _entry(11, 6, episode: 2));
      await before.saveWatchEntry(account, _entry(11, 7));
      await before.saveWatchEntry(account, _entry(12, 1));
      await before.saveWatchEntry(other, _entry(14, 9));
      await before.saveResumePoint(account, 'e1', 123);
      await before.close();
      final store = EmbyStore(executor: NativeDatabase(file));
      addTearDown(store.close);
      expect(await store.watchDays(account), ['2025-12-12', '2025-12-11']);
      final entries = await store.watchHistory(
        account,
        from: '2025-12-11',
        through: '2025-12-12',
      );
      expect(entries.map((e) => e.item.id), ['e1', 'e1', 'e2']);
      expect(entries[1].positionTicks, 7 * 600000000);
      expect(entries[1].item.seasonNumber, 1);
      expect(entries[1].item.seriesName, '黑镜');
      await store.removeWatchHistory(account, entry: entries.first);
      expect(await store.watchDays(account), ['2025-12-11']);
      await store.removeWatchHistory(account);
      expect(await store.watchDays(account), isEmpty);
      expect(await store.resumePoint(account, 'e1'), 123);
      expect(await store.watchDays(other), ['2025-12-14']);
      await store.removeAccount(other);
      await store.saveWatchEntry(other, _entry(15, 1));
      expect(await store.watchDays(other), isEmpty);
    },
  );

  test(
    'Emby import uses dated activity once and does not replace local watches',
    () async {
      final store = EmbyStore(executor: NativeDatabase.memory());
      addTearDown(store.close);
      final account = libraryAccount;
      await store.saveAccount(account);
      await store.saveWatchEntry(account, _entry(11, 6));
      EmbyItem movie(String id, DateTime? date) => EmbyItem(
        id: id,
        type: 'Movie',
        name: '电影',
        path: '/private/file.mkv',
        userData: EmbyUserData(played: true, lastPlayedDate: date),
      );
      final date = DateTime(2025, 12, 11, 22);
      final items = [
        movie('e1', date),
        movie('m', date.toUtc()),
        movie('no-date', null),
        movie('future', DateTime(2999)),
        fakeMovie('other', '未观看'),
      ];
      expect(await store.importWatchHistory(account, items), 1);
      expect(await store.importWatchHistory(account, items), 0);
      final entries = await store.watchHistory(
        account,
        from: '2025-12-11',
        through: '2025-12-11',
      );
      expect(entries.length, 2);
      expect(entries.first.watchedAt, date);
      expect(entries.first.imported, isTrue);
      expect(entries.first.finished, isTrue);
      expect(jsonEncode(entries.first.toJson()), isNot(contains('private')));
      expect(entries.last.imported, isFalse);
      expect(entries.last.watchedAt.hour, 6);
    },
  );
}
