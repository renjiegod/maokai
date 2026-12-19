import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../security/credential_store.dart';
import 'models.dart';
import 'watch_history.dart';

class EmbyStore {
  EmbyStore({QueryExecutor? executor, FlutterSecureStorage? secureStorage})
    : _database = _EmbyDatabase(executor ?? _openLocalDatabase()),
      _secrets = CredentialStore(secureStorage);

  final _EmbyDatabase _database;
  final CredentialStore _secrets;
  Future<void> _lastOperation = Future.value();

  Future<T> _queued<T>(Future<T> Function() task) {
    final result = _lastOperation.then((_) => task());
    _lastOperation = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<String> deviceId() => _queued(_deviceId);

  Future<String> _deviceId() async {
    final existing = await _setting('device_id');
    if (existing != null) return existing;
    final id = const Uuid().v4();
    await _setSetting('device_id', id);
    return id;
  }

  Future<List<EmbyAccount>> accounts() => _queued(_accounts);

  static const _selectAccounts = '''
      SELECT account.server_id, account.user_id, account.user_name, account.restored,
             account.authenticated_at,
             account.sync_owner,
             server.name AS server_name, route.*
      FROM emby_accounts AS account
      JOIN emby_servers AS server ON server.server_id = account.server_id
      JOIN emby_routes AS route
        ON route.server_id = account.server_id AND route.route_id = account.route_id
  ''';

  Future<List<EmbyAccount>> _accounts({int? syncOwner}) async {
    final records = await _database
        .customSelect(
          '''
      $_selectAccounts
      ${syncOwner == null ? '' : 'WHERE account.sync_owner = ?'}
      ORDER BY server.name COLLATE NOCASE, account.user_name COLLATE NOCASE,
               account.server_id, account.user_id
    ''',
          variables: [if (syncOwner != null) Variable(syncOwner)],
        )
        .get();
    if (records.isEmpty) return [];
    final id = await _deviceId();
    final accounts = <EmbyAccount>[];
    for (final record in records) {
      final account = await _readAccount(record, id);
      if (account != null) accounts.add(account);
    }
    return accounts;
  }

  Future<EmbyAccount?> _readAccount(QueryRow record, String deviceId) async {
    final serverId = record.read<String>('server_id');
    final userId = record.read<String>('user_id');
    final token = await _secrets.read(key: _tokenKey(serverId, userId));
    if (token == null || token.isEmpty) return null;
    return EmbyAccount(
      serverId: serverId,
      userId: userId,
      serverName: record.read<String>('server_name'),
      userName: record.read<String>('user_name'),
      token: token,
      route: await _readRoute(record),
      deviceId: deviceId,
      restored: record.read<int>('restored') != 0,
      authenticatedAt: record.read<int>('authenticated_at'),
    );
  }

  /// Existing local accounts first sync under the Maokai account that owns them.
  Future<List<EmbyAccount>> accountsForSync(int owner) => _queued(() async {
    await _database.customStatement(
      'UPDATE emby_accounts SET sync_owner = ? WHERE sync_owner IS NULL',
      [owner],
    );
    return _accounts(syncOwner: owner);
  });

  Future<EmbyAccount?> activeAccount() => _queued(_activeAccount);

  Future<EmbyAccount?> _activeAccount() async {
    final current = await _setting('active_account');
    final available = await _accounts();
    // The first cloud restore has no explicit selection. Pin it once shown
    // so another restored login earlier in the alphabet can't replace it.
    if (current == null && available.isNotEmpty) {
      await _setSetting('active_account', available.first.key);
    }
    return available.where((account) => account.key == current).firstOrNull ??
        available.firstOrNull;
  }

  Future<void> saveAccount(EmbyAccount account, {int? syncOwner}) => _queued(
    () => _saveAccount(account, [account.route], syncOwner, activate: true),
  );

  Future<void> _saveAccount(
    EmbyAccount account,
    List<EmbyRoute> routes,
    int? syncOwner, {
    required bool activate,
  }) async {
    await _secrets.write(
      key: _tokenKey(account.serverId, account.userId),
      value: account.token,
    );
    for (final route in routes) {
      await _writeProxySecret(account.serverId, route);
    }
    await _database.transaction(() async {
      await _database.customStatement(
        '''
        INSERT INTO emby_servers (server_id, name) VALUES (?, ?)
        ON CONFLICT (server_id) DO UPDATE SET name = excluded.name
      ''',
        [account.serverId, account.serverName],
      );
      for (final route in routes) {
        await _writeRoute(account.serverId, route);
      }
      await _database.customStatement(
        '''
        INSERT INTO emby_accounts
          (server_id, user_id, user_name, route_id, sync_owner, restored, authenticated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (server_id, user_id) DO UPDATE SET
          user_name = excluded.user_name, route_id = excluded.route_id,
          sync_owner = coalesce(excluded.sync_owner, emby_accounts.sync_owner),
          restored = excluded.restored, authenticated_at = excluded.authenticated_at
      ''',
        [
          account.serverId,
          account.userId,
          account.userName,
          account.route.key,
          syncOwner,
          account.restored ? 1 : 0,
          account.authenticatedAt,
        ],
      );
      if (activate) {
        await _database.customStatement(
          'DELETE FROM emby_sync_removals WHERE account_key = ? AND owner = '
          '(SELECT sync_owner FROM emby_accounts WHERE server_id = ? AND user_id = ?)',
          [account.key, account.serverId, account.userId],
        );
        await _setSetting('active_account', account.key);
      }
    });
  }

  Future<Map<String, int>> syncRemovals(int owner) => _queued(() async {
    final rows = await _database
        .customSelect(
          'SELECT account_key, removed_at FROM emby_sync_removals WHERE owner = ?',
          variables: [Variable(owner)],
        )
        .get();
    return {
      for (final row in rows)
        row.read<String>('account_key'): row.read<int>('removed_at'),
    };
  });

  /// Imports an account and routes without switching the active account.
  /// A local sign-in made after the sync snapshot always takes precedence.
  Future<({EmbyAccount account, List<EmbyRoute> routes})?> restoreAccount(
    EmbyAccount incoming,
    List<EmbyRoute> routes, {
    required int owner,
    required int updatedAt,
    required String? expectedToken,
  }) => _queued(() async {
    final record = await _database
        .customSelect(
          '$_selectAccounts WHERE account.server_id = ? AND account.user_id = ?',
          variables: [Variable(incoming.serverId), Variable(incoming.userId)],
        )
        .getSingleOrNull();
    if (record != null && record.readNullable<int>('sync_owner') != owner) {
      return null;
    }
    final existing = record == null
        ? null
        : await _readAccount(record, incoming.deviceId);
    if (existing?.token != expectedToken) return null;
    final removal = await _database
        .customSelect(
          'SELECT removed_at FROM emby_sync_removals WHERE owner = ? AND account_key = ?',
          variables: [Variable(owner), Variable(incoming.key)],
        )
        .getSingleOrNull();
    if (removal != null && removal.read<int>('removed_at') >= updatedAt) {
      return null;
    }
    if (existing == null) {
      await _saveAccount(incoming, routes, owner, activate: false);
      return (account: incoming, routes: routes);
    }
    final saved = await _routes(incoming.serverId);
    final known = {for (final route in saved) route.key};
    final missing = routes.where((route) => known.add(route.key)).toList();
    final refreshToken =
        existing.restored &&
        incoming.authenticatedAt >= existing.authenticatedAt &&
        (existing.token != incoming.token ||
            existing.authenticatedAt != incoming.authenticatedAt);
    if (missing.isEmpty && !refreshToken) return null;
    for (final route in missing) {
      await _writeProxySecret(incoming.serverId, route);
    }
    await _database.transaction(() async {
      for (final route in missing) {
        await _writeRoute(incoming.serverId, route);
      }
    });
    if (refreshToken) {
      await _secrets.write(
        key: _tokenKey(incoming.serverId, incoming.userId),
        value: incoming.token,
      );
      await _database.customStatement(
        'UPDATE emby_accounts SET authenticated_at = ? WHERE server_id = ? AND user_id = ?',
        [incoming.authenticatedAt, incoming.serverId, incoming.userId],
      );
    }
    final account = refreshToken
        ? incoming.withRoute(existing.route)
        : existing;
    return (account: account, routes: [...saved, ...missing]);
  });

  Future<void> setActive(EmbyAccount account) => _setActive(account);

  Future<void> selectSavedRoute(
    EmbyAccount account, {
    required String expectedRoute,
  }) => _setActive(account, expectedRoute: expectedRoute);

  Future<void> _setActive(EmbyAccount account, {String? expectedRoute}) =>
      _queued(() async {
        await _database.transaction(() async {
          if (expectedRoute != null) {
            final current = await _activeAccount();
            if (current?.key != account.key ||
                current?.route.key != expectedRoute) {
              throw const EmbyException(
                EmbyErrorKind.invalidInput,
                '当前账号或线路已变更，请刷新设置后重试。',
              );
            }
          }
          if (!await _accountExists(account) ||
              !await _routeExists(account.serverId, account.route.key)) {
            throw const EmbyException(
              EmbyErrorKind.notFound,
              '找不到这个已保存的账号或连接线路。',
            );
          }
          await _database.customStatement(
            '''
        UPDATE emby_accounts SET route_id = ? WHERE server_id = ? AND user_id = ?
      ''',
            [account.route.key, account.serverId, account.userId],
          );
          await _setSetting('active_account', account.key);
        });
      });

  Future<bool> uhdAutoRoute(EmbyAccount account) =>
      _queued(() async => await _setting('uhd.auto.${account.key}') == '1');

  Future<void> setUhdAutoRoute(EmbyAccount account, bool enabled) => _queued(
    () => _setSetting('uhd.auto.${account.key}', enabled ? '1' : '0'),
  );

  // Separate, device-local Stream sessions are never exported with Emby.
  Future<String?> uhdToken(EmbyAccount account) =>
      _queued(() => _secrets.read(key: 'uhd.stream.${account.key}'));

  Future<void> setUhdToken(EmbyAccount account, String? token) =>
      _queued(() async {
        final key = 'uhd.stream.${account.key}';
        if (token == null) return _secrets.delete(key: key);
        if (!await _accountExists(account)) {
          throw const EmbyException(EmbyErrorKind.notFound, '找不到已保存的 Emby 账号。');
        }
        await _secrets.write(key: key, value: token);
      });

  Future<void> removeAccount(EmbyAccount account) => _queued(() async {
    final unusedRouteIds = <String>[];
    await _database.transaction(() async {
      await _database.customStatement(
        '''
        INSERT INTO emby_sync_removals (owner, account_key, removed_at)
        SELECT sync_owner, ?, ? FROM emby_accounts
        WHERE server_id = ? AND user_id = ? AND sync_owner IS NOT NULL
        ON CONFLICT (owner, account_key) DO UPDATE SET removed_at = excluded.removed_at
        ''',
        [
          account.key,
          DateTime.now().millisecondsSinceEpoch,
          account.serverId,
          account.userId,
        ],
      );
      await _database.customStatement(
        'DELETE FROM emby_accounts WHERE server_id = ? AND user_id = ?',
        [account.serverId, account.userId],
      );
      await _database.customStatement(
        'DELETE FROM app_settings WHERE entry_key = ?',
        ['uhd.auto.${account.key}'],
      );
      if (await _setting('active_account') == account.key) {
        await _database.customStatement(
          'DELETE FROM app_settings WHERE entry_key = ?',
          ['active_account'],
        );
      }
      final another = await _database
          .customSelect(
            'SELECT 1 FROM emby_accounts WHERE server_id = ? LIMIT 1',
            variables: [Variable(account.serverId)],
          )
          .getSingleOrNull();
      if (another == null) {
        final routes = await _routeRows(account.serverId);
        unusedRouteIds.addAll(
          routes.map((row) => row.read<String>('route_id')),
        );
        await _database.customStatement(
          'DELETE FROM emby_servers WHERE server_id = ?',
          [account.serverId],
        );
      }
    });
    await _secrets.delete(key: _tokenKey(account.serverId, account.userId));
    await _secrets.delete(key: 'uhd.stream.${account.key}');
    for (final id in unusedRouteIds) {
      await _secrets.delete(key: _proxyKey(account.serverId, id));
    }
  });

  Future<List<EmbyRoute>> routes(EmbyAccount account) =>
      _queued(() => _routes(account.serverId));

  Future<List<EmbyRoute>> _routes(String serverId) async {
    final rows = await _routeRows(serverId);
    return Future.wait(rows.map(_readRoute));
  }

  Future<void> saveRoute(EmbyAccount account, EmbyServer server) =>
      _queued(() async {
        if (account.serverId != server.id) {
          throw const EmbyException(
            EmbyErrorKind.wrongServer,
            '新线路指向另一台 Emby，请将它作为新服务器登录。',
          );
        }
        if (!await _accountExists(account)) {
          throw const EmbyException(EmbyErrorKind.notFound, '找不到已保存的 Emby 账号。');
        }
        await _writeProxySecret(server.id, server.route);
        await _writeRoute(server.id, server.route);
      });

  Future<void> removeRoute(EmbyAccount account, EmbyRoute route) =>
      _queued(() async {
        await _database.transaction(() async {
          if (!await _routeExists(account.serverId, route.key)) return;
          final fallback = await _database
              .customSelect(
                '''
            SELECT route_id FROM emby_routes
            WHERE server_id = ? AND route_id <> ?
            ORDER BY proxy_host IS NOT NULL, route_id LIMIT 1
          ''',
                variables: [Variable(account.serverId), Variable(route.key)],
              )
              .getSingleOrNull();
          if (fallback == null) {
            throw const EmbyException(
              EmbyErrorKind.invalidAddress,
              '这个服务器至少需要保留一条连接线路。',
            );
          }
          await _database.customStatement(
            '''
            UPDATE emby_accounts SET route_id = ? WHERE server_id = ? AND route_id = ?
          ''',
            [fallback.read<String>('route_id'), account.serverId, route.key],
          );
          await _database.customStatement(
            'DELETE FROM emby_routes WHERE server_id = ? AND route_id = ?',
            [account.serverId, route.key],
          );
        });
        await _secrets.delete(key: _proxyKey(account.serverId, route.key));
      });

  Future<void> saveWatchEntry(EmbyAccount account, WatchEntry entry) =>
      _queued(() => _writeWatchEntry(account, entry));

  Future<void> _writeWatchEntry(EmbyAccount account, WatchEntry entry) =>
      _database.customStatement(
        '''
        INSERT INTO watch_history (server_id, user_id, day, item_id, watched_at, snapshot)
        SELECT server_id, user_id, ?, ?, ?, ? FROM emby_accounts
        WHERE server_id = ? AND user_id = ?
        ON CONFLICT (server_id, user_id, day, item_id)
        ${entry.imported ? 'DO NOTHING' : 'DO UPDATE SET watched_at = excluded.watched_at, snapshot = excluded.snapshot'}
      ''',
        [
          entry.day,
          entry.item.id,
          entry.watchedAt.toLocal().toIso8601String(),
          jsonEncode(entry.toJson()),
          account.serverId,
          account.userId,
        ],
      );

  Future<int> importWatchHistory(EmbyAccount account, List<EmbyItem> items) =>
      _queued(
        () => _database.transaction(() async {
          var added = 0;
          for (final entry in serverWatchEntries(items, DateTime.now())) {
            await _writeWatchEntry(account, entry);
            added +=
                (await _database
                        .customSelect('SELECT changes() AS n')
                        .getSingle())
                    .read<int>('n');
          }
          return added;
        }),
      );

  /// The calendar index stays small even for years of playback.
  Future<List<String>> watchDays(EmbyAccount account) => _queued(() async {
    final days = await _database
        .customSelect(
          '''
      SELECT DISTINCT day FROM watch_history
      WHERE server_id = ? AND user_id = ? ORDER BY day DESC
    ''',
          variables: [Variable(account.serverId), Variable(account.userId)],
        )
        .get();
    return [for (final row in days) row.read<String>('day')];
  });

  Future<List<WatchEntry>> watchHistory(
    EmbyAccount account, {
    required String from,
    required String through,
  }) => _queued(() async {
    final rows = await _database
        .customSelect(
          '''
      SELECT watched_at, snapshot FROM watch_history
      WHERE server_id = ? AND user_id = ? AND day BETWEEN ? AND ?
      ORDER BY day DESC, watched_at DESC, item_id
    ''',
          variables: [
            Variable(account.serverId),
            Variable(account.userId),
            Variable(from),
            Variable(through),
          ],
        )
        .get();
    return [
      for (final row in rows)
        WatchEntry.fromJson(
          DateTime.parse(row.read<String>('watched_at')),
          jsonDecode(row.read<String>('snapshot')) as Map<String, dynamic>,
        ),
    ];
  });

  Future<void> removeWatchHistory(EmbyAccount account, {WatchEntry? entry}) =>
      _queued(
        () => _database.customStatement(
          'DELETE FROM watch_history WHERE server_id = ? AND user_id = ?'
          "${entry == null ? '' : ' AND day = ? AND item_id = ?'}",
          [
            account.serverId,
            account.userId,
            if (entry != null) ...[entry.day, entry.item.id],
          ],
        ),
      );

  Future<int?> resumePoint(EmbyAccount account, String itemId) =>
      _queued(() async {
        final row = await _database
            .customSelect(
              'SELECT position_ticks FROM emby_resume WHERE server_id = ? AND user_id = ? AND item_id = ?',
              variables: [
                Variable(account.serverId),
                Variable(account.userId),
                Variable(itemId),
              ],
            )
            .getSingleOrNull();
        return row?.read<int>('position_ticks');
      });

  Future<void> saveResumePoint(
    EmbyAccount account,
    String itemId,
    int positionTicks,
  ) => _queued(() async {
    if (positionTicks <= 0) {
      await _database.customStatement(
        'DELETE FROM emby_resume WHERE server_id = ? AND user_id = ? AND item_id = ?',
        [account.serverId, account.userId, itemId],
      );
      return;
    }
    await _database.customStatement(
      '''
      INSERT INTO emby_resume (server_id, user_id, item_id, position_ticks)
      SELECT server_id, user_id, ?, ? FROM emby_accounts
      WHERE server_id = ? AND user_id = ?
      ON CONFLICT (server_id, user_id, item_id)
      DO UPDATE SET position_ticks = excluded.position_ticks
    ''',
      [itemId, positionTicks, account.serverId, account.userId],
    );
  });

  Future<String?> _setting(String key) async {
    final row = await _database
        .customSelect(
          'SELECT entry_value FROM app_settings WHERE entry_key = ?',
          variables: [Variable(key)],
        )
        .getSingleOrNull();
    return row?.read<String>('entry_value');
  }

  Future<void> _setSetting(String key, String value) =>
      _database.customStatement(
        '''
    INSERT INTO app_settings (entry_key, entry_value) VALUES (?, ?)
    ON CONFLICT (entry_key) DO UPDATE SET entry_value = excluded.entry_value
  ''',
        [key, value],
      );

  Future<bool> _accountExists(EmbyAccount account) async {
    final row = await _database
        .customSelect(
          'SELECT 1 FROM emby_accounts WHERE server_id = ? AND user_id = ?',
          variables: [Variable(account.serverId), Variable(account.userId)],
        )
        .getSingleOrNull();
    return row != null;
  }

  Future<bool> _routeExists(String serverId, String routeKey) async {
    final row = await _database
        .customSelect(
          'SELECT 1 FROM emby_routes WHERE server_id = ? AND route_id = ?',
          variables: [Variable(serverId), Variable(routeKey)],
        )
        .getSingleOrNull();
    return row != null;
  }

  Future<List<QueryRow>> _routeRows(String serverId) => _database
      .customSelect(
        '''
        SELECT * FROM emby_routes WHERE server_id = ?
        ORDER BY proxy_host IS NOT NULL, base_url, route_id
      ''',
        variables: [Variable(serverId)],
      )
      .get();

  Future<EmbyRoute> _readRoute(QueryRow row) async {
    final host = row.readNullable<String>('proxy_host');
    final port = row.readNullable<int>('proxy_port');
    final baseUri = Uri.parse(row.read<String>('base_url'));
    if (host == null || port == null) return EmbyRoute(baseUri: baseUri);
    final password = await _secrets.read(
      key: _proxyKey(
        row.read<String>('server_id'),
        row.read<String>('route_id'),
      ),
    );
    return EmbyRoute(
      baseUri: baseUri,
      proxy: EmbyProxy(
        host: host,
        port: port,
        username: row.readNullable<String>('proxy_user'),
        password: password,
      ),
    );
  }

  Future<void> _writeRoute(String serverId, EmbyRoute route) =>
      _database.customStatement(
        '''
        INSERT INTO emby_routes (server_id, route_id, base_url, proxy_host, proxy_port, proxy_user)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT (server_id, route_id) DO NOTHING
      ''',
        [
          serverId,
          route.key,
          route.baseUri.toString(),
          route.proxy?.host,
          route.proxy?.port,
          route.proxy?.username,
        ],
      );

  Future<void> _writeProxySecret(String serverId, EmbyRoute route) async {
    if (route.proxy == null) return;
    final key = _proxyKey(serverId, route.key);
    final password = route.proxy?.password;
    if (password == null || password.isEmpty) {
      await _secrets.delete(key: key);
    } else {
      await _secrets.write(key: key, value: password);
    }
  }

  static String _tokenKey(String serverId, String userId) =>
      'emby.token.${embyStorageKey([serverId, userId])}';

  static String _proxyKey(String serverId, String routeId) =>
      'emby.proxy.${embyStorageKey([serverId, routeId])}';

  /// Runs [action] in this store's operation queue with direct access to the
  /// database, for features that keep their own tables, such as downloads.
  Future<T> withDatabase<T>(
    Future<T> Function(DatabaseConnectionUser database) action,
  ) => _queued(() => action(_database));

  Future<void> close() => _queued(_database.close);
}

QueryExecutor _openLocalDatabase() => LazyDatabase(() async {
  final folder = await getApplicationSupportDirectory();
  await folder.create(recursive: true);
  return NativeDatabase.createInBackground(
    File(p.join(folder.path, 'maokai.sqlite3')),
  );
});

class _EmbyDatabase extends GeneratedDatabase {
  _EmbyDatabase(super.executor);

