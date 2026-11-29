import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'saved routes and playback positions stay scoped to the account',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final store = EmbyStore(executor: NativeDatabase.memory());
      addTearDown(store.close);
      final deviceId = await store.deviceId();
      final direct = EmbyRoute(
        baseUri: Uri.parse('http://192.168.1.25:8096/emby/'),
      );
      final throughPc = EmbyRoute(
        baseUri: Uri.parse('https://media.example.test/emby/'),
        proxy: const EmbyProxy(
          host: '192.168.1.20',
          port: 7897,
          username: 'pc',
          password: 'route-secret',
        ),
      );
      EmbyAccount account(String userId) => EmbyAccount(
        serverId: 'home',
        userId: userId,
        serverName: 'Family',
        userName: userId,
        token: 'token-$userId',
        route: direct,
        deviceId: deviceId,
      );
      final first = account('first');
      final second = account('second');
      await store.saveAccount(first);
      await store.saveAccount(second);
      await store.saveRoute(
        first,
        EmbyServer(
          route: throughPc,
          id: 'home',
          name: 'Family',
          version: '4.10.2.0',
        ),
      );
      await store.setActive(first.withRoute(throughPc));

      await store.saveResumePoint(first, 'movie-15', 123000000);
      await store.saveResumePoint(second, 'movie-15', 550000000);
      expect(
        (await store.activeAccount())!.route.proxy!.password,
        'route-secret',
      );
      expect(
        (await store.accounts())
            .firstWhere((entry) => entry.userId == 'second')
            .route
            .key,
        direct.key,
      );
      expect(await store.resumePoint(first, 'movie-15'), 123000000);
      expect(await store.resumePoint(second, 'movie-15'), 550000000);
      expect(await store.deviceId(), deviceId);

      await expectLater(
        store.saveRoute(
          first,
          EmbyServer(
            route: throughPc,
            id: 'different',
            name: 'Other',
            version: '4.10.2.0',
          ),
        ),
        throwsA(
          isA<EmbyException>().having(
            (error) => error.kind,
            'kind',
            EmbyErrorKind.wrongServer,
          ),
        ),
      );

      await store.removeRoute(first, throughPc);
      expect((await store.activeAccount())!.route.key, direct.key);
      await store.removeAccount(first);
      await store.saveResumePoint(first, 'movie-15', 1);
      expect(await store.resumePoint(first, 'movie-15'), isNull);
      expect((await store.activeAccount())!.userId, 'second');
      expect(await store.resumePoint(second, 'movie-15'), 550000000);
      expect(await const FlutterSecureStorage().readAll(), hasLength(1));
    },
  );
}
