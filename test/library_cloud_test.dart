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

    // Two users on one Emby server can have the same item ID. Changes
    // travel in both directions without activating the other source.
    final second = EmbyAccount(
      serverId: libraryAccount.serverId,
      serverName: libraryAccount.serverName,
      userId: 'viewer-2',
      userName: 'Second',
      token: 'second-test-session',
      route: libraryAccount.route,
      deviceId: phone.deviceId!,
    );
    final owner = phone.app.cloudUserId!;
    await phone.app.store.saveAccount(second, syncOwner: owner);
    await phone.app.refreshAccounts();
    final secondPhone = phone.app.activityFor(second.key);
    final secondTv = tv.app.activityFor(second.key);
    final film = fakeMovie('m1', '同一个编号');
    await secondPhone.saveFavorites(owner, [film]);
    await _until(() => secondTv.favoritesChanged.value > 0);
    expect(tv.app.accounts.map((a) => a.key), contains(second.key));
    expect((await secondTv.favoriteTimes())['m1'], greaterThan(0));
    expect((await b.favoriteTimes())['m1'], lessThan(0));
    expect(tv.app.account?.key, libraryAccount.key);
    final before = secondPhone.favoritesChanged.value;
    await secondTv.saveFavorites(owner, [film], remove: true);
    await _until(() => secondPhone.favoritesChanged.value > before);
    expect((await secondPhone.favoriteTimes())['m1'], lessThan(0));

    // A different Maokai user of the same local Emby login gets an
    // independent list. Signing back in must restore the first list.
    await phone.signOut();
    await phone.signIn('${name}b', 'sync-test-2026', register: true);
    expect(await secondPhone.favoriteTimes(), isEmpty);
    await secondPhone.saveFavorites(phone.app.cloudUserId!, [film]);
    await phone.syncNow();
    expect(phone.syncError, isNull);
    expect((await secondPhone.favoriteTimes())['m1'], greaterThan(0));
    await phone.signOut();
    await phone.signIn(name, 'sync-test-2026');
    expect((await secondPhone.favoriteTimes())['m1'], lessThan(0));
    expect((await secondTv.favoriteTimes())['m1'], lessThan(0));
    expect(tv.syncError, isNull);
    expect(phone.syncError, isNull);
  }, skip: url == null ? 'set MAOKAI_SERVER_TEST_URL to run' : false);
}
