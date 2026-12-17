import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/cloud_sync.dart';
import 'package:maokai/dlna/receiver_source.dart';
import 'package:maokai/network/global_proxy.dart';
import 'package:maokai/playback/desktop_media_source.dart';
import 'package:maokai/playback/direct_media.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/dlna/cast_session.dart';
import 'package:maokai/dlna/renderer_client.dart';
import 'package:maokai/dlna/renderer_service.dart';
import 'package:maokai/dlna/scpd.dart';
import 'package:maokai/dlna/upnp.dart';
import 'package:maokai/emby/emby.dart';
import 'package:xml/xml.dart';

class _Target implements DlnaPlaybackTarget {
  final calls = <String>[];

  @override
  Future<void> load(DlnaMedia media) async => calls.add('load ${media.uri}');
  @override
  Future<void> play() async => calls.add('play');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> seek(Duration position) async =>
      calls.add('seek ${position.inSeconds}');
  @override
  Future<void> setVolume(double value) async => calls.add('volume $value');
  @override
  Future<void> stop() async => calls.add('stop');
}

void main() {
  group('UPnP values', () {
    test('formats and parses time', () {
      expect(
        formatUpnpTime(const Duration(hours: 1, minutes: 2, seconds: 3)),
        '1:02:03',
      );
      expect(formatUpnpTime(-const Duration(seconds: 3)), '0:00:00');
      expect(
        parseUpnpTime('01:02:03'),
        const Duration(hours: 1, minutes: 2, seconds: 3),
      );
      expect(
        parseUpnpTime('0:00:05.500'),
        const Duration(seconds: 5, milliseconds: 500),
      );
      expect(
        parseUpnpTime('0:00:05.1/4'),
        const Duration(seconds: 5, milliseconds: 250),
      );
      expect(parseUpnpTime('NOT_IMPLEMENTED'), isNull);
      expect(parseUpnpTime(''), isNull);
    });

    test('parses SSDP messages', () {
      final message = SsdpMessage.parse(
        'HTTP/1.1 200 OK\r\nLocation: http://10.0.0.2:49152/desc.xml\r\n'
        'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n',
      )!;
      expect(message.isResponse, isTrue);
      expect(message['LOCATION'], 'http://10.0.0.2:49152/desc.xml');
      final search = SsdpMessage.parse(ssdpSearch(mediaRendererType))!;
      expect(search.isSearch, isTrue);
      expect(search['ST'], mediaRendererType);
      expect(search['MAN'], '"ssdp:discover"');
    });

    test('reads an embedded renderer from a device description', () {
      const xml = '''<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <device>
    <deviceType>urn:schemas-upnp-org:device:Basic:1</deviceType>
    <friendlyName>Living room</friendlyName>
    <UDN>uuid:root</UDN>
    <deviceList><device>
      <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
      <friendlyName>客厅电视</friendlyName>
      <manufacturer>Acme</manufacturer>
      <UDN>uuid:tv</UDN>
      <serviceList><service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <controlURL>/upnp/control/AVTransport1</controlURL>
        <eventSubURL>upnp/event/AVTransport1</eventSubURL>
      </service><service>
        <serviceType>urn:schemas-upnp-org:service:RenderingControl:2</serviceType>
        <controlURL>http://10.0.0.9:1234/rc</controlURL>
      </service></serviceList>
    </device></deviceList>
  </device>
</root>''';
      final device = parseDeviceDescription(
        xml,
        Uri.parse('http://10.0.0.9:1234/dmr/desc.xml'),
      );
      expect(device.friendlyName, '客厅电视');
      expect(device.udn, 'uuid:tv');
      expect(
        device.service(avTransportType)!.controlUrl.toString(),
        'http://10.0.0.9:1234/upnp/control/AVTransport1',
      );
      expect(
        device.service(avTransportType)!.eventUrl.toString(),
        'http://10.0.0.9:1234/dmr/upnp/event/AVTransport1',
      );
      // A newer service version still matches.
      expect(device.service(renderingControlType), isNotNull);
    });

    test('round-trips SOAP calls and faults', () {
      final call = SoapCall.parse(
        soapEnvelope(avTransportType, 'Seek', {
          'InstanceID': '0',
          'Unit': 'REL_TIME',
          'Target': '0:01:00',
        }),
      );
      expect(call.action, 'Seek');
      expect(call['Target'], '0:01:00');
      expect(
        () => SoapCall.parse(soapFault(714, 'Illegal MIME-type')),
        throwsA(isA<UpnpFault>().having((f) => f.code, 'code', 714)),
      );
    });

    test('builds and parses DIDL-Lite metadata', () {
      final xml = didlVideo(
        id: 'abc',
        title: 'Tom & Jerry <1>',
        uri: Uri.parse('http://10.0.0.2:8096/Videos/abc/stream.mkv?a=1&b=2'),
        mimeType: 'video/x-matroska',
        duration: const Duration(minutes: 90),
      );
      final item = DidlItem.parse(xml)!;
      expect(item.title, 'Tom & Jerry <1>');
      expect(item.mimeType, 'video/x-matroska');
      expect(item.isVideo, isTrue);
      expect(item.duration, const Duration(minutes: 90));
      expect(item.uri!.queryParameters['b'], '2');
      expect(DidlItem.parse(''), isNull);
      expect(DidlItem.parse('not xml <'), isNull);
    });

    test('guesses renderer MIME types', () {
      expect(videoMimeType(container: 'mkv,webm'), 'video/x-matroska');
      expect(
        videoMimeType(uri: Uri.parse('http://x/Videos/1/stream.ts')),
        'video/mp2t',
      );
    });

    test('service descriptions are well-formed XML', () {
      XmlDocument.parse(deviceDescription(name: 'A & B', udn: 'uuid:x'));
      for (final name in [
        'AVTransport',
        'RenderingControl',
        'ConnectionManager',
      ]) {
        final document = XmlDocument.parse(serviceDescription(name)!);
        final variables = document
            .findAllElements('stateVariable')
            .map((e) => e.getElement('name')!.innerText)
            .toSet();
        for (final related in document.findAllElements(
          'relatedStateVariable',
        )) {
          expect(variables, contains(related.innerText), reason: name);
        }
      }
      expect(serviceDescription('Nope'), isNull);
    });

    test('LastChange events escape the inner XML', () {
      final body = lastChangeEvent(avTransportEventNamespace, {
        'TransportState': 'PLAYING',
      });
      final outer = XmlDocument.parse(body);
      final inner = XmlDocument.parse(
        outer.findAllElements('LastChange').single.innerText,
      );
      expect(
        inner.findAllElements('TransportState').single.getAttribute('val'),
        'PLAYING',
      );
    });

    test('DLNA device profile falls back to MPEG-TS, not HLS', () {
      final profile = dlnaDeviceProfile();
      final transcoding =
          (profile['TranscodingProfiles'] as List).single as Map;
      expect(transcoding['Protocol'], 'http');
      expect(transcoding['Container'], 'ts');
      expect(transcoding['AudioCodec'], 'aac');
      expect(transcoding['MaxAudioChannels'], '2');
      expect(
        (profile['DirectPlayProfiles'] as List).single['AudioCodec'],
        'aac,mp3',
      );
      final receiver = dlnaDeviceProfile(maokaiReceiver: true);
      expect(
        (receiver['DirectPlayProfiles'] as List).single['AudioCodec'],
        contains('eac3'),
      );
    });

    test('local encoding uses the default embedded audio track', () {
      const streams = [
        EmbyMediaStream(index: 0, type: 'Video'),
        EmbyMediaStream(index: 1, type: 'Audio'),
        EmbyMediaStream(index: 2, type: 'Audio', isExternal: true),
        EmbyMediaStream(index: 3, type: 'Subtitle'),
        EmbyMediaStream(index: 4, type: 'Audio', isDefault: true),
      ];
      int? index(int? preferred) => castAudioTrack(
        EmbyMediaSource(
          id: 'source',
          streams: streams,
          defaultAudioStreamIndex: preferred,
        ),
      );
      expect(index(1), 0);
      expect(index(4), 1);
      expect(index(2), 1);
      expect(index(null), 1);
      expect(castAudioTrack(const EmbyMediaSource(id: 'silent')), isNull);
    });
  });

  group('renderer service', () {
    final service = DlnaRendererService.instance;
    late _Target target;
    late DlnaRendererClient client;
    final launched = <DlnaMedia>[];

    setUp(() async {
      launched.clear();
      target = _Target();
      service.launcher = (media) async => launched.add(media);
      await service.start(
        name: 'Maokai 测试',
        udn: 'uuid:test-renderer',
        advertise: false,
      );
      final location = Uri.parse(
        'http://127.0.0.1:${service.port}/dlna/description.xml',
      );
      final http = HttpClient();
      final request = await http.getUrl(location);
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      http.close();
      client = DlnaRendererClient(parseDeviceDescription(body, location));
    });

    tearDown(() async {
      client.close();
      service.detach(target);
      await service.stop();
    });

    test('describes itself as a media renderer', () {
      expect(client.device.friendlyName, 'Maokai 测试');
      expect(client.device.isRenderer, isTrue);
      expect(client.device.service(renderingControlType), isNotNull);
    });

    test('launches the player for a new URI and follows its state', () async {
      expect(await client.transportState(), RendererTransport.noMedia);
      final uri = Uri.parse('http://192.168.1.20:8080/video.mp4?sig=a&b=c');
      await client.setUri(
        uri,
        didlVideo(
          id: '1',
          title: '测试视频',
          uri: uri,
          mimeType: 'video/mp4',
          duration: const Duration(minutes: 3),
        ),
      );
      // SetURI immediately followed by Play must launch a single player,
      // even while the first page is waiting for its frame.
      await client.play();
      expect(launched.single.uri, uri);
      expect(launched.single.title, '测试视频');

      service.attach(target);
      service.report(
        DlnaTransport.playing,
        const Duration(seconds: 42),
        const Duration(minutes: 3),
      );
      expect(await client.transportState(), RendererTransport.playing);
      final position = await client.positionInfo();
      expect(position.position, const Duration(seconds: 42));
      expect(position.duration, const Duration(minutes: 3));
      expect(position.uri, uri.toString());

      await client.pause();
      await client.seek(const Duration(minutes: 1, seconds: 5));
      await client.setVolume(40);
      expect(await client.volume(), 40);
      await client.setMuted(true);
      expect(await client.muted(), isTrue);
      expect(await client.volume(), 40);
      await client.setMuted(false);
      expect(await client.muted(), isFalse);
      await client.stop();
      expect(target.calls, [
        'volume 1.0',
        'pause',
        'seek 65',
        'volume 0.4',
        'volume 0.0',
        'volume 0.4',
        'stop',
      ]);
    });

    test('rejects images and unknown actions', () async {
      final image = Uri.parse('http://192.168.1.20/a.jpg');
      final metadata =
          '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
          'xmlns:dc="http://purl.org/dc/elements/1.1/" '
          'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
          '<item id="1" parentID="0" restricted="1"><dc:title>a</dc:title>'
          '<upnp:class>object.item.imageItem.photo</upnp:class>'
          '<res protocolInfo="http-get:*:image/jpeg:*">$image</res>'
          '</item></DIDL-Lite>';
      await expectLater(
        client.setUri(image, metadata),
        throwsA(isA<UpnpFault>().having((f) => f.code, 'code', 714)),
      );
      expect(launched, isEmpty);
    });

    test('accepts event subscriptions', () async {
      final http = HttpClient();
      final request = await http.openUrl(
        'SUBSCRIBE',
        Uri.parse('http://127.0.0.1:${service.port}/dlna/AVTransport/event'),
      );
      request.headers
        ..set('CALLBACK', '<http://127.0.0.1:9/notify>')
        ..set('NT', 'upnp:event')
        ..set('TIMEOUT', 'Second-300');
      final response = await request.close();
      await response.drain<void>();
      http.close(force: true);
      expect(response.statusCode, 200);
      expect(response.headers.value('SID'), startsWith('uuid:'));
      expect(response.headers.value('TIMEOUT'), 'Second-300');
    });
  });

  group('cast session', castSessionTests);
}

