import 'dart:async';
import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../security/credential_store.dart';
import '../ui/client_preferences.dart';
import 'storage_client.dart';
import 'storage_models.dart';

/// Where connection passwords are kept, replaceable in tests.
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureSecretStore implements SecretStore {
  const SecureSecretStore();

  static const _storage = CredentialStore();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class MemorySecretStore implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

typedef _StorageCredentials = ({String username, String? password});

/// Saved network shares: names, addresses and order in the preferences, and
/// usernames, passwords, folder passwords and sign-in tokens in secure
/// storage.
class StorageRepository {
  StorageRepository({PreferenceStore? preferences, SecretStore? secrets})
    : _preferences = preferences ?? SharedPreferenceStore(),
      _secrets = secrets ?? const SecureSecretStore();

  static const preferenceKey = 'network_storage.connections';

  final PreferenceStore _preferences;
  final SecretStore _secrets;
  Future<void> _queue = Future.value();

  static String passwordKey(String id) => 'network_storage.password.$id';
  static String _credentialsKey(String id) => 'network_storage.credentials.$id';
  static String _folderPasswordsKey(String id) =>
      'network_storage.folder_passwords.$id';
  static String _tokenKey(String id) => 'network_storage.token.$id';

  static String newId() => const Uuid().v4();

  /// Pinned connections first, each group in the order the user chose.
  Future<List<StorageConnection>> connections() => _serial(() async {
    final stored = _displayOrder(await _stored());
    return Future.wait(
      stored.map((entry) async {
        final credentials = await _readCredentials(entry.id);
        return entry.copyWith(username: credentials?.username ?? '');
      }),
    );
  });

  Future<String?> password(String id) async {
    final credentials = await _readCredentials(id);
    return credentials == null
        ? _secrets.read(passwordKey(id))
        : credentials.password;
  }

  Future<_StorageCredentials?> _readCredentials(String id) async {
    final raw = await _secrets.read(_credentialsKey(id));
    if (raw == null) return null;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    return (
      username: decoded['username'] as String,
      password: decoded['password'] as String?,
    );
  }

  Future<void> _writeCredentials(String id, _StorageCredentials credentials) =>
      _secrets.write(
        _credentialsKey(id),
        jsonEncode({
          'username': credentials.username,
          'password': credentials.password,
        }),
      );

  /// Adds or updates [connection]. An empty [password] removes the stored
  /// one; null keeps it. [token] is a sign-in token issued for these very
  /// values, e.g. by a connection test. Without one, the kept token stays
  /// only while the address, account and password stay the same.
  Future<void> save(
    StorageConnection connection, {
    String? password,
    String? token,
  }) => _serial(() async {
    final stored = await _stored();
    final index = stored.indexWhere((entry) => entry.id == connection.id);
    StorageConnection? old;
    var moved = false;
    if (index < 0) {
      stored.add(connection);
    } else {
      old = stored[index];
      moved =
          old.protocol != connection.protocol ||
          old.host != connection.host ||
          old.port != connection.port ||
          old.https != connection.https ||
          normalizeStoragePath(old.path) !=
              normalizeStoragePath(connection.path);
      stored[index] = connection;
    }
    final previous = await _readCredentials(connection.id);
    final previousPassword = previous == null
        ? await _secrets.read(passwordKey(connection.id))
        : previous.password;
    final savedPassword = password ?? previousPassword;
    await _writeCredentials(connection.id, (
      username: connection.username,
      password: savedPassword?.isEmpty == true ? null : savedPassword,
    ));
    try {
      await _write(stored);
    } catch (_) {
      if (previous == null) {
        await _secrets.delete(_credentialsKey(connection.id));
      } else {
        await _writeCredentials(connection.id, previous);
      }
      rethrow;
    }
    // Folder passwords belong to the server's folders; another address
    // must not receive them.
    if (moved) await _secrets.delete(_folderPasswordsKey(connection.id));
    // A token belongs to the account it signed in as, with that password.
    final signedOut =
        old != null &&
        (!old
                .copyWith(username: previous?.username ?? old.username)
                .sameAccount(connection) ||
            (previousPassword ?? '') != (savedPassword ?? ''));
    if (token != null) {
      await _secrets.write(_tokenKey(connection.id), token);
    } else if (signedOut) {
      await _secrets.delete(_tokenKey(connection.id));
    }
  });

  Future<void> delete(String id) => _serial(() async {
    final stored = await _stored();
    stored.removeWhere((entry) => entry.id == id);
    await _write(stored);
    await _secrets.delete(_credentialsKey(id));
    await _secrets.delete(passwordKey(id));
    await _secrets.delete(_folderPasswordsKey(id));
    await _secrets.delete(_tokenKey(id));
  });

  /// The sign-in token kept for connection [id] from one client to the next,
  /// such as AList's. It is not kept for a connection that is not saved.
  StorageTokenStore tokens(String id) => _Tokens(this, id);

  /// The folder access passwords saved for connection [id], such as those of
  /// AList folders.
  FolderPasswordStore folderPasswords(String id) => _FolderPasswords(this, id);

  /// Forgets every folder password saved for connection [id].
  Future<void> forgetFolderPasswords(String id) =>
      _serial(() => _secrets.delete(_folderPasswordsKey(id)));

  Future<Map<String, String>> _readFolderPasswords(String id) async {
    final raw = await _secrets.read(_folderPasswordsKey(id));
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            normalizeStoragePath(entry.key as String): entry.value as String,
      };
    } on FormatException {
      return {};
    }
  }

  Future<void> _changeFolderPasswords(
    String id,
    void Function(Map<String, String> passwords) change,
  ) => _serial(() async {
    final passwords = await _readFolderPasswords(id);
    change(passwords);
    if (passwords.isEmpty) {
      await _secrets.delete(_folderPasswordsKey(id));
    } else {
      await _secrets.write(_folderPasswordsKey(id), jsonEncode(passwords));
    }
  });

  Future<void> setPinned(String id, bool pinned) => _serial(() async {
    final stored = await _stored();
    final index = stored.indexWhere((entry) => entry.id == id);
    if (index < 0) return;
    stored[index] = stored[index].copyWith(pinned: pinned);
    await _write(stored);
  });

  /// Moves a connection up (negative [delta]) or down among the connections
  /// shown next to it; pinned ones stay above the others.
  Future<void> move(String id, int delta) => _serial(() async {
    final stored = await _stored();
    final shown = _displayOrder(stored);
    final from = shown.indexWhere((entry) => entry.id == id);
    final to = from + delta;
    if (from < 0 || to < 0 || to >= shown.length) return;
    if (shown[from].pinned != shown[to].pinned) return;
    final moved = shown.removeAt(from);
    shown.insert(to, moved);
    await _write(shown);
  });

  List<StorageConnection> _displayOrder(List<StorageConnection> stored) => [
    ...stored.where((entry) => entry.pinned),
    ...stored.where((entry) => !entry.pinned),
  ];

  Future<List<StorageConnection>> _stored() async {
    final raw = await _preferences.read(preferenceKey);
    if (raw == null) return [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return [];
    }
    if (decoded is! List) return [];
    final connections = <StorageConnection>[];
    final legacyIds = <String>[];
    for (final entry in decoded.whereType<Map>()) {
      final connection = StorageConnection.fromJson(entry);
      if (connection == null) continue;
      connections.add(connection);
      if (!entry.containsKey('username')) continue;
      if (await _readCredentials(connection.id) == null) {
        await _writeCredentials(connection.id, (
          username: connection.username,
          password: await _secrets.read(passwordKey(connection.id)),
        ));
      }
      legacyIds.add(connection.id);
    }
    if (legacyIds.isNotEmpty) {
      await _write(connections);
      for (final id in legacyIds) {
        await _secrets.delete(passwordKey(id));
      }
    }
    return connections;
  }

  Future<void> _write(List<StorageConnection> connections) =>
      _preferences.write(
        preferenceKey,
        jsonEncode([for (final c in connections) c.toJson()]),
      );

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then((_) {}, onError: (Object _) {});
    return result;
  }
}

