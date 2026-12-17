import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/cloud_api.dart';
import 'package:maokai/cloud/cloud_controller.dart';
import 'package:maokai/cloud/cloud_sync.dart';
import 'package:maokai/cloud/remote.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class _SyncApi extends CloudApi {
  _SyncApi() : super('http://127.0.0.1:1');

  final byAccount = <String, Map<String, CloudDoc>>{};

  @override
  Future<CloudSession> login(
    String username,
    String password,
    CloudDeviceInfo device,
  ) async => CloudSession(
    token: username,
    user: CloudUser(id: username == 'primary' ? 1 : 2, username: username),
  );

  @override
  Future<void> logout(String token) async {}

  @override
  Future<List<int>?> embySyncKey(String token) async =>
      List.filled(32, token == 'primary' ? 1 : 2);

  @override
  Future<List<CloudDoc>> docs(String token) async =>
      byAccount[token]?.values.toList() ?? [];

  @override
  Future<CloudDoc> putDoc(
    String token,
    String key,
    int baseVersion,
    Object? data,
  ) async {
    final docs = byAccount.putIfAbsent(token, () => {});
    final current = docs[key];
    if ((current?.version ?? 0) != baseVersion) throw CloudConflict(current!);
    return docs[key] = CloudDoc(key: key, version: baseVersion + 1, data: data);
  }
}

SyncedServer server(
  String id, {
  int at = 0,
  List<SyncedRoute> routes = const [],
  bool deleted = false,
  String user = 'me',
}) => SyncedServer(
  serverId: id,
  name: 'Emby $id',
  userName: user,
  routes: routes,
  updatedAt: at,
  deleted: deleted,
);

const direct = SyncedRoute(baseUri: 'https://emby.example');
const proxied = SyncedRoute(
  baseUri: 'http://10.0.0.2:8096',
  proxyHost: '192.168.1.20',
  proxyPort: 7890,
  proxyUsername: 'clash',
  proxyPassword: 'secret',
);

class FakePlayer extends ChangeNotifier implements RemotePlayable {
  final calls = <String>[];
  RemoteState state = const RemoteState(
    status: RemoteStatus.playing,
    position: Duration(seconds: 100),
    duration: Duration(minutes: 90),
  );

  @override
  Listenable get changes => this;
  @override
  RemoteState get remoteState => state;
  @override
  Future<void> toggle() async => calls.add('toggle');
  @override
  Future<void> play() async => calls.add('play');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> seek(Duration position) async =>
      calls.add('seek ${position.inMilliseconds}');
  @override
  Future<void> next() async => calls.add('next');
  @override
  Future<void> previous() async => calls.add('previous');
  @override
  Future<void> setVolume(int value) async => calls.add('volume $value');
  @override
  Future<void> stop() async => calls.add('stop');
}

