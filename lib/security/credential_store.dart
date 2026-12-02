import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Persists app credentials in private files on macOS and the platform's
/// secure storage elsewhere.
class CredentialStore {
  const CredentialStore([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  static const _macOS = MethodChannel('maokai/credentials');

  final FlutterSecureStorage _storage;

  static bool get usesMacOSFiles =>
      defaultTargetPlatform == TargetPlatform.macOS;

  Future<String?> read({required String key}) => usesMacOSFiles
      ? _macOS.invokeMethod<String>('read', {'key': key})
      : _storage.read(key: key);

  Future<void> write({required String key, required String value}) =>
      usesMacOSFiles
      ? _macOS.invokeMethod<void>('write', {'key': key, 'value': value})
      : _storage.write(key: key, value: value);

  Future<void> delete({required String key}) => usesMacOSFiles
      ? _macOS.invokeMethod<void>('delete', {'key': key})
      : _storage.delete(key: key);
}
