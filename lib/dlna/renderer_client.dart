import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'network.dart';
import 'upnp.dart';

Future<String> _httpText(
  HttpClient client,
  String method,
  Uri uri, {
  Map<String, String> headers = const {},
  String? body,
  Duration timeout = const Duration(seconds: 6),
}) async {
  final request = await client.openUrl(method, uri).timeout(timeout);
  request.followRedirects = true;
  headers.forEach(request.headers.set);
  if (body != null) {
    final bytes = utf8.encode(body);
    request.contentLength = bytes.length;
    request.add(bytes);
  }
  final response = await request.close().timeout(timeout);
  final text = await response.transform(utf8.decoder).join().timeout(timeout);
  if (response.statusCode >= 400) {
    if (text.contains('Fault')) {
      SoapCall.parse(text); // Throws the UpnpFault.
    }
    throw HttpException('HTTP ${response.statusCode}', uri: uri);
  }
  return text;
}

HttpClient _client() => HttpClient()
  ..findProxy = ((_) => 'DIRECT')
  ..connectionTimeout = const Duration(seconds: 5)
  ..userAgent = 'Maokai/1.0 UPnP/1.0 DLNADOC/1.50';

/// Finds DLNA media renderers (TVs, boxes, speakers) on the local network.
class DlnaDiscovery extends ChangeNotifier {
  DlnaDiscovery();

  /// Hides this device's own renderer from the list.
  String? Function()? ignoreUdn;

  static final instance = DlnaDiscovery();

  final _found = <String, UpnpDevice>{};
  final _pending = <String>{};
  bool _scanning = false;
  String? error;
  int _scan = 0;

  bool get scanning => _scanning;

  List<UpnpDevice> get renderers =>
      _found.values.toList()
        ..sort((a, b) => a.friendlyName.compareTo(b.friendlyName));