class _Tokens implements StorageTokenStore {
  _Tokens(this._repository, this._id);

  final StorageRepository _repository;
  final String _id;

  String get _key => StorageRepository._tokenKey(_id);

  @override
  Future<String?> read() =>
      _repository._serial(() => _repository._secrets.read(_key));

  @override
  Future<void> save(String token) => _repository._serial(() async {
    // A connection deleted meanwhile keeps nothing.
    final stored = await _repository._stored();
    if (stored.any((entry) => entry.id == _id)) {
      await _repository._secrets.write(_key, token);
    }
  });

  @override
  Future<void> forget() =>
      _repository._serial(() => _repository._secrets.delete(_key));
}

class _FolderPasswords implements FolderPasswordStore {
  _FolderPasswords(this._repository, this._id);

  final StorageRepository _repository;
  final String _id;

  @override
  Future<Map<String, String>> read() => _repository._readFolderPasswords(_id);

  @override
  Future<void> save(String folder, String password) =>
      _repository._changeFolderPasswords(
        _id,
        (passwords) => passwords[normalizeStoragePath(folder)] = password,
      );

  @override
  Future<void> forget(String folder) => _repository._changeFolderPasswords(
    _id,
    (passwords) => passwords.remove(normalizeStoragePath(folder)),
  );
}
