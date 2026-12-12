import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../dlna/network.dart';
import 'discovery.dart';
import 'pairing_store.dart';
import 'share_server.dart';

String nearbyProxyLabel(NearbyDevice device) =>
    '${device.name} · ${device.id!.substring(28).toUpperCase()}';

/// Advertises the address of a proxy already listening on this computer.
class NearbyProxySharing extends ChangeNotifier {
  NearbyProxySharing._();

  static final instance = NearbyProxySharing._();
  static const _portKey = 'nearby_proxy_port';

  late final _preferences = SharedPreferencesAsync();
  final _pairings = NearbyPairingStore();
  final _kind = NearbyDeviceKind.current(television: false);
  NearbyShareIdentity? _identity;
  NearbyShareServer? _server;
  NearbyAnnouncement? _announcement;
  List<InternetAddress> _boundAddresses = const [];
  Timer? _timer;
  Future<void> _work = Future.value();
  int? _port;
  bool _loaded = false;

  int? get port => _port;
  bool get loaded => _loaded;
  bool get online => _announcement != null;
  List<NearbyProxyRequest> get requests => _server?.proxyRequests ?? const [];

  void decide(NearbyProxyRequest request, {required bool allowed}) {
    _server?.decideProxyRequest(request, allowed: allowed);
  }

  String? get name {
    final id = _identity?.id;
    return id == null
        ? null
        : '${_kind.label} · ${id.substring(28).toUpperCase()}';
  }

  Future<void> start() => _serial(() async {
    try {
      final saved = await _preferences.getInt(_portKey);
      _port = saved != null && saved > 0 && saved <= 65535 ? saved : null;
    } catch (_) {
      // Stay off when the opt-in preference cannot be read.
      _port = null;
    }
    _loaded = true;
    notifyListeners();
    _schedule();
    await _refresh();
  });

  Future<void> setPort(int? port) => _serial(() async {
    if (_port == port) return;
    if (port != null) RangeError.checkValueInInterval(port, 1, 65535);
    if (port == null) {
      await _preferences.remove(_portKey);
    } else {
      await _preferences.setInt(_portKey, port);
    }
    await _close();
    _port = port;
    notifyListeners();
    _schedule();
    await _refresh();
  });

  void _schedule() {
    _timer?.cancel();
    if (_port != null) {
      _timer = Timer.periodic(const Duration(seconds: 5), (_) {
        unawaited(_serial(_refresh));
      });
    }
  }

  Future<void> _refresh() async {
    final port = _port;
    if (port == null) return;
    final addresses = await LanNetwork.addresses();
    if (listEquals(_boundAddresses, addresses) && _announcement != null) {
      return;
    }
    final wasOnline = _announcement != null;
    await _close();
    if (addresses.isNotEmpty) {
      try {
        final identity = _identity ??= await _pairings.shareIdentity(
          _kind,
          proxy: true,
        );
        final server = _server = await NearbyShareServer.startProxy(
          addresses,
          identity: identity,
          proxyPort: port,
          onRequestsChanged: notifyListeners,
        );
        _announcement = await NearbyAnnouncement.start(
          port: server.port,
          kind: _kind,
          id: identity.id,
          proxy: true,
        );
        _boundAddresses = addresses;
        if (_announcement == null) await _close();
      } on Exception {
        await _close();
      }
    }
    if (wasOnline != (_announcement != null)) notifyListeners();
  }

  Future<void> stop() => _serial(() async {
    _timer?.cancel();
    await _close();
  });

  Future<void> _close() async {
    final announcement = _announcement;
    final server = _server;
    _announcement = null;
    _server = null;
    await Future.wait([
      if (announcement != null) announcement.close(),
      if (server != null) server.close(),
    ]);
  }

  Future<void> _serial(Future<void> Function() action) {
    final result = _work.then((_) => action());
    _work = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}