class _EmbyTransport implements EmbyTransport {
  final requests = <String>[];
  final playbackRequests = <Map<String, Object?>>[];

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    requests.add('$method ${uri.path}');
    if (uri.path.endsWith('/PlaybackInfo') && body != null) {
      playbackRequests.add(
        jsonDecode(utf8.decode(body)) as Map<String, Object?>,
      );
    }
    final payload = uri.path.endsWith('/PlaybackInfo')
        ? {
            'PlaySessionId': 'cast-session',
            'MediaSources': [
              {
                'Id': 'source',
                'Container': 'mkv',
                'SupportsDirectPlay': true,
                'SupportsTranscoding': true,
                'TranscodingUrl':
                    '/Videos/movie/stream.ts?PlaySessionId=cast-session',
                'RunTimeTicks': const Duration(minutes: 20).inMicroseconds * 10,
              },
            ],
          }
        : const <String, Object?>{};
    return EmbyTransportResponse(
      statusCode: uri.path.contains('/Sessions/') ? 204 : 200,
      headers: const {},
      body: Uint8List.fromList(utf8.encode(jsonEncode(payload))),
    );
  }

  @override
  void close() {}
}

void castSessionTests() {
  test(
    'Maokai LAN cast reads bytes via the TV route without sharing credentials',
    () async {
      final service = DlnaRendererService.instance;
      await service.start(name: 'TV', udn: 'uuid:tv-proxy', advertise: false);
      addTearDown(service.stop);
      service.launcher = (_) async {};
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final location = Uri.parse(
        'http://127.0.0.1:${service.port}/dlna/description.xml',
      );
      final description = await (await (await http.getUrl(
        location,
      )).close()).transform(utf8.decoder).join();
      final device = parseDeviceDescription(description, location);
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxy.close(force: true));
      final reads = <Uri>[];
      proxy.listen((request) async {
        reads.add(request.uri);
        expect(request.headers.value('X-Emby-Token'), 'tv-credential');
        expect(request.headers.value('Range'), 'bytes=0-3');
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set('Content-Range', 'bytes 0-3/4');
        request.response.add([1, 2, 3, 4]);
        await request.response.close();
      });

      EmbyAccount account(String id, EmbyRoute route) => EmbyAccount(
        serverId: 'shared-server',
        userId: 'user',
        serverName: 'Emby',
        userName: 'viewer',
        token: '$id-credential',
        deviceId: id,
        route: route,
      );
      final tv =
          AppController(EmbyApi(), EmbyStore(executor: NativeDatabase.memory()))
            ..account = account(
              'tv',
              EmbyRoute(
                baseUri: Uri.parse('http://tv.invalid/emby/'),
                proxy: EmbyProxy(host: '127.0.0.1', port: proxy.port),
              ),
            );
      addTearDown(tv.dispose);
      final cipher = EmbyAccountCipher(List.filled(32, 7));
      final other = EmbyAccountCipher(List.filled(32, 8));
      addTearDown(cipher.dispose);
      addTearDown(other.dispose);
      final sender = DlnaCastSession(
        api: EmbyApi(transport: _EmbyTransport()),
        store: tv.store,
        account: account(
          'phone',
          EmbyRoute(baseUri: Uri.parse('https://phone.invalid/emby/')),
        ),
        device: device,
        sealCast: cipher.sealCast,
        item: const EmbyItem(id: 'movie', name: '电影', type: 'Movie'),
      );
      addTearDown(sender.dispose);
      await sender.begin();
      expect(sender.error, isNull);
      final media = service.media!;
      expect(media.uri.host, '127.0.0.1');
      expect(media.metadata, isNot(contains('credential')));
      expect(media.metadata, isNot(contains('phone.invalid')));
      final ref = media.item!.castReference!;
      final resolved = await resolveDlnaSource(
        media,
        udn: service.udn,
        controller: tv,
        openCast: cipher.openCast,
      );
      expect(resolved.url.host, 'tv.invalid');
      expect(resolved.url.queryParameters['DeviceId'], 'tv');
      expect(resolved.url.queryParameters['MediaSourceId'], 'source');
      final playback = DesktopMediaSource(
        route: resolved.route!,
        headers: resolved.headers,
      );
      await playback.start();
      addTearDown(playback.close);
      final request = await http.getUrl(playback.expose(resolved.url));
      request.headers.set('Range', 'bytes=0-3');
      final response = await request.close();
      expect(response.statusCode, 206);
      expect(await response.expand((chunk) => chunk).toList(), [1, 2, 3, 4]);
      expect(reads.single.host, 'tv.invalid');
      expect(reads.single.path, '/emby/Videos/movie/stream');

      final payload = (await cipher.openCast(ref))!;
      for (final wrong in [
        await other.openCast(ref),
        await cipher.openCast('bad'),
        {...payload, 'account': 'unknown'},
        {...payload, 'relay': 'unrelated'},
        {...payload, 'udn': 'uuid:other'},
        {...payload, 'issued': 0},
      ]) {
        final fallback = await resolveDlnaSource(
          media,
          udn: service.udn,
          controller: tv,
          openCast: (_) async => wrong,
        );
        expect(fallback.url, media.uri);
        expect(fallback.headers, isEmpty);
        expect(fallback.route?.proxy, isNull);
      }
      await sender.setMode(DlnaCastMode.relay);
      expect(service.media!.item!.castReference, isNull);
      await sender.stop();
    },
  );

  test(
    'public DLNA links use the receiver proxy and LAN relays bypass it',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = GlobalProxySettings();
      addTearDown(settings.dispose);
      const selected = EmbyProxy(host: 'server-proxy.invalid', port: 8000);
      const global = EmbyProxy(host: 'global.invalid', port: 9000);
      final tv =
          AppController(EmbyApi(), EmbyStore(executor: NativeDatabase.memory()))
            ..account = EmbyAccount(
              serverId: 's',
              userId: 'u',
              serverName: 'Emby',
              userName: 'viewer',
              token: 'tv-secret',
              deviceId: 'tv',
              route: EmbyRoute(
                baseUri: Uri.parse('https://example.org/emby/'),
                proxy: selected,
              ),
            );
      addTearDown(tv.dispose);
      Future<DirectMedia> open(String host, [String path = 'emby']) =>
          resolveDlnaSource(
            DlnaMedia(
              uri: Uri.parse('https://$host/$path/index.m3u8'),
              metadata: '',
            ),
            udn: 'uuid:tv',
            controller: tv,
            proxy: settings,
          );
      expect((await open('example.org')).route?.proxy, same(selected));
      expect((await open('example.org', 'elsewhere')).route?.proxy, isNull);
      expect((await open('unknown.invalid')).route?.proxy, isNull);
      await settings.save(global, enabled: true);
      for (final host in ['example.org', 'unrelated.invalid', '8.8.8.8']) {
        final media = await open(host);
        expect(media.route?.proxy, same(global));
        expect(media.url.host, host);
        expect(media.headers, isEmpty);
        expect(media.hls && media.useRelay, isTrue);
      }
      for (final host in [
        '192.168.5.3',
        '10.0.0.2',
        '172.18.1.1',
        '127.0.0.1',
        '[::1]',
        '[fd00::1]',
        'phone.local',
        'nas',
        'localhost',
      ]) {
        final media = await open(host);
        expect(media.route?.proxy, isNull, reason: host);
        expect(media.useRelay, isFalse, reason: host);
      }
    },
  );

  test(
    'local cast offers a fresh MPEG-TS URL on seek and releases it on stop',
    () async {
      final service = DlnaRendererService.instance;
      await service.start(name: 'TV', udn: 'uuid:local-tv', advertise: false);
      service.launcher = (_) async {};
      addTearDown(service.stop);
      final store = EmbyStore(executor: NativeDatabase.memory());
      addTearDown(store.close);
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final location = Uri.parse(
        'http://127.0.0.1:${service.port}/dlna/description.xml',
      );
      final description = await (await (await http.getUrl(
        location,
      )).close()).transform(utf8.decoder).join();
      final transport = _EmbyTransport();
      final session = DlnaCastSession(
        api: EmbyApi(transport: transport),
        store: store,
        device: parseDeviceDescription(description, location),
        account: EmbyAccount(
          serverId: 'server',
          userId: 'user',
          serverName: 'Emby',
          userName: 'viewer',
          token: 'test-token',
          deviceId: 'device',
          route: EmbyRoute(baseUri: Uri.parse('http://emby.test')),
        ),
        item: const EmbyItem(id: 'movie', name: '电影', type: 'Movie'),
        mode: DlnaCastMode.localTranscode,
        findTranscoder: () async => '/missing-test-transcoder',
      );
      addTearDown(session.dispose);

      await session.begin(start: const Duration(seconds: 3));
      expect(session.error, isNull);
      expect(session.transcoding, isTrue);
      expect(transport.playbackRequests.single['EnableTranscoding'], isFalse);
      final first = service.media!.uri;
      expect(first.host, '127.0.0.1');
      expect(first.path, endsWith('/stream.ts'));
      expect(service.media!.metadata, contains('DLNA.ORG_OP=00;DLNA.ORG_CI=1'));
      final header = await (await http.headUrl(first)).close();
      expect(header.statusCode, HttpStatus.ok);
      expect(header.headers.contentType?.mimeType, 'video/mp2t');
      await header.drain<void>();

      await session.seek(const Duration(seconds: 5));
      expect(session.error, isNull);
      expect(session.position, const Duration(seconds: 5));
      final second = service.media!.uri;
      expect(second, isNot(first));
      await expectLater(http.headUrl(first), throwsA(isA<SocketException>()));

      await session.stop();
      await expectLater(http.headUrl(second), throwsA(isA<SocketException>()));
    },
  );

  test('advertises a reachable IPv4 relay to a local renderer', () async {
    final service = DlnaRendererService.instance;
    await service.start(name: 'TV', udn: 'uuid:relay-tv', advertise: false);
    addTearDown(service.stop);
    service.launcher = (_) async {};
    final store = EmbyStore(executor: NativeDatabase.memory());
    addTearDown(store.close);
    final account = EmbyAccount(
      serverId: 'server',
      userId: 'user',
      serverName: 'Emby',
      userName: 'viewer',
      token: 'secret-token',
      route: EmbyRoute(baseUri: Uri.parse('https://emby.test/emby')),
      deviceId: 'device',
    );
    final device = UpnpDevice(
      location: Uri.parse('http://[::1]:${service.port}/dlna/description.xml'),
      udn: 'uuid:relay-tv',
      deviceType: mediaRendererType,
      friendlyName: 'TV',
      services: [
        UpnpService(
          type: avTransportType,
          controlUrl: Uri.parse(
            'http://127.0.0.1:${service.port}/dlna/AVTransport/control',
          ),
          eventUrl: null,
        ),
      ],
    );
    final session = DlnaCastSession(
      api: EmbyApi(transport: _EmbyTransport()),
      store: store,
      account: account,
      device: device,
      item: const EmbyItem(id: 'movie', name: '电影', type: 'Movie'),
    );
    addTearDown(session.dispose);

    await session.begin(start: Duration.zero);

    expect(session.error, isNull);
    expect(session.viaRelay, isTrue);
    expect(service.media?.uri.host, InternetAddress.loopbackIPv4.address);
  });

  test('casts an Emby title to a renderer and reports progress', () async {
    final service = DlnaRendererService.instance;
    final target = _Target();
    final transport = _EmbyTransport();
    final store = EmbyStore(executor: NativeDatabase.memory());
    final account = EmbyAccount(
      serverId: 'server',
      userId: 'user',
      serverName: 'Emby',
      userName: 'viewer',
      token: 'secret-token',
      route: EmbyRoute(baseUri: Uri.parse('http://emby.local:8096/emby')),
      deviceId: 'device',
    );
    DlnaMedia? cast;
    service.launcher = (media) async {
      cast = media;
      service.attach(target);
      service.report(
        DlnaTransport.playing,
        const Duration(seconds: 1),
        const Duration(minutes: 20),
      );
    };
    await service.start(name: 'TV', udn: 'uuid:tv', advertise: false);
    final location = Uri.parse(
      'http://127.0.0.1:${service.port}/dlna/description.xml',
    );
    final http = HttpClient();
    final body = await (await (await http.getUrl(
      location,
    )).close()).transform(utf8.decoder).join();
    http.close();
    final session = DlnaCastSession(
      api: EmbyApi(transport: transport),
      store: store,
      account: account,
      device: parseDeviceDescription(body, location),
      item: const EmbyItem(id: 'movie', name: '电影', type: 'Movie'),
    );
    addTearDown(() async {
      session.dispose();
      service.detach(target);
      await service.stop();
      await store.close();
    });

    final client = DlnaRendererClient(session.device);
    addTearDown(client.close);
    await client.setVolume(41);
    await client.setMuted(true);
    await session.begin(start: const Duration(seconds: 30));
    expect(session.viaRelay, isFalse);
    final uri = cast!.uri;
    expect(uri.path, '/emby/Videos/movie/stream.mkv');
    expect(uri.queryParameters['api_key'], 'secret-token');
    expect(uri.queryParameters['MediaSourceId'], 'source');
    expect(cast!.item?.title, '电影');

    // The poll sees PLAYING, reports the start to Emby and seeks to resume.
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(session.phase, CastPhase.playing);
    expect(session.volume, 41);
    expect(session.remoteState.volume, 0);
    expect(await client.muted(), isTrue);
    await session.setVolume(56);
    expect(await client.muted(), isFalse);
    expect(await client.volume(), 56);
    expect(session.remoteState.volume, 56);
    expect(target.calls, contains('volume 0.56'));
    expect(target.calls, contains('seek 30'));
    expect(transport.requests, contains('POST /emby/Sessions/Playing'));

    await session.pause();
    await session.setMode(DlnaCastMode.relay);
    expect(session.viaRelay, isTrue);
    expect(service.media?.uri.host, '127.0.0.1');
    expect(service.media?.uri.queryParameters, isEmpty);
    await session.setMode(DlnaCastMode.serverCompatible);
    expect(session.error, isNull);
    expect(session.transcoding, isTrue);
    expect(transport.playbackRequests.last['AllowAudioStreamCopy'], isFalse);
    expect(transport.playbackRequests.last['EnableDirectPlay'], isFalse);
    expect(service.media!.uri.path, endsWith('stream.ts'));
    await session.stop();
    expect(target.calls, containsAllInOrder(['pause', 'stop']));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(transport.requests, contains('POST /emby/Sessions/Playing/Stopped'));
  });
}
