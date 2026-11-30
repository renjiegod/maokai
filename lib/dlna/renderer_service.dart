import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'network.dart';
import 'scpd.dart';
import 'upnp.dart';

/// What a DLNA controller asked this device to play.
class DlnaMedia {
  const DlnaMedia({required this.uri, required this.metadata, this.item});

  final Uri uri;
  final String metadata;
  final DidlItem? item;

  String get title {
    final name = item?.title;
    if (name != null && name.isNotEmpty) return name;
    final last = uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
    return last == null ? uri.host : Uri.decodeComponent(last);
  }

  bool get hls =>
      uri.path.toLowerCase().endsWith('.m3u8') ||
      (item?.mimeType?.contains('mpegurl') ?? false);

  bool get audioOnly => item?.isAudio == true && item?.isVideo != true;
}

enum DlnaTransport { noMedia, stopped, playing, paused, transitioning }

extension on DlnaTransport {
  String get upnp => switch (this) {
    DlnaTransport.noMedia => 'NO_MEDIA_PRESENT',
    DlnaTransport.stopped => 'STOPPED',
    DlnaTransport.playing => 'PLAYING',
    DlnaTransport.paused => 'PAUSED_PLAYBACK',
    DlnaTransport.transitioning => 'TRANSITIONING',
  };
}

/// The player that shows what controllers send; the DLNA player page.
abstract interface class DlnaPlaybackTarget {
  Future<void> load(DlnaMedia media);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setVolume(double value);

  /// Ends playback and closes the player.
  Future<void> stop();
}

typedef DlnaLauncher = Future<void> Function(DlnaMedia media);

class _Subscriber {
  _Subscriber(this.service, this.callbacks, this.expires);

  final String service;
  final List<Uri> callbacks;
  DateTime expires;
  int sequence = 0;
}

/// Makes this device a DLNA media renderer (DMR) that phones and other apps
/// can cast video to.
class DlnaRendererService extends ChangeNotifier {
  DlnaRendererService._();

  static final instance = DlnaRendererService._();

  static const _server = 'Maokai/1.0 UPnP/1.0 DLNADOC/1.50';
  static const _services = {
    'AVTransport': avTransportType,
    'RenderingControl': renderingControlType,
    'ConnectionManager': connectionManagerType,
  };

  HttpServer? _http;
  RawDatagramSocket? _ssdp;
  Timer? _announce;
  String _udn = '';
  String _name = 'Maokai';
  bool _running = false;
  bool _advertising = false;
  String? error;

  /// Opens the DLNA player page; set by the app once the navigator exists.
  DlnaLauncher? launcher;
  DlnaPlaybackTarget? _target;

