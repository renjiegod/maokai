import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/cloud_api.dart';
import 'package:maokai/cloud/cloud_controller.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'library_fakes.dart';

class _LocalServerBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

Future<void> _until(bool Function() ready) async {
  final elapsed = Stopwatch()..start();
  while (!ready()) {
    if (elapsed.elapsed > const Duration(seconds: 8)) {
      throw TimeoutException('No change received from maokai-server');
    }
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
}

void main() {
  // Requires a disposable maokai-server with MAOKAI_EMBY_SYNC_SECRET set.
  final url = Platform.environment['MAOKAI_SERVER_TEST_URL'];
  if (url != null) _LocalServerBinding();
  test('two signed-in clients receive playlist edits and favorite dates both ways without manual sync', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    FlutterSecureStorage.setMockInitialValues({});
    Future<CloudController> client() async {
      final app = AppController(
        LibraryApi(),
        EmbyStore(executor: NativeDatabase.memory()),
        preferences: ClientPreferences(MemoryPreferenceStore()),
      )..loading = false;
      final cloud = CloudController(CloudApi(url!), app);
      addTearDown(app.dispose);
      addTearDown(cloud.dispose);
      await cloud.start();
      return cloud;
    }

    final phone = await client();
    final tv = await client();
    await phone.app.store.saveAccount(libraryAccount);
    await phone.app.refreshAccounts();
    final name = 'sync${DateTime.now().microsecondsSinceEpoch}';
    await phone.signIn(name, 'sync-test-2026', register: true);
    expect(phone.syncError, isNull);
    await tv.signIn(name, 'sync-test-2026');
    expect(tv.syncError, isNull);
    expect(tv.app.account?.key, libraryAccount.key);
    expect(tv.deviceId, isNot(phone.deviceId));
    await _until(
      () => tv.otherDevices.isNotEmpty && phone.otherDevices.isNotEmpty,
    );
    final a = phone.app.activityFor(libraryAccount.key);
    final b = tv.app.activityFor(libraryAccount.key);
    await a.edit(() => phone.app.api.createPlaylist(libraryAccount, '周末'));
    await a.edit(() async {}, itemId: 'm1');
    await _until(
      () => b.playlistsChanged.value > 0 && b.favoritesChanged.value > 0,
    );
    expect(await b.favoriteTimes(), await a.favoriteTimes());
    expect((await b.favoriteTimes())['m1'], greaterThan(0));
    final revision = a.playlistsChanged.value;
    await b.edit(
      () => tv.app.api.addToPlaylist(tv.app.account!, 'new-list', ['m1']),
    );
    await b.edit(() async {}, itemId: 'm1', favorite: false);
    await _until(
      () => a.playlistsChanged.value > revision && a.favoritesChanged.value > 0,
    );
    expect((await a.favoriteTimes())['m1'], lessThan(0));
    expect(await a.favoriteTimes(), await b.favoriteTimes());
    expect(tv.syncError, isNull);
    expect(phone.syncError, isNull);
  }, skip: url == null ? 'set MAOKAI_SERVER_TEST_URL to run' : false);
}
