import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/security/credential_store.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('maokai/credentials');
  const plugin = FlutterSecureStorage();
  const store = CredentialStore();

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('macOS keeps credential operations on the local store', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    FlutterSecureStorage.setMockInitialValues({'legacy-token': 'old'});
    final values = <String, String>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final key = call.arguments['key'] as String;
      switch (call.method) {
        case 'read':
          return values[key];
        case 'write':
          values[key] = call.arguments['value'] as String;
        case 'delete':
          values.remove(key);
        default:
          throw MissingPluginException();
      }
      return null;
    });

    expect(await store.read(key: 'legacy-token'), isNull);
    await store.write(key: 'session', value: 'new');
    expect(await const CredentialStore().read(key: 'session'), 'new');
    await store.delete(key: 'session');
    expect(await store.read(key: 'session'), isNull);
    expect(await plugin.readAll(), {'legacy-token': 'old'});
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    test('$platform keeps using its existing credential store', () async {
      debugDefaultTargetPlatformOverride = platform;
      FlutterSecureStorage.setMockInitialValues({'session': 'existing'});

      expect(await store.read(key: 'session'), 'existing');
      await store.write(key: 'session', value: 'new');
      expect(await plugin.read(key: 'session'), 'new');
      await store.delete(key: 'session');
      expect(await plugin.read(key: 'session'), isNull);
    });
  }
}
