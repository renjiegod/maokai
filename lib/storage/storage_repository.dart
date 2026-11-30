import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import '../ui/client_preferences.dart';
import 'storage_models.dart';

/// Where connection passwords are kept, replaceable in tests.
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureSecretStore implements SecretStore {
  const SecureSecretStore([
    this._storage = const FlutterSecureStorage(
      mOptions: MacOsOptions(usesDataProtectionKeychain: false),
    ),
  ]);

  final FlutterSecureStorage _storage;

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

/// Saved network shares: names, addresses and order in the preferences,
/// passwords in secure storage.
class StorageRepository {
  StorageRepository({PreferenceStore? preferences, SecretStore? secrets})
    : _preferences = preferences ?? SharedPreferenceStore(),
      _secrets = secrets ?? const SecureSecretStore();

  static const preferenceKey = 'network_storage.connections';

  final PreferenceStore _preferences;
  final SecretStore _secrets;
  Future<void> _queue = Future.value();

  static String passwordKey(String id) => 'network_storage.password.$id';

  static String newId() => const Uuid().v4();

  /// Pinned connections first, each group in the order the user chose.
  Future<List<StorageConnection>> connections() async =>
      _displayOrder(await _stored());

  Future<String?> password(String id) => _secrets.read(passwordKey(id));

  /// Adds or updates [connection]. An empty [password] removes the stored
  /// one; null keeps it.
  Future<void> save(StorageConnection connection, {String? password}) =>
      _serial(() async {
        final stored = await _stored();
        final index = stored.indexWhere((entry) => entry.id == connection.id);
        if (index < 0) {
          stored.add(connection);
        } else {
          stored[index] = connection;
        }
        if (password != null) {
          if (password.isEmpty) {
            await _secrets.delete(passwordKey(connection.id));
          } else {
            await _secrets.write(passwordKey(connection.id), password);
          }
        }
        await _write(stored);
      });

  Future<void> delete(String id) => _serial(() async {
    final stored = await _stored();
    stored.removeWhere((entry) => entry.id == id);
    await _write(stored);
    await _secrets.delete(passwordKey(id));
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
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .map(StorageConnection.fromJson)
          .whereType<StorageConnection>()
          .toList();
    } on FormatException {
      return [];
    }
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