void main() {
  test(
    'Maokai sign-in restores all users and routes in secure storage',
    () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      FlutterSecureStorage.setMockInitialValues({});
      final api = _SyncApi();
      final sourceStore = EmbyStore(executor: NativeDatabase.memory());
      final source = AppController(EmbyApi(), sourceStore)..loading = false;
      final sourceCloud = CloudController(api, source);
      final sourceDevice = await sourceStore.deviceId();
      EmbyAccount account(String server, String user) => EmbyAccount(
        serverId: server,
        serverName: server,
        userId: '$server-$user',
        userName: user,
        token: 'private-token-$user',
        route: direct.toRoute(),
        deviceId: sourceDevice,
      );

      final alice = account('s1', 'alice');
      await sourceStore.saveAccount(alice);
      await sourceStore.saveAccount(account('s1', 'bob'));
      await sourceStore.saveAccount(account('s2', 'charlie'));
      await sourceStore.saveRoute(
        alice,
        EmbyServer(route: proxied.toRoute(), id: 's1', name: 's1', version: ''),
      );
      await source.refreshAccounts();
      await sourceCloud.signIn('primary', 'maokai-password');
      expect(sourceCloud.syncError, isNull);
      final doc = api.byAccount['primary']![embyAccountsDocKey]!;
      expect(
        doc.data,
        isA<Map>().having((map) => map.keys, 'wire keys', ['v', 'sealed']),
      );
      expect(jsonEncode(doc.data), isNot(contains('private-token')));
      final wrongKey = EmbyAccountCipher(List.filled(32, 2));
      addTearDown(wrongKey.dispose);
      await expectLater(wrongKey.open(doc), throwsA(isA<CloudException>()));
      sourceCloud.dispose();
      source.api.close();
      await sourceStore.close();

      FlutterSecureStorage.setMockInitialValues({});
      final targetStore = EmbyStore(executor: NativeDatabase.memory());
      final target = AppController(EmbyApi(), targetStore)..loading = false;
      final targetCloud = CloudController(api, target);
      addTearDown(target.dispose);
      addTearDown(targetCloud.dispose);
      await targetCloud.signIn('primary', 'maokai-password');
      expect(targetCloud.syncError, isNull);
      expect(targetCloud.pendingServers, isEmpty);
      expect(target.accounts.map((entry) => entry.userName), [
        'alice',
        'bob',
        'charlie',
      ]);
      expect(target.account!.userName, 'alice');
      expect(
        target.accounts.every(
          (entry) => entry.restored && entry.deviceId != sourceDevice,
        ),
        isTrue,
      );
      for (final entry in target.accounts.take(2)) {
        final routes = await targetStore.routes(entry);
        expect(
          routes.map((route) => route.key),
          unorderedEquals([direct.key, proxied.key]),
        );
        expect(
          routes.singleWhere((route) => route.proxy != null).proxy!.password,
          'secret',
        );
        expect(entry.token, 'private-token-${entry.userName}');
      }
      await targetCloud.syncNow();
      expect(api.byAccount['primary']![embyAccountsDocKey]!.version, 1);
      await targetCloud.signOut();
      await targetCloud.signIn('another', 'other-maokai-password');
      expect(api.byAccount['another']?[embyAccountsDocKey], isNull);
    },
  );

  group('servers document', () {
    test('round-trips through JSON with proxy routes', () {
      final original = {
        'a': server('a', at: 5, routes: [direct, proxied]),
        'b': server('b', at: 6, deleted: true),
      };
      final decoded = decodeServers(
        jsonDecode(jsonEncode(encodeServers(original))),
      );
      expect(decoded.keys, unorderedEquals(['a', 'b']));
      expect(decoded['a']!.sameContent(original['a']!), isTrue);
      expect(decoded['a']!.routes[1].proxyPassword, 'secret');
      expect(decoded['b']!.deleted, isTrue);
      expect(decodeServers(null), isEmpty);
      expect(decodeServers({'servers': 'bad'}), isEmpty);
    });

    test('merge keeps the newer entry per server', () {
      final merged = mergeServers(
        {'a': server('a', at: 10, user: 'old'), 'b': server('b', at: 10)},
        {
          'a': server('a', at: 20, user: 'new'),
          'b': server('b', at: 5, deleted: true),
          'c': server('c', at: 1),
        },
      );
      expect(merged['a']!.userName, 'new');
      expect(merged['b']!.deleted, isFalse);
      expect(merged.keys, unorderedEquals(['a', 'b', 'c']));
    });

    test('local changes cover additions, edits and removals', () {
      final before = {
        'a': server('a', routes: [direct]),
        'b': server('b', routes: [direct]),
        'c': server('c', routes: [direct]),
      };
      final after = {
        'a': server('a', routes: [direct]),
        'b': server('b', routes: [direct, proxied]),
        'd': server('d', routes: [direct]),
      };
      final changes = localServerChanges(before, after, 99);
      expect(changes.keys, unorderedEquals(['b', 'c', 'd']));
      expect(changes['b']!.routes, hasLength(2));
      expect(changes['c']!.deleted, isTrue);
      expect(changes['c']!.routes, isEmpty);
      expect(changes.values.every((s) => s.updatedAt == 99), isTrue);
    });

    test('missing routes compares by route identity', () {
      final remote = server('a', routes: [direct, proxied]);
      final local = [EmbyRoute(baseUri: Uri.parse('https://emby.example'))];
      final missing = missingRoutes(remote, local);
      expect(missing, hasLength(1));
      final route = missing.single.toRoute();
      expect(route.proxy?.host, '192.168.1.20');
      expect(route.proxy?.password, 'secret');
      expect(
        () => const SyncedRoute(baseUri: 'ftp://x').toRoute(),
        throwsA(isA<EmbyException>()),
      );
    });
  });

  test('settings document parses and compares', () {
    final settings = SyncedSettings.fromJson({
      'originalOnly': true,
      'autoplay': false,
      'bitrate': 8000000,
      'updatedAt': 3,
    })!;
    expect(settings.bitrate, 8000000);
    expect(
      settings.sameContent(
        const SyncedSettings(
          originalOnly: true,
          autoplay: false,
          bitrate: 8000000,
        ),
      ),
      isTrue,
    );
    expect(SyncedSettings.fromJson({'autoplay': true}), isNull);
  });

  group('remote protocol', () {
    test('state round-trips and extrapolates while playing', () {
      final at = DateTime(2026, 1, 1, 12);
      const sent = RemoteState(
        status: RemoteStatus.playing,
        serverId: 's',
        itemId: 'i',
        title: '电影',
        position: Duration(seconds: 10),
        duration: Duration(seconds: 15),
        hasNext: true,
        catalogVersion: 1,
        catalogReady: true,
        volume: 42,
      );
      final received = RemoteState.fromJson(
        jsonDecode(jsonEncode(sent.toJson())),
        at: at,
      )!;
      expect(received.title, '电影');
      expect(received.volume, 42);
      expect(RemoteState.fromJson({'volume': -1})!.volume, isNull);
      expect(RemoteState.fromJson({})!.volume, isNull);
      expect(
        const RemoteState(volume: 0)
            .differsMaterially(const RemoteState(volume: 1)),
        isTrue,
      );
      expect(received.hasNext, isTrue);
      expect(received.catalogVersion, 1);
      expect(received.catalogReady, isTrue);
      expect(
        received.positionAt(at.add(const Duration(seconds: 3))),
        const Duration(seconds: 13),
      );
      expect(
        received.positionAt(at.add(const Duration(minutes: 1))),
        const Duration(seconds: 15),
      );
      expect(RemoteState.fromJson('x'), isNull);
    });

    test('commands reach the attached player', () async {
      final host = RemotePlayback();
      await expectLater(
        host.execute('toggle', const {}),
        throwsA(isA<RemoteFailure>()),
      );
      final player = FakePlayer();
      host.attach(player);
      await expectLater(
        host.execute('setVolume', {'volume': 32}),
        throwsA(isA<RemoteFailure>()),
      );
      player.state = const RemoteState(
        status: RemoteStatus.playing,
        volume: 100,
        position: Duration(seconds: 100),
      );
      for (final invalid in [null, -1, 101, 3.5, '80']) {
        await expectLater(
          host.execute('setVolume', {'volume': invalid}),
          throwsA(isA<RemoteFailure>()),
        );
      }
      await host.execute('setVolume', {'volume': 32});
      await host.execute('toggle', const {});
      await host.execute('seek', const {'positionMs': 5000});
      await host.execute('seekBy', const {'deltaMs': -200000});
      await host.execute('seekBy', const {'deltaMs': 30000});
      await host.execute('next', const {});
      await host.execute('stop', const {});
      expect(player.calls, [
        'volume 32',
        'toggle',
        'seek 5000',
        'seek 0',
        'seek 130000',
        'next',
        'stop',
      ]);
      await expectLater(
        host.execute('selfDestruct', const {}),
        throwsA(isA<RemoteFailure>()),
      );
      host.detach(player);
      expect(host.state.status, RemoteStatus.idle);
    });

    test('playItem goes to the launcher', () async {
      final host = RemotePlayback();
      await expectLater(
        host.execute('playItem', const {'serverId': 's', 'itemId': 'i'}),
        throwsA(isA<RemoteFailure>()),
      );
      final launched = <String>[];
      host.launcher = ({
        required serverId,
        required itemId,
        Duration? position,
      }) async => launched.add('$serverId/$itemId@${position?.inMilliseconds}');
      await host.execute('playItem', const {'serverId': 's', 'itemId': 'i'});
      await host.execute('playItem', const {
        'serverId': 's',
        'itemId': 'j',
        'positionMs': 0,
      });
      expect(launched, ['s/i@null', 's/j@0']);
      await expectLater(
        host.execute('playItem', const {'serverId': 's'}),
        throwsA(isA<RemoteFailure>()),
      );
    });
  });

  test('server address must be HTTPS or loopback HTTP', () {
    expect(
      cloudBaseUri('https://123.57.160.164/maokai/').toString(),
      'https://123.57.160.164/maokai',
    );
    expect(cloudBaseUri('http://127.0.0.1:8791').host, '127.0.0.1');
    expect(
      () => cloudBaseUri('http://example.com'),
      throwsA(isA<CloudException>()),
    );
    final api = CloudApi('https://123.57.160.164/maokai');
    expect(api.webSocketUri.toString(), 'wss://123.57.160.164/maokai/v1/ws');
    api.close();
  });

  // Runs against a real maokai-server when MAOKAI_SERVER_TEST_URL is set, e.g.
  // MAOKAI_SERVER_TEST_URL=http://127.0.0.1:8791 flutter test test/cloud_test.dart
  final live = Platform.environment['MAOKAI_SERVER_TEST_URL'];
  test('account, sync and relay against maokai-server', () async {
    final api = CloudApi(live!);
    final suffix = DateTime.now().microsecondsSinceEpoch.toString();
    final name = 'test$suffix';
    const phoneInfo = CloudDeviceInfo(
      id: 'phone-test',
      name: '测试手机',
      kind: 'phone',
      platform: 'android',
    );
    const tvInfo = CloudDeviceInfo(
      id: 'tv-test',
      name: '测试电视',
      kind: 'tv',
      platform: 'android',
    );
    final phone = await api.register(name, 'password-1', phoneInfo);
    final tv = await api.login(name, 'password-1', tvInfo);
    await expectLater(
      api.login(name, 'wrong-password', tvInfo),
      throwsA(isA<CloudException>().having((e) => e.status, 'status', 401)),
    );

    final first = await api.putDoc(
      phone.token,
      serversDocKey,
      0,
      encodeServers({
        'a': server('a', at: 1, routes: [direct]),
      }),
    );
    expect(first.version, 1);
    await expectLater(
      api.putDoc(tv.token, serversDocKey, 0, const {}),
      throwsA(
        isA<CloudConflict>().having((c) => c.current.version, 'version', 1),
      ),
    );
    final docs = await api.docs(tv.token);
    expect(
      decodeServers(docs.single.data)['a']!.routes.single.baseUri,
      direct.baseUri,
    );

    Future<(WebSocket, Stream<Map<String, Object?>>)> connect(
      String token,
    ) async {
      final socket = await WebSocket.connect(
        api.webSocketUri.toString(),
        headers: {'authorization': 'Bearer $token'},
      );
      final frames = socket
          .map((frame) => jsonDecode(frame as String) as Map<String, Object?>)
          .asBroadcastStream();
      return (socket, frames);
    }

    final (tvSocket, tvFrames) = await connect(tv.token);
    await tvFrames.firstWhere((m) => m['type'] == 'hello');
    final (phoneSocket, phoneFrames) = await connect(phone.token);
    await phoneFrames.firstWhere((m) => m['type'] == 'hello');

    final command = tvFrames.firstWhere((m) => m['type'] == 'command');
    phoneSocket.add(
      jsonEncode({
        'type': 'command',
        'id': 'c1',
        'to': tvInfo.id,
        'command': 'setVolume',
        'args': {'volume': 37},
      }),
    );
    final received = await command.timeout(const Duration(seconds: 5));
    expect(received['from'], phoneInfo.id);
    expect(received['command'], 'setVolume');
    expect(received['args'], {'volume': 37});
    final result = phoneFrames.firstWhere((m) => m['type'] == 'result');
    tvSocket.add(
      jsonEncode({
        'type': 'result',
        'id': 'c1',
        'to': phoneInfo.id,
        'ok': true,
      }),
    );
    expect((await result.timeout(const Duration(seconds: 5)))['ok'], isTrue);

    final state = phoneFrames.firstWhere((m) => m['type'] == 'state');
    tvSocket.add(
      jsonEncode({
        'type': 'state',
        'state': const RemoteState(
          status: RemoteStatus.paused,
          title: '电影',
          rendererUdn: 'uuid:test-renderer',
          volume: 37,
        ).toJson(),
      }),
    );
    final remote = RemoteState.fromJson((await state)['state'])!;
    expect(remote.status, RemoteStatus.paused);
    expect(remote.rendererUdn, 'uuid:test-renderer');
    expect(remote.volume, 37);

    final me = await api.me(phone.token);
    expect(me.devices.map((d) => d.id), containsAll([phoneInfo.id, tvInfo.id]));

    await tvSocket.close();
    await phoneSocket.close();
    await api.logout(tv.token);
    await api.deleteAccount(phone.token, 'password-1');
    await expectLater(
      api.login(name, 'password-1', phoneInfo),
      throwsA(isA<CloudException>().having((e) => e.status, 'status', 401)),
    );
    api.close();
  }, skip: live == null ? 'set MAOKAI_SERVER_TEST_URL to run' : false);
}