  @override
  int get schemaVersion => 4;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    beforeOpen: (_) => customStatement('PRAGMA foreign_keys = ON'),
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
          sync_owner INTEGER,
          restored INTEGER NOT NULL DEFAULT 0,
          authenticated_at INTEGER NOT NULL DEFAULT 0,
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
      await _createDownloadTables();
      await _createAccountSyncTable();
      await _createWatchHistory();
    },
    onUpgrade: (_, from, _) async {
      if (from < 2) await _createDownloadTables();
      if (from < 3) {
        await customStatement(
          'ALTER TABLE emby_accounts ADD COLUMN sync_owner INTEGER',
        );
        await customStatement(
          'ALTER TABLE emby_accounts ADD COLUMN restored INTEGER NOT NULL DEFAULT 0',
        );
        await customStatement(
          'ALTER TABLE emby_accounts ADD COLUMN authenticated_at INTEGER NOT NULL DEFAULT 0',
        );
        await _createAccountSyncTable();
      }
      if (from < 4) await _createWatchHistory();
    },
  );

  Future<void> _createWatchHistory() => customStatement('''
    CREATE TABLE IF NOT EXISTS watch_history (
      server_id TEXT NOT NULL,
      user_id TEXT NOT NULL,
      day TEXT NOT NULL,
      item_id TEXT NOT NULL,
      watched_at TEXT NOT NULL,
      snapshot TEXT NOT NULL,
      PRIMARY KEY (server_id, user_id, day, item_id),
      FOREIGN KEY (server_id, user_id)
        REFERENCES emby_accounts(server_id, user_id) ON DELETE CASCADE
    )
  ''');

  Future<void> _createAccountSyncTable() => customStatement('''
    CREATE TABLE emby_sync_removals (
      owner INTEGER NOT NULL,
      account_key TEXT NOT NULL,
      removed_at INTEGER NOT NULL,
      PRIMARY KEY (owner, account_key)
    )
  ''');

  /// Version 2: downloaded titles and progress watched offline.
  Future<void> _createDownloadTables() async {
    // Downloads outlive the sign-in that made them, so the files can still be
    // listed and deleted; they are keyed by EmbyAccount.key.
    await customStatement('''
      CREATE TABLE downloads (
        account_key TEXT NOT NULL,
        item_id TEXT NOT NULL,
        item_type TEXT NOT NULL,
        title TEXT NOT NULL,
        series_id TEXT,
        series_name TEXT,
        season_number INTEGER,
        episode_number INTEGER,
        media_source_id TEXT,
        container TEXT,
        total_bytes INTEGER,
        received_bytes INTEGER NOT NULL DEFAULT 0,
        state TEXT NOT NULL,
        error TEXT,
        file_path TEXT,
        poster_path TEXT,
        thumb_path TEXT,
        subtitles_json TEXT NOT NULL DEFAULT '[]',
        item_json TEXT NOT NULL,
        source_json TEXT,
        listed INTEGER NOT NULL DEFAULT 1,
        sort_order INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (account_key, item_id)
      )
    ''');
    await customStatement('''
      CREATE TABLE pending_progress (
        account_key TEXT NOT NULL,
        item_id TEXT NOT NULL,
        position_ticks INTEGER NOT NULL,
        played INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (account_key, item_id)
      )
    ''');
  }
}
