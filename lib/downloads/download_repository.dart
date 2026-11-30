import 'package:drift/drift.dart';

import '../emby/emby.dart';
import 'download_models.dart';

/// Where downloads and offline progress are saved.
abstract interface class DownloadRepository {
  Future<List<DownloadTask>> downloads();
  Future<void> saveDownload(DownloadTask task);
  Future<void> deleteDownload(DownloadTask task);
  Future<void> deleteAllDownloads();

  Future<List<PendingProgress>> pendingProgress();
  Future<void> savePendingProgress(PendingProgress progress);

  /// Deletes [progress] unless newer progress replaced it meanwhile.
  Future<void> deletePendingProgress(PendingProgress progress);

  Future<String?> setting(String key);
  Future<void> saveSetting(String key, String value);
}

/// Keeps downloads in the app database next to the Emby accounts.
class StoreDownloadRepository implements DownloadRepository {
  StoreDownloadRepository(this._store);

  final EmbyStore _store;

  @override
  Future<List<DownloadTask>> downloads() => _store.withDatabase((db) async {
    final rows = await db
        .customSelect('SELECT * FROM downloads ORDER BY sort_order')
        .get();
    return [for (final row in rows) ?DownloadTask.fromRow(row.data)];
  });

  @override
  Future<void> saveDownload(DownloadTask task) => _store.withDatabase((db) {
    final row = task.toRow();
    return db.customStatement(
      'INSERT OR REPLACE INTO downloads (${row.keys.join(', ')}) '
      'VALUES (${List.filled(row.length, '?').join(', ')})',
      row.values.toList(),
    );
  });

  @override
  Future<void> deleteDownload(DownloadTask task) => _store.withDatabase(
    (db) => db.customStatement(
      'DELETE FROM downloads WHERE account_key = ? AND item_id = ?',
      [task.accountKey, task.itemId],
    ),
  );

  @override
  Future<void> deleteAllDownloads() =>
      _store.withDatabase((db) => db.customStatement('DELETE FROM downloads'));

  @override
  Future<List<PendingProgress>> pendingProgress() =>
      _store.withDatabase((db) async {
        final rows = await db
            .customSelect('SELECT * FROM pending_progress ORDER BY updated_at')
            .get();
        return [
          for (final row in rows)
            PendingProgress(
              accountKey: row.read<String>('account_key'),
              itemId: row.read<String>('item_id'),
              positionTicks: row.read<int>('position_ticks'),
              played: row.read<int>('played') != 0,
              updatedAt: DateTime.fromMillisecondsSinceEpoch(
                row.read<int>('updated_at'),
              ),
            ),
        ];
      });

  @override
  Future<void> savePendingProgress(PendingProgress progress) =>
      _store.withDatabase(
        (db) => db.customStatement(
          '''
          INSERT OR REPLACE INTO pending_progress
            (account_key, item_id, position_ticks, played, updated_at)
          VALUES (?, ?, ?, ?, ?)
        ''',
          [
            progress.accountKey,
            progress.itemId,
            progress.positionTicks,
            progress.played ? 1 : 0,
            progress.updatedAt.millisecondsSinceEpoch,
          ],
        ),
      );

  @override
  Future<void> deletePendingProgress(PendingProgress progress) =>
      _store.withDatabase(
        (db) => db.customStatement(
          '''
          DELETE FROM pending_progress
          WHERE account_key = ? AND item_id = ? AND updated_at = ?
        ''',
          [
            progress.accountKey,
            progress.itemId,
            progress.updatedAt.millisecondsSinceEpoch,
          ],
        ),
      );

  @override
  Future<String?> setting(String key) => _store.withDatabase((db) async {
    final row = await db
        .customSelect(
          'SELECT entry_value FROM app_settings WHERE entry_key = ?',
          variables: [Variable(key)],
        )
        .getSingleOrNull();
    return row?.read<String>('entry_value');
  });

  @override
  Future<void> saveSetting(String key, String value) => _store.withDatabase(
    (db) => db.customStatement(
      '''
      INSERT INTO app_settings (entry_key, entry_value) VALUES (?, ?)
      ON CONFLICT (entry_key) DO UPDATE SET entry_value = excluded.entry_value
    ''',
      [key, value],
    ),
  );
}

/// Keeps rows in memory, for tests.
class MemoryDownloadRepository implements DownloadRepository {
  final rows = <String, Map<String, Object?>>{};
  final progress = <String, PendingProgress>{};
  final settings = <String, String>{};

  @override
  Future<List<DownloadTask>> downloads() async => [
    for (final row
        in rows.values.toList()..sort(
          (a, b) =>
              (a['sort_order']! as int).compareTo(b['sort_order']! as int),
        ))
      ?DownloadTask.fromRow(row),
  ];

  @override
  Future<void> saveDownload(DownloadTask task) async =>
      rows[task.key] = task.toRow();

  @override
  Future<void> deleteDownload(DownloadTask task) async => rows.remove(task.key);

  @override
  Future<void> deleteAllDownloads() async => rows.clear();

  @override
  Future<List<PendingProgress>> pendingProgress() async =>
      progress.values.toList();

  @override
  Future<void> savePendingProgress(PendingProgress value) async =>
      progress[value.key] = value;

  @override
  Future<void> deletePendingProgress(PendingProgress value) async {
    if (progress[value.key]?.updatedAt == value.updatedAt) {
      progress.remove(value.key);
    }
  }

  @override
  Future<String?> setting(String key) async => settings[key];

  @override
  Future<void> saveSetting(String key, String value) async =>
      settings[key] = value;
}
