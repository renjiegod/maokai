import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/nearby/discovery.dart';
import 'package:maokai/nearby/pairing.dart';
import 'package:maokai/nearby/pairing_store.dart';
import 'package:maokai/nearby/share_server.dart';
import 'package:maokai/network/global_proxy.dart';
import 'package:maokai/storage/storage_repository.dart';

const _id = '1234567890abcdef1234567890abcdef';

class _FixtureNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (uri, proxyHost, proxyPort) {
          return Socket.startConnect(
            InternetAddress.loopbackIPv4,
            proxyPort ?? uri.port,
          );
        };
}

Future<void> _connect(GlobalProxySettings settings, Uri target) async {
  final connected = Completer<void>();
  void onConnection() {
    if (settings.connection.value == ProxyConnection.reachable &&
        !connected.isCompleted) {
      connected.complete();
    }
  }

  settings.connection.addListener(onConnection);
  try {
    settings.startMonitoring(() => target);
    await connected.future.timeout(const Duration(seconds: 5));
  } finally {
    settings.connection.removeListener(onConnection);
  }
}

void main() {
  test('a new proxy pairing waits for local approval, while saved keys still verify', () async {
    final identity = await NearbyPairingStore(secrets: MemorySecretStore())
        .shareIdentity(NearbyDeviceKind.mac, proxy: true);
    final requests = StreamController<List<NearbyProxyRequest>>.broadcast();
    addTearDown(requests.close);
    late final NearbyShareServer source;
    source = await NearbyShareServer.startProxy(
      [InternetAddress.loopbackIPv4],
      identity: identity,
      proxyPort: 7890,
      onRequestsChanged: () => requests.add(source.proxyRequests),
    );
    addTearDown(source.close);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));

    Uri endpoint(String action, [Map<String, String>? query]) => Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: source.port,
      path: '$nearbyRoot/$action',
      queryParameters: query,
    );
    Future<HttpClientResponse> requestPairing() async =>
        (await client.postUrl(endpoint('proxy-pair', {'kind': 'tv'}))).close();
    Future<NearbyProxyRequest> nextRequest() => requests.stream
        .firstWhere((pending) => pending.isNotEmpty)
        .timeout(const Duration(seconds: 3))
        .then((pending) => pending.single);

    final pendingDenial = nextRequest();
    final denied = requestPairing();
    final first = await pendingDenial;
    expect(first.kind, NearbyDeviceKind.tv);
    expect(first.address, InternetAddress.loopbackIPv4);
    source.decideProxyRequest(first, allowed: false);
    final rejected = await denied;
    expect(rejected.statusCode, HttpStatus.forbidden);
    expect(await utf8.decodeStream(rejected), isEmpty);

    final pendingApproval = nextRequest();
    var answered = false;
    final approval = requestPairing().then((response) {
      answered = true;
      return response;
    });
    final second = await pendingApproval;
    source.decideProxyRequest(first, allowed: true);
    final priorPair = identity.pairing(newNearbyId());
    final challenge = newNearbyId();
    final verify = await (await client.getUrl(
      endpoint('identity', {'pair': priorPair.id, 'challenge': challenge}),
    )).close();
    final description = jsonDecode(await utf8.decodeStream(verify)) as Map;
    expect(description['id'], identity.id);
    expect(
      description['proof'],
      priorPair.proxyProof(challenge, '127.0.0.1', 7890),
    );
    expect(answered, isFalse);
    source.decideProxyRequest(second, allowed: true);
    final accepted = await approval;
    expect(accepted.statusCode, HttpStatus.ok);
    final paired = jsonDecode(await utf8.decodeStream(accepted)) as Map;
    expect(paired['id'], identity.id);
    expect(paired['proxyPort'], 7890);
    final key = NearbyPairing.fromValues(paired['pair'], paired['key']);
    expect(key?.key, identity.pairing(paired['pair'] as String).key);
    expect(source.proxyRequests, isEmpty);
  });

  test(
    'checks that a proxy proof belongs to the advertised host and port',
    () async {
      final pairing = NearbyPairing.fromValues(_id, 'ab' * 32)!;
      final source = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => source.close(force: true));
      const host = '192.168.9.2';
      var proofPort = 7890;
      source.listen((request) async {
        final challenge = request.uri.queryParameters['challenge']!;
        request.response.write(
          jsonEncode({
            'id': _id,
            'kind': 'mac',
            'proxyPort': 7890,
            'proof': pairing.proxyProof(challenge, host, proofPort),
          }),
        );
        await request.response.close();
      });

      NearbyDevice at(String host) =>
          NearbyDevice.fromEndpoint('$host:${source.port}', id: _id)!;
      final device = at(host);
      final saved = SavedNearbyDevice(device, pairing);
      await HttpOverrides.runWithHttpOverrides(() async {
        expect((await verifyNearbyProxy(saved, device))?.port, 7890);
        expect(await verifyNearbyProxy(saved, at('192.168.9.3')), isNull);
        proofPort = 8888;
        expect(await verifyNearbyProxy(saved, device), isNull);
      }, _FixtureNetwork());
    },
  );

  test(
    'restores the device and moves live HTTP requests to its new address',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final first = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final second = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final direct = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => first.close(force: true));
      addTearDown(() => second.close(force: true));
      addTearDown(() => direct.close(force: true));
      var directRequests = 0;
      final authorization = <String?>[];
      void proxy(HttpServer server, String name) {
        server.listen((request) async {
          authorization.add(request.headers.value('proxy-authorization'));
          request.response.write(name);
          await request.response.close();
        });
      }

      proxy(first, 'first');
      proxy(second, 'second');
      direct.listen((request) async {
        directRequests++;
        await request.response.close();
      });

      final oldDevice = NearbyDevice.fromEndpoint(
        '192.168.9.2:40000',
        id: _id,
      )!;
      final newDevice = NearbyDevice.fromEndpoint(
        '192.168.9.3:40001',
        id: _id,
      )!;
      final pairing = NearbyPairing.fromValues(_id, 'ab' * 32)!;
      final persisted = GlobalProxySettings();
      addTearDown(persisted.dispose);
      await persisted.save(
        EmbyProxy(
          host: oldDevice.address.address,
          port: first.port,
          username: 'lan',
          password: 'test-password',
        ),
        enabled: true,
        device: SavedNearbyDevice(oldDevice, pairing),
      );
      NearbyProxyAddress? current = (device: oldDevice, port: first.port);
      final restored = GlobalProxySettings(
        resolveDevice: (saved) async {
          expect(saved.device.id, _id);
          expect(saved.pairing.key, pairing.key);
          return current;
        },
      );
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.device?.device.id, _id);
      expect(restored.active?.host, oldDevice.address.address);

      final target = Uri.parse('http://127.0.0.1:${direct.port}/health');
      await HttpOverrides.runWithHttpOverrides(() async {
        final client = restored.httpClient();
        addTearDown(() => client.close(force: true));
        Future<String> request() async =>
            utf8.decodeStream(await (await client.getUrl(target)).close());

        expect(await request(), 'first');
        await _connect(restored, target);
        expect(await request(), 'first');

        final settingsRevision = restored.settingsRevision;
        final routeRevision = restored.revision;
        current = (device: newDevice, port: second.port);
        await restored.checkNow();
        expect(restored.settingsRevision, settingsRevision);
        expect(restored.revision, greaterThan(routeRevision));
        expect(
          restored.routeFor(EmbyRoute(baseUri: target)).proxy?.host,
          newDevice.address.address,
        );
        expect(await request(), 'second');

        // Closing the sharing app must not replace a working proxy or
        // trigger a playback reload, even after the computer changed IP.
        final active = restored.active;
        final revision = restored.revision;
        current = null;
        await restored.checkNow();
        expect(restored.connection.value, ProxyConnection.reachable);
        expect(restored.active, same(active));
        expect(restored.revision, revision);
        expect(await request(), 'second');

        // Saving a page opened before the move must not restore the old IP.
        await restored.save(
          persisted.configured,
          enabled: true,
          device: persisted.device,
          expectedRevision: settingsRevision,
        );
        expect(restored.active, same(active));

        final restarted = GlobalProxySettings(
          resolveDevice: (_) async => throw const SocketException('offline'),
        );
        addTearDown(restarted.dispose);
        await restarted.load();
        expect(restarted.device?.device.endpoint, newDevice.endpoint);
        expect(restarted.active?.host, newDevice.address.address);
        expect(restarted.active?.port, second.port);
        await _connect(restarted, target);
        final afterRestart = restarted.httpClient();
        addTearDown(() => afterRestart.close(force: true));
        expect(
          await utf8.decodeStream(
            await (await afterRestart.getUrl(target)).close(),
          ),
          'second',
        );

        // The proxy itself going down must never send requests directly.
        await second.close(force: true);
        await restored.checkNow();
        expect(restored.connection.value, ProxyConnection.reconnecting);
        expect(restored.active, same(active));
        await expectLater(request(), throwsA(isA<SocketException>()));
        expect(directRequests, 0);

        current = (device: oldDevice, port: first.port);
        await restored.checkNow();
        expect(restored.connection.value, ProxyConnection.reachable);
        expect(await request(), 'first');
        expect(authorization, everyElement('Basic bGFuOnRlc3QtcGFzc3dvcmQ='));
      }, _FixtureNetwork());
    },
  );

  test('a late discovery cannot overwrite a disabled proxy', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final original = NearbyDevice.fromEndpoint('192.168.9.2:40000', id: _id)!;
    final moved = NearbyDevice.fromEndpoint('192.168.9.3:40001', id: _id)!;
    final pairing = NearbyPairing.fromValues(_id, 'ab' * 32)!;
    final pending = Completer<NearbyProxyAddress?>();
    final settings = GlobalProxySettings(resolveDevice: (_) => pending.future);
    addTearDown(settings.dispose);
    final proxy = EmbyProxy(host: original.address.address, port: 7890);
    final device = SavedNearbyDevice(original, pairing);
    await settings.save(proxy, enabled: true, device: device);
    settings.startMonitoring(() => Uri.parse('http://example.invalid/'));
    await settings.save(proxy, enabled: false, device: device);
    pending.complete((device: moved, port: 8899));
    await Future<void>.delayed(Duration.zero);

    expect(settings.connection.value, ProxyConnection.disabled);
    expect(settings.active, isNull);
    final restarted = GlobalProxySettings();
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.active, isNull);
    expect(restarted.device?.device.endpoint, original.endpoint);
    expect(restarted.configured?.port, 7890);
  });
}
