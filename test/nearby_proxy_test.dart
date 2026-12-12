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
          if (proxyHost?.endsWith('.invalid') ?? false) {
            throw const SocketException('Proxy device unavailable');
          }
          return Socket.startConnect(
            InternetAddress.loopbackIPv4,
            proxyPort ?? uri.port,
          );
        };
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
        resolveDevice: (saved, previous) async {
          expect(saved.device.id, _id);
          expect(saved.pairing.key, pairing.key);
          return current;
        },
      );
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.device?.device.id, _id);
      expect(restored.resolved, isNull);

      final target = Uri.parse('http://127.0.0.1:${direct.port}/health');
      await HttpOverrides.runWithHttpOverrides(() async {
        final client = restored.httpClient();
        addTearDown(() => client.close(force: true));
        Future<String> request() async =>
            utf8.decodeStream(await (await client.getUrl(target)).close());

        await expectLater(request(), throwsA(isA<SocketException>()));
        final connected = Completer<void>();
        void onConnection() {
          if (restored.connection.value == ProxyConnection.reachable &&
              !connected.isCompleted) {
            connected.complete();
          }
        }

        restored.connection.addListener(onConnection);
        restored.startMonitoring(() => target);
        await connected.future.timeout(const Duration(seconds: 5));
        restored.connection.removeListener(onConnection);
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

        current = null;
        await restored.checkNow();
        expect(restored.connection.value, ProxyConnection.reconnecting);
        await expectLater(request(), throwsA(isA<SocketException>()));
        expect(directRequests, 0);

        current = (device: newDevice, port: second.port);
        await restored.checkNow();
        expect(restored.connection.value, ProxyConnection.reachable);
        expect(await request(), 'second');
        expect(authorization, everyElement('Basic bGFuOnRlc3QtcGFzc3dvcmQ='));
      }, _FixtureNetwork());
    },
  );
}
