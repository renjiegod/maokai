import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../storage/storage_repository.dart';
import 'discovery.dart';

final nearbyPairingStoreProvider = Provider((ref) => NearbyPairingStore());

String newNearbyId() => const Uuid().v4().replaceAll('-', '');

String _mac(String key, String input) =>
    Hmac(sha256, utf8.encode(key)).convert(utf8.encode(input)).toString();

bool _isKey(Object? value) =>
    value is String && value.length == 64 && _keyPattern.hasMatch(value);

final _keyPattern = RegExp(r'^[0-9a-f]{64}$');

bool matchesNearbyProof(String expected, String supplied) {
  if (expected.length != supplied.length) return false;
  var different = 0;
  for (var index = 0; index < expected.length; index++) {
    different |= expected.codeUnitAt(index) ^ supplied.codeUnitAt(index);
  }
  return different == 0;
}

class NearbyPairing {
  const NearbyPairing._(this.id, this.key);

  final String id;
  final String key;

  static NearbyPairing? fromValues(Object? id, Object? key) =>
      isNearbyId(id) && _isKey(key)
      ? NearbyPairing._(id as String, key as String)
      : null;

  String proof(String challenge, String session) =>
      _mac(key, 'host:$challenge:$session');

  String proxyProof(String challenge, String host, int port) =>
      _mac(key, 'proxy:$challenge:$host:$port');

  String playbackPassword(String session) => _mac(key, 'playback:$session');
}

class NearbyShareIdentity {
  NearbyShareIdentity._(this._key, this.kind);

  final String _key;
  final NearbyDeviceKind kind;
  late final String id = _mac(_key, 'device').substring(0, 32);

  NearbyPairing pairing(String id) =>
      NearbyPairing._(id, _mac(_key, 'pair:$id'));
}

class SavedNearbyDevice {
  const SavedNearbyDevice(this.device, this.pairing);

  final NearbyDevice device;
  final NearbyPairing pairing;

  Map<String, String> toJson() => {
    'id': device.id!,
    'name': device.name,
    'endpoint': device.endpoint,
    'pair': pairing.id,
    'key': pairing.key,
  };

  static SavedNearbyDevice? fromJson(Map<Object?, Object?> json) {
    final id = json['id'];
    final endpoint = json['endpoint'];
    final name = json['name'];
    if (!isNearbyId(id) || endpoint is! String || name is! String) return null;
    final device = NearbyDevice.fromEndpoint(
      endpoint,
      name: name,
      id: id as String,
    );
    final pairing = NearbyPairing.fromValues(json['pair'], json['key']);
    return device == null || pairing == null
        ? null
        : SavedNearbyDevice(device, pairing);
  }
}

/// Keep the pairing keys and their addresses together in secure storage.
/// Serial writes keep two changes from overwriting one another.
class NearbyPairingStore {
  NearbyPairingStore({SecretStore? secrets})
    : _secrets = secrets ?? const SecureSecretStore();

  static const _identityKey = 'nearby.share_identity';
  static const _savedKey = 'nearby.saved_devices';

  final SecretStore _secrets;
  Future<void> _writes = Future.value();

  Future<NearbyShareIdentity> shareIdentity(
    NearbyDeviceKind kind, {
    bool proxy = false,
  }) => _serial(() async {
    final storageKey = proxy ? 'nearby.proxy_identity' : _identityKey;
    final stored = await _secrets.read(storageKey);
    if (_isKey(stored)) return NearbyShareIdentity._(stored!, kind);
    final random = Random.secure();
    final key = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    await _secrets.write(storageKey, key);
    return NearbyShareIdentity._(key, kind);
  });

  Future<List<SavedNearbyDevice>> saved() async {
    final raw = await _secrets.read(_savedKey);
    if (raw == null) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map<Object?, Object?>>()
          .map(SavedNearbyDevice.fromJson)
          .nonNulls
          .toList();
    } on FormatException {
      return [];
    }
  }

  Future<void> remember(SavedNearbyDevice saved) => _update((devices) {
    devices.removeWhere((value) => value.device.id == saved.device.id);
    devices.add(saved);
  });

  Future<void> forget(String id) => _update(
    (devices) => devices.removeWhere((value) => value.device.id == id),
  );

  Future<void> _update(void Function(List<SavedNearbyDevice>) change) =>
      _serial(() async {
        final devices = await saved();
        change(devices);
        if (devices.isEmpty) {
          await _secrets.delete(_savedKey);
        } else {
          await _secrets.write(
            _savedKey,
            jsonEncode(devices.map((value) => value.toJson()).toList()),
          );
        }
      });

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then((_) {}, onError: (Object _) {});
    return result;
  }
}