  DlnaMedia? _media;
  DlnaTransport _transport = DlnaTransport.noMedia;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  int _volume = 100;
  bool _muted = false;
  final _subscribers = <String, _Subscriber>{};
  final _random = Random();
  late final HttpClient _events = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 3);

  bool get running => _running;
  String get name => _name;
  String get udn => _udn;
  DlnaMedia? get media => _media;
  int get volume => _volume;
  bool get muted => _muted;

  /// The HTTP port of the device description and control endpoints.
  int? get port => _http?.port;

  /// Starts the renderer. Without [advertise] it only answers HTTP, which
  /// tests use to stay off the local network.
  Future<void> start({
    required String name,
    required String udn,
    bool advertise = true,
  }) async {
    if (_running && name == _name && udn == _udn) return;
    if (_running) await stop();
    _name = name;
    _udn = udn;
    error = null;
    _advertising = advertise;
    try {
      _http = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      _http!.listen((request) => unawaited(_handle(request)));
      _running = true;
      if (advertise) {
        await LanNetwork.acquireMulticast();
        await _listenSsdp();
        unawaited(_notifyAll(alive: true));
        _announce = Timer.periodic(
          const Duration(seconds: 60),
          (_) => unawaited(_notifyAll(alive: true)),
        );
      }
    } catch (failure) {
      error = '无法开启 DLNA 接收：$failure';
      _running = false;
      _announce?.cancel();
      await _http?.close(force: true);
      _http = null;
      _ssdp?.close();
      _ssdp = null;
      if (advertise) await LanNetwork.releaseMulticast();
    }
    notifyListeners();
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    _announce?.cancel();
    _announce = null;
    if (_advertising) await _notifyAll(alive: false);
    _ssdp?.close();
    _ssdp = null;
    await _http?.close(force: true);
    _http = null;
    _subscribers.clear();
    if (_advertising) await LanNetwork.releaseMulticast();
    _media = null;
    _transport = DlnaTransport.noMedia;
    final target = _target;
    if (target != null) unawaited(target.stop());
    notifyListeners();
  }

  // ---- player bridge ----

  void attach(DlnaPlaybackTarget target) {
    _target = target;
    unawaited(target.setVolume(_muted ? 0 : _volume / 100));
  }

  void detach(DlnaPlaybackTarget target) {
    if (!identical(_target, target)) return;
    _target = null;
    _setState(DlnaTransport.stopped, Duration.zero, _duration);
  }

  /// Called by the player page whenever playback changes.
  void report(DlnaTransport transport, Duration position, Duration duration) {
    _position = position;
    _duration = duration;
    if (transport != _transport) {
      _setState(transport, position, duration);
    }
  }

  void _setState(
    DlnaTransport transport,
    Duration position,
    Duration duration,
  ) {
    _transport = transport;
    _position = position;
    _duration = duration;
    _event('AVTransport', _avState());
  }

  Map<String, String> _avState() => {
    'TransportState': _transport.upnp,
    'TransportStatus': 'OK',
    'TransportPlaySpeed': '1',
    'CurrentPlayMode': 'NORMAL',
    'NumberOfTracks': _media == null ? '0' : '1',
    'CurrentTrack': _media == null ? '0' : '1',
    'AVTransportURI': _media?.uri.toString() ?? '',
    'AVTransportURIMetaData': _media?.metadata ?? '',
    'CurrentTrackURI': _media?.uri.toString() ?? '',
    'CurrentTrackMetaData': _media?.metadata ?? '',
    'CurrentTrackDuration': formatUpnpTime(_duration),
    'CurrentMediaDuration': formatUpnpTime(_duration),
    'CurrentTransportActions': _actions(),
    'PlaybackStorageMedium': 'NETWORK',
  };

  Map<String, String> _renderState() => {
    'Volume': '$_volume',
    'Mute': _muted ? '1' : '0',
  };

  String _actions() => switch (_transport) {
    DlnaTransport.playing => 'Pause,Stop,Seek',
    DlnaTransport.paused => 'Play,Stop,Seek',
    DlnaTransport.stopped => 'Play',
    DlnaTransport.transitioning => 'Stop',
    DlnaTransport.noMedia => '',
  };

  // ---- SSDP ----

  Future<void> _listenSsdp() async {
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        ssdpPort,
        reuseAddress: true,
        reusePort: Platform.isMacOS || Platform.isIOS,
      );
      final group = InternetAddress(ssdpGroup);
      var joined = false;
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        );
        for (final entry in interfaces) {
          if (!entry.addresses.any(LanNetwork.isPrivate)) continue;
          try {
            socket.joinMulticast(group, entry);
            joined = true;
          } on OSError {
            // Some virtual interfaces refuse multicast.
          }
        }
      } on SocketException {
        // Fall back to the default interface below.
      }
      if (!joined) socket.joinMulticast(group);
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = socket.receive();
        if (datagram == null) return;
        final message = SsdpMessage.parse(
          utf8.decode(datagram.data, allowMalformed: true),
        );
        if (message == null || !message.isSearch) return;
        unawaited(_answer(message, datagram.address, datagram.port));
      });
      _ssdp = socket;
    } on SocketException catch (failure) {
      // Port 1900 may be taken (e.g. Windows SSDP service). NOTIFY
      // announcements still let most controllers find this device.
      debugPrint('DLNA SSDP listen failed: $failure');
    }
  }

  List<String> get _targets => [
    'upnp:rootdevice',
    _udn,
    mediaRendererType,
    ..._services.values,
  ];

  String _usn(String target) => target == _udn ? _udn : '$_udn::$target';

  Future<Uri?> _location(InternetAddress remote) async {
    final http = _http;
    if (http == null) return null;
    final local = LanNetwork.addressFor(remote, await LanNetwork.addresses());
    if (local == null) return null;
    return Uri(
      scheme: 'http',
      host: local.address,
      port: http.port,
      path: '/dlna/description.xml',
    );
  }

  Future<void> _answer(
    SsdpMessage message,
    InternetAddress remote,
    int port,
  ) async {
    final search = message['ST'];
    if (search == null) return;
    final List<String> matches;
    if (search == 'ssdp:all') {
      matches = _targets;
    } else if (_targets.contains(search)) {
      matches = [search];
    } else {
      // Older versions of a service type also match.
      final prefix = search.replaceFirst(RegExp(r':\d+$'), ':');
      matches = _targets
          .where((target) => prefix.endsWith(':') && target.startsWith(prefix))
          .toList();
    }
    if (matches.isEmpty) return;
    final location = await _location(remote);
    if (location == null) return;
    final mx = int.tryParse(message['MX'] ?? '') ?? 1;
    await Future<void>.delayed(
      Duration(milliseconds: _random.nextInt(min(mx, 3) * 400 + 1)),
    );
    final socket = _ssdp;
    if (socket == null) return;
    for (final target in matches) {
      try {
        socket.send(
          utf8.encode(
            ssdpSearchResponse(
              target: target,
              usn: _usn(target),
              location: location,
              server: _server,
            ),
          ),
          remote,
          port,
        );
      } on SocketException {
        return;
      }
    }
  }

  Future<void> _notifyAll({required bool alive}) async {
    final http = _http;
    if (http == null) return;
    final group = InternetAddress(ssdpGroup);
    for (final address in await LanNetwork.addresses()) {
      RawDatagramSocket? socket;
      try {
        socket = await RawDatagramSocket.bind(address, 0);
        socket.multicastHops = 4;
        final location = Uri(
          scheme: 'http',
          host: address.address,
          port: http.port,
          path: '/dlna/description.xml',
        );
        for (var round = 0; round < 2; round++) {
          for (final target in _targets) {
            socket.send(
              utf8.encode(
                ssdpNotify(
                  target: target,
                  usn: _usn(target),
                  alive: alive,
                  location: location,
                  server: _server,
                ),
              ),
              group,
              ssdpPort,
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
      } on SocketException catch (failure) {
        debugPrint('DLNA notify on ${address.address}: $failure');
      } finally {
        socket?.close();
      }
    }
  }

  // ---- HTTP ----

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set('Server', _server);
    final path = request.uri.path;
    try {
      if (request.method == 'GET' && path == '/dlna/description.xml') {
        _xml(response, deviceDescription(name: _name, udn: _udn));
      } else if (request.method == 'GET' &&
          path.startsWith('/dlna/') &&
          path.endsWith('.xml')) {
        final service = path.substring(6, path.length - 4);
        final scpd = serviceDescription(service);
        if (scpd == null) {
          response.statusCode = HttpStatus.notFound;
        } else {
          _xml(response, scpd);
        }
      } else if (request.method == 'POST' && path.endsWith('/control')) {
        await _control(request, path.split('/')[2]);
      } else if (request.method == 'SUBSCRIBE' && path.endsWith('/event')) {
        _subscribe(request, path.split('/')[2]);
      } else if (request.method == 'UNSUBSCRIBE' && path.endsWith('/event')) {
        final sid = request.headers.value('SID');
        if (sid == null || _subscribers.remove(sid) == null) {
          response.statusCode = HttpStatus.preconditionFailed;
        }
      } else {
        response.statusCode = HttpStatus.notFound;
      }
    } catch (failure) {
      debugPrint('DLNA request $path failed: $failure');
      try {
        response.statusCode = HttpStatus.internalServerError;
      } catch (_) {}
    }
    await response.close();
  }

  void _xml(HttpResponse response, String body, {int status = 200}) {
    response.statusCode = status;
    response.headers.contentType = ContentType('text', 'xml', charset: 'utf-8');
    response.write(body);
  }

  Future<void> _control(HttpRequest request, String service) async {
    final type = _services[service];
    if (type == null) {
      request.response.statusCode = HttpStatus.notFound;
      return;
    }
    final text = await utf8.decoder.bind(request).join();
    SoapCall call;
    try {
      call = SoapCall.parse(text);
    } on FormatException {
      _xml(request.response, soapFault(401, 'Invalid Action'), status: 500);
      return;
    }
    try {
      final result = await _dispatch(service, call);
      _xml(
        request.response,
        soapEnvelope(type, call.action, result, response: true),
      );
    } on UpnpFault catch (fault) {
      _xml(
        request.response,
        soapFault(fault.code, fault.description ?? 'Action Failed'),
        status: 500,
      );
    }
  }

  Future<Map<String, String>> _dispatch(String service, SoapCall call) async {
    switch ('$service#${call.action}') {
      case 'AVTransport#SetAVTransportURI':
        await _setUri(call['CurrentURI'], call['CurrentURIMetaData']);
        return const {};
      case 'AVTransport#SetNextAVTransportURI':
        return const {};
      case 'AVTransport#Play':
        final target = _target;
        if (target != null) {
          await target.play();
        } else if (_media != null) {
          await _launch(_media!);
        } else {
          throw const UpnpFault(701, 'Transition not available');
        }
        return const {};
      case 'AVTransport#Pause':
        await _target?.pause();
        return const {};
      case 'AVTransport#Stop':
        final target = _target;
        _setState(DlnaTransport.stopped, Duration.zero, _duration);
        if (target != null) await target.stop();
        return const {};
      case 'AVTransport#Seek':
        final unit = call['Unit']?.toUpperCase();
        final position = parseUpnpTime(call['Target']);
        if ((unit != 'REL_TIME' && unit != 'ABS_TIME') || position == null) {
          throw const UpnpFault(710, 'Seek mode not supported');
        }
        final target = _target;
        if (target == null) {
          throw const UpnpFault(701, 'Transition not available');
        }
        await target.seek(position);
        _position = position;
        return const {};
      case 'AVTransport#Next' || 'AVTransport#Previous':
        return const {};
      case 'AVTransport#GetTransportInfo':
        return {
          'CurrentTransportState': _transport.upnp,
          'CurrentTransportStatus': 'OK',
          'CurrentSpeed': '1',
        };
      case 'AVTransport#GetPositionInfo':
        final uri = _media?.uri.toString() ?? '';
        return {
          'Track': _media == null ? '0' : '1',
          'TrackDuration': formatUpnpTime(_duration),
          'TrackMetaData': _media?.metadata ?? '',
          'TrackURI': uri,
          'RelTime': formatUpnpTime(_position),
          'AbsTime': formatUpnpTime(_position),
          'RelCount': '2147483647',
          'AbsCount': '2147483647',
        };
      case 'AVTransport#GetMediaInfo':
        return {
          'NrTracks': _media == null ? '0' : '1',
          'MediaDuration': formatUpnpTime(_duration),
          'CurrentURI': _media?.uri.toString() ?? '',
          'CurrentURIMetaData': _media?.metadata ?? '',
          'NextURI': '',
          'NextURIMetaData': '',
          'PlayMedium': 'NETWORK',
          'RecordMedium': 'NOT_IMPLEMENTED',
          'WriteStatus': 'NOT_IMPLEMENTED',
        };
      case 'AVTransport#GetTransportSettings':
        return {'PlayMode': 'NORMAL', 'RecQualityMode': 'NOT_IMPLEMENTED'};
      case 'AVTransport#GetDeviceCapabilities':
        return {
          'PlayMedia': 'NETWORK',
          'RecMedia': 'NOT_IMPLEMENTED',
          'RecQualityModes': 'NOT_IMPLEMENTED',
        };
      case 'AVTransport#GetCurrentTransportActions':
        return {'Actions': _actions()};
      case 'RenderingControl#GetVolume':
        return {'CurrentVolume': '$_volume'};
      case 'RenderingControl#SetVolume':
        final value = int.tryParse(call['DesiredVolume']?.trim() ?? '');
        if (value == null) throw const UpnpFault(402, 'Invalid Args');
        _volume = value.clamp(0, 100);
        _muted = false;
        await _target?.setVolume(_volume / 100);
        _event('RenderingControl', _renderState());
        notifyListeners();
        return const {};
      case 'RenderingControl#GetMute':
        return {'CurrentMute': _muted ? '1' : '0'};
      case 'RenderingControl#SetMute':
        final desired = call['DesiredMute']?.trim().toLowerCase();
        _muted = desired == '1' || desired == 'true';
        await _target?.setVolume(_muted ? 0 : _volume / 100);
        _event('RenderingControl', _renderState());
        return const {};
      case 'ConnectionManager#GetProtocolInfo':
        return {'Source': '', 'Sink': sinkProtocolInfo};
      case 'ConnectionManager#GetCurrentConnectionIDs':
        return {'ConnectionIDs': '0'};
      case 'ConnectionManager#GetCurrentConnectionInfo':
        return {
          'RcsID': '0',
          'AVTransportID': '0',
          'ProtocolInfo': '',
          'PeerConnectionManager': '',
          'PeerConnectionID': '-1',
          'Direction': 'Input',
          'Status': 'OK',
        };
    }
    throw const UpnpFault(401, 'Invalid Action');
  }

  Future<void> _setUri(String? value, String? metadata) async {
    final uri = Uri.tryParse(value?.trim() ?? '');
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const UpnpFault(716, 'Resource not found');
    }
    final item = DidlItem.parse(metadata);
    if (item != null && item.isImage) {
      throw const UpnpFault(714, 'Illegal MIME-type');
    }
    final media = DlnaMedia(uri: uri, metadata: metadata ?? '', item: item);
    _media = media;
    _position = Duration.zero;
    _duration = item?.duration ?? Duration.zero;
    _setState(DlnaTransport.transitioning, Duration.zero, _duration);
    notifyListeners();
    final target = _target;
    // Answer the controller right away; opening a stream can take a while.
    if (target != null) {
      unawaited(target.load(media).catchError(_logFailure));
    } else {
      await _launch(media);
    }
  }

  Future<void> _launch(DlnaMedia media) async {
    final launch = launcher;
    if (launch == null) throw const UpnpFault(701, 'Transition not available');
    unawaited(launch(media).catchError(_logFailure));
  }

  void _logFailure(Object failure) {
    debugPrint('DLNA playback failed: $failure');
    _setState(DlnaTransport.stopped, Duration.zero, _duration);
  }

  // ---- GENA eventing ----

  void _subscribe(HttpRequest request, String service) {
    final response = request.response;
    if (!_services.containsKey(service)) {
      response.statusCode = HttpStatus.notFound;
      return;
    }
    final timeout = RegExp(
      r'Second-(\d+)',
      caseSensitive: false,
    ).firstMatch(request.headers.value('TIMEOUT') ?? '');
    final seconds = (int.tryParse(timeout?[1] ?? '') ?? 1800).clamp(60, 3600);
    final expires = DateTime.now().add(Duration(seconds: seconds));
    final sid = request.headers.value('SID');
    if (sid != null) {
      final existing = _subscribers[sid];
      if (existing == null) {
        response.statusCode = HttpStatus.preconditionFailed;
        return;
      }
      existing.expires = expires;
      response.headers
        ..set('SID', sid)
        ..set('TIMEOUT', 'Second-$seconds');
      return;
    }
    final callbacks = RegExp(r'<([^>]+)>')
        .allMatches(request.headers.value('CALLBACK') ?? '')
        .map((match) => Uri.tryParse(match[1]!))
        .whereType<Uri>()
        .where((uri) => uri.scheme == 'http')
        .toList();
    if (callbacks.isEmpty) {
      response.statusCode = HttpStatus.preconditionFailed;
      return;
    }
    _subscribers.removeWhere((_, s) => s.expires.isBefore(DateTime.now()));
    if (_subscribers.length > 64) {
      response.statusCode = HttpStatus.serviceUnavailable;
      return;
    }
    final id = 'uuid:${const Uuid().v4()}';
    final subscriber = _Subscriber(service, callbacks, expires);
    _subscribers[id] = subscriber;
    response.headers
      ..set('SID', id)
      ..set('TIMEOUT', 'Second-$seconds');
    // The initial event must follow the subscription response.
    Timer(const Duration(milliseconds: 200), () {
      final values = switch (service) {
        'AVTransport' => _avState(),
        'RenderingControl' => _renderState(),
        _ => const <String, String>{},
      };
      if (service == 'ConnectionManager') {
        unawaited(
          _send(
            id,
            subscriber,
            _propertySet({
              'SourceProtocolInfo': '',
              'SinkProtocolInfo': sinkProtocolInfo,
              'CurrentConnectionIDs': '0',
            }),
          ),
        );
      } else {
        unawaited(_send(id, subscriber, _lastChange(service, values)));
      }
    });
  }

  String _lastChange(String service, Map<String, String> values) =>
      lastChangeEvent(
        service == 'AVTransport'
            ? avTransportEventNamespace
            : renderingControlEventNamespace,
        values,
      );

  String _propertySet(Map<String, String> values) {
    final body = StringBuffer(
      '<?xml version="1.0" encoding="utf-8"?>'
      '<e:propertyset xmlns:e="urn:schemas-upnp-org:event-1-0">',
    );
    values.forEach((key, value) {
      body.write('<e:property><$key>${xmlEscape(value)}</$key></e:property>');
    });
    body.write('</e:propertyset>');
    return body.toString();
  }

  void _event(String service, Map<String, String> values) {
    final now = DateTime.now();
    _subscribers.removeWhere((_, s) => s.expires.isBefore(now));
    final body = _lastChange(service, values);
    for (final entry in _subscribers.entries) {
      if (entry.value.service != service) continue;
      unawaited(_send(entry.key, entry.value, body));
    }
  }

  Future<void> _send(String sid, _Subscriber subscriber, String body) async {
    final sequence = subscriber.sequence;
    subscriber.sequence = sequence == 0xffffffff ? 1 : sequence + 1;
    final bytes = utf8.encode(body);
    for (final callback in subscriber.callbacks) {
      try {
        final request = await _events
            .openUrl('NOTIFY', callback)
            .timeout(const Duration(seconds: 3));
        request.headers
          ..set('Content-Type', 'text/xml; charset="utf-8"')
          ..set('NT', 'upnp:event')
          ..set('NTS', 'upnp:propchange')
          ..set('SID', sid)
          ..set('SEQ', '$sequence');
        request.contentLength = bytes.length;
        request.add(bytes);
        final response = await request.close().timeout(
          const Duration(seconds: 3),
        );
        await response.drain<void>();
        return;
      } catch (_) {
        // Try the next callback URL.
      }
    }
  }
}
