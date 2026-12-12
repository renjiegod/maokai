import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Local-network helpers for discovery and streaming.
class LanNetwork {
  LanNetwork._();

  static const _channel = MethodChannel('maokai/dlna');
  static int _multicastHolds = 0;

  /// Android drops multicast packets unless the app holds a multicast lock.
  static Future<void> acquireMulticast() async {
    if (!Platform.isAndroid) return;
    _multicastHolds++;
    if (_multicastHolds > 1) return;
    try {
      await _channel.invokeMethod<void>('acquireMulticastLock');
    } on PlatformException catch (error) {
      debugPrint('DLNA multicast lock unavailable: ${error.code}');
    } on MissingPluginException {
      // Tests and older embeddings run without the bridge.
    }
  }

  static Future<void> releaseMulticast() async {
    if (!Platform.isAndroid || _multicastHolds == 0) return;
    _multicastHolds--;
    if (_multicastHolds > 0) return;
    try {
      await _channel.invokeMethod<void>('releaseMulticastLock');
    } on PlatformException {
      // The lock may already be gone with the activity.
    } on MissingPluginException {
      // Tests and older embeddings run without the bridge.
    }
  }

  /// Listens on the group on Wi-Fi, Ethernet and other private interfaces.
  static Future<RawDatagramSocket> listenMulticast(
    InternetAddress group,
    int port,
  ) async {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
      reuseAddress: true,
      reusePort: Platform.isMacOS || Platform.isIOS,
    );
    try {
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
      return socket;
    } catch (_) {
      socket.close();
      rethrow;
    }
  }

  /// Private IPv4 addresses of this device, Wi-Fi and Ethernet first.
  static Future<List<InternetAddress>> addresses() async {
    final List<NetworkInterface> interfaces;
    try {
      interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
    } on SocketException {
      return const [];
    }
    int rank(NetworkInterface entry) {
      final name = entry.name.toLowerCase();
      if (name.startsWith('wlan') ||
          name.startsWith('en') ||
          name.startsWith('eth') ||
          name.contains('wi-fi') ||
          name.contains('ethernet') ||
          name.contains('以太网') ||
          name.contains('无线')) {
        return 0;
      }
      if (name.startsWith('utun') ||
          name.startsWith('tun') ||
          name.startsWith('ppp') ||
          name.contains('vpn') ||
          name.contains('docker') ||
          name.contains('vmnet') ||
          name.contains('vbox') ||
          name.startsWith('bridge') ||
          name.startsWith('rmnet') ||
          name.startsWith('ccmni')) {
        return 2;
      }
      return 1;
    }

    final sorted = [...interfaces]..sort((a, b) => rank(a) - rank(b));
    return [
      for (final entry in sorted)
        for (final address in entry.addresses)
          if (isPrivate(address)) address,
    ];
  }

  static bool isPrivate(InternetAddress address) {
    if (address.type != InternetAddressType.IPv4) return false;
    final bytes = address.rawAddress;
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168) ||
        (bytes[0] == 169 && bytes[1] == 254);
  }

  /// The local address on the same /24 as [remote], or the best guess.
  static InternetAddress? addressFor(
    InternetAddress remote,
    List<InternetAddress> candidates,
  ) {
    if (candidates.isEmpty) return null;
    final target = remote.rawAddress;
    int shared(InternetAddress local) {
      final bytes = local.rawAddress;
      var count = 0;
      for (var i = 0; i < 4 && bytes[i] == target[i]; i++) {
        count++;
      }
      return count;
    }

    var best = candidates.first;
    var score = shared(best);
    for (final candidate in candidates.skip(1)) {
      final next = shared(candidate);
      if (next > score) {
        best = candidate;
        score = next;
      }
    }
    return best;
  }

  /// Picks an IPv4 interface on this device to advertise to the renderer.
  static Future<InternetAddress?> relayAddress(String rendererHost) async {
    var renderer = InternetAddress.tryParse(rendererHost);
    if (renderer == null) {
      try {
        final resolved = await InternetAddress.lookup(
          rendererHost,
          type: InternetAddressType.IPv4,
        ).timeout(const Duration(seconds: 4), onTimeout: () => []);
        renderer = resolved.firstOrNull;
      } on SocketException {
        // Fall back to the preferred local interface when DNS is unavailable.
      }
    }
    if (renderer?.isLoopback == true) return InternetAddress.loopbackIPv4;
    // Socket.address on an outbound Dart socket can be the peer's address.
    return addressFor(renderer ?? InternetAddress.anyIPv4, await addresses());
  }
}