  /// Sends SSDP searches and collects answers for [window].
  Future<void> scan({Duration window = const Duration(seconds: 4)}) async {
    if (_scanning) return;
    final scan = ++_scan;
    // A renderer can disappear or change its control port between openings.
    _found.clear();
    _scanning = true;
    error = null;
    notifyListeners();
    final sockets = <RawDatagramSocket>[];
    final client = _client();
    await LanNetwork.acquireMulticast();
    try {
      final addresses = await LanNetwork.addresses();
      final binds = addresses.isEmpty ? [InternetAddress.anyIPv4] : addresses;
      for (final address in binds) {
        try {
          final socket = await RawDatagramSocket.bind(address, 0);
          socket.multicastHops = 4;
          sockets.add(socket);
          socket.listen((event) {
            if (event != RawSocketEvent.read) return;
            final datagram = socket.receive();
            if (datagram == null) return;
            final message = SsdpMessage.parse(
              utf8.decode(datagram.data, allowMalformed: true),
            );
            final location = message?['LOCATION'];
            if (message == null || !message.isResponse || location == null) {
              return;
            }
            unawaited(_describe(client, location, scan));
          });
        } on SocketException catch (failure) {
          debugPrint('DLNA search bind ${address.address}: $failure');
        }
      }
      if (sockets.isEmpty) {
        error = '无法在局域网上搜索设备。请确认已连接 Wi-Fi 或有线网络。';
        return;
      }
      final group = InternetAddress(ssdpGroup);
      for (var round = 0; round < 3 && scan == _scan; round++) {
        for (final target in const [
          mediaRendererType,
          avTransportType,
          'ssdp:all',
        ]) {
          final packet = utf8.encode(ssdpSearch(target));
          for (final socket in sockets) {
            try {
              socket.send(packet, group, ssdpPort);
            } on SocketException {
              // An interface may have gone down between rounds.
            }
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }
      await Future<void>.delayed(window - const Duration(milliseconds: 2100));
    } finally {
      for (final socket in sockets) {
        socket.close();
      }
      // Let in-flight description requests finish before closing.
      Timer(const Duration(seconds: 5), () => client.close(force: true));
      await LanNetwork.releaseMulticast();
      if (scan == _scan) {
        _scanning = false;
        notifyListeners();
      }
    }
  }

  Future<void> _describe(HttpClient client, String location, int scan) async {
    final uri = Uri.tryParse(location);
    if (uri == null ||
        !uri.hasAuthority ||
        _pending.contains(location) ||
        _found.values.any((device) => device.location == uri)) {
      return;
    }
    _pending.add(location);
    try {
      final text = await _httpText(client, 'GET', uri);
      if (scan != _scan) return;
      final device = parseDeviceDescription(text, uri);
      if (!device.isRenderer || device.udn == ignoreUdn?.call()) return;
      _found[device.udn] = device;
      notifyListeners();
    } catch (failure) {
      debugPrint('DLNA description $location: $failure');
    } finally {
      _pending.remove(location);
    }
  }

  void forget(UpnpDevice device) {
    if (_found.remove(device.udn) != null) notifyListeners();
  }
}

enum RendererTransport { stopped, playing, paused, transitioning, noMedia }

RendererTransport parseTransportState(String? value) =>
    switch (value?.trim().toUpperCase()) {
      'PLAYING' => RendererTransport.playing,
      'PAUSED_PLAYBACK' || 'PAUSED_RECORDING' => RendererTransport.paused,
      'TRANSITIONING' => RendererTransport.transitioning,
      'NO_MEDIA_PRESENT' => RendererTransport.noMedia,
      _ => RendererTransport.stopped,
    };

/// SOAP control of one DLNA renderer.
class DlnaRendererClient {
  DlnaRendererClient(this.device) : _http = _client();

  final UpnpDevice device;
  final HttpClient _http;

  UpnpService get _transport {
    final service = device.service(avTransportType);
    if (service == null) {
      throw const UpnpFault(401, '设备不支持 AVTransport。');
    }
    return service;
  }

  Future<SoapCall> _invoke(
    UpnpService service,
    String action,
    Map<String, String> arguments,
  ) async {
    final text = await _httpText(
      _http,
      'POST',
      service.controlUrl,
      headers: {
        'Content-Type': 'text/xml; charset="utf-8"',
        'SOAPACTION': '"${service.type}#$action"',
      },
      body: soapEnvelope(service.type, action, arguments),
    );
    return text.trim().isEmpty
        ? SoapCall('${action}Response', const {})
        : SoapCall.parse(text);
  }

  Future<SoapCall> _av(String action, [Map<String, String> args = const {}]) =>
      _invoke(_transport, action, {'InstanceID': '0', ...args});

  Future<void> setUri(Uri uri, String metadata) => _av('SetAVTransportURI', {
    'CurrentURI': uri.toString(),
    'CurrentURIMetaData': metadata,
  });

  Future<void> play() => _av('Play', {'Speed': '1'});
  Future<void> pause() => _av('Pause');
  Future<void> stop() => _av('Stop');

  Future<void> seek(Duration position) =>
      _av('Seek', {'Unit': 'REL_TIME', 'Target': formatUpnpTime(position)});

  Future<({Duration position, Duration? duration, String? uri})>
  positionInfo() async {
    final result = await _av('GetPositionInfo');
    return (
      position:
          parseUpnpTime(result['RelTime']) ??
          parseUpnpTime(result['AbsTime']) ??
          Duration.zero,
      duration: parseUpnpTime(result['TrackDuration']),
      uri: result['TrackURI'],
    );
  }

  Future<RendererTransport> transportState() async {
    final result = await _av('GetTransportInfo');
    return parseTransportState(result['CurrentTransportState']);
  }

  Future<int?> volume() async {
    final service = device.service(renderingControlType);
    if (service == null) return null;
    final result = await _invoke(service, 'GetVolume', {
      'InstanceID': '0',
      'Channel': 'Master',
    });
    return int.tryParse(result['CurrentVolume']?.trim() ?? '');
  }

  Future<bool?> muted() async {
    final service = device.service(renderingControlType);
    if (service == null) return null;
    final result = await _invoke(service, 'GetMute', {
      'InstanceID': '0',
      'Channel': 'Master',
    });
    return switch (result['CurrentMute']?.trim().toLowerCase()) {
      '1' || 'true' || 'yes' => true,
      '0' || 'false' || 'no' => false,
      _ => null,
    };
  }

  Future<void> setMuted(bool value) async {
    final service = device.service(renderingControlType);
    if (service == null) return;
    await _invoke(service, 'SetMute', {
      'InstanceID': '0',
      'Channel': 'Master',
      'DesiredMute': value ? '1' : '0',
    });
  }

  Future<void> setVolume(int value) async {
    final service = device.service(renderingControlType);
    if (service == null) return;
    await _invoke(service, 'SetVolume', {
      'InstanceID': '0',
      'Channel': 'Master',
      'DesiredVolume': value.clamp(0, 100).toString(),
    });
  }

  void close() => _http.close(force: true);
}
