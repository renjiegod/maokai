import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../dlna/network.dart';

final _group = InternetAddress('239.255.81.71');
final _broadcast = InternetAddress('255.255.255.255');
const _discoveryPort = 39821;
const _proxyDiscoveryPort = 39822;
const _legacyPrefix = 'MAOKAI-NEARBY/1';
const _prefix = 'MAOKAI-NEARBY/2';

bool isNearbyId(Object? value) =>
    value is String && value.length == 32 && _idPattern.hasMatch(value);

final _idPattern = RegExp(r'^[0-9a-f]{32}$');

enum NearbyDeviceKind {
  mac('Mac'),
  phone('Android 手机'),
  tv('Android TV'),
  windows('Windows');

  const NearbyDeviceKind(this.label);

  final String label;

  static NearbyDeviceKind current({required bool television}) =>
      switch (Platform.operatingSystem) {
        'macos' => mac,
        'windows' => windows,
        _ => television ? tv : phone,
      };

  static NearbyDeviceKind? fromName(String value) =>
      values.where((kind) => kind.name == value).firstOrNull;
}

class NearbyDevice {
  const NearbyDevice._(this.address, this.port, this.name, {this.id});

  final InternetAddress address;
  final int port;
  final String name;
  final String? id;

  String get endpoint => '${address.address}:$port';

  static NearbyDevice? fromEndpoint(
    String text, {
    String name = '附近设备',
    String? id,
  }) {
    final parts = text.trim().split(':');
    if (parts.length != 2) return null;
    final address = InternetAddress.tryParse(parts[0]);
    final port = int.tryParse(parts[1]);
    if (address == null ||
        !LanNetwork.isPrivate(address) ||
        port == null ||
        port < 1 ||
        port > 65535) {
      return null;
    }
    return NearbyDevice._(address, port, name, id: id);
  }
}

/// Answers scans while a share is open. The packet carries no file metadata
/// or access credentials. Receivers use the packet's source address.
class NearbyAnnouncement {
  NearbyAnnouncement._(this._socket);

  final RawDatagramSocket _socket;

  static Future<NearbyAnnouncement?> start({
    required int port,
    required NearbyDeviceKind kind,
    String? id,
    bool proxy = false,
  }) async {
    await LanNetwork.acquireMulticast();
    try {
      final socket = await LanNetwork.listenMulticast(
        _group,
        proxy ? _proxyDiscoveryPort : _discoveryPort,
      );
      final query = RegExp(r'^MAOKAI-NEARBY/[12] [0-9a-f]{8}$');
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final packet = socket.receive();
        if (packet == null ||
            packet.data.length > 64 ||
            !LanNetwork.isPrivate(packet.address)) {
          return;
        }
        final message = ascii.decode(packet.data, allowInvalid: true);
        if (!query.hasMatch(message)) return;
        final legacy = message.startsWith(_legacyPrefix);
        if (!legacy && id == null) return;
        try {
          socket.send(
            ascii.encode('$message $port ${kind.name}${legacy ? '' : ' $id'}'),
            packet.address,
            packet.port,
          );
        } on SocketException {
          // The device or network may have disappeared during the scan.
        }
      }, onError: (Object _) => socket.close());
      return NearbyAnnouncement._(socket);
    } on IOException {
      await LanNetwork.releaseMulticast();
      return null;
    } on OSError {
      await LanNetwork.releaseMulticast();
      return null;
    }
  }

  Future<void> close() async {
    _socket.close();
    await LanNetwork.releaseMulticast();
  }
}

Future<List<NearbyDevice>> findNearbyDevices({
  Iterable<String> exclude = const [],
  bool proxy = false,
}) async {
  final nonce = const Uuid().v4().substring(0, 8);
  final message = '$_prefix $nonce';
  final legacyMessage = '$_legacyPrefix $nonce';
  final devices = <String, NearbyDevice>{};
  final sockets = <RawDatagramSocket>[];
  await LanNetwork.acquireMulticast();
  try {
    for (final address in await LanNetwork.addresses()) {
      try {
        final socket = await RawDatagramSocket.bind(address, 0);
        sockets.add(socket);
        socket.multicastHops = 1;
        if (proxy) {
          // IP_MULTICAST_IF uses the bound IPv4 address on these platforms.
          // Pin discovery to the LAN even if a TUN is the multicast default.
          try {
            socket.setRawOption(
              RawSocketOption(
                RawSocketOption.levelIPv4,
                RawSocketOption.IPv4MulticastInterface,
                address.rawAddress,
              ),
            );
          } on SocketException {
            // The interface may have disappeared. Keep the default route.
          }
          socket.broadcastEnabled = true;
        }
        socket.listen((event) {
          if (event != RawSocketEvent.read) return;
          final packet = socket.receive();
          if (packet == null || packet.data.length > 96) return;
          final reply = ascii.decode(packet.data, allowInvalid: true);
          final legacy = reply.startsWith('$legacyMessage ');
          final expected = legacy ? legacyMessage : message;
          if (!reply.startsWith('$expected ')) return;
          final fields = reply.substring(expected.length + 1).split(' ');
          if (fields.length != (legacy ? 2 : 3)) return;
          final kind = NearbyDeviceKind.fromName(fields[1]);
          if (kind == null) return;
          final id = legacy ? null : fields[2];
          if (!legacy && !isNearbyId(id)) return;
          final device = NearbyDevice.fromEndpoint(
            '${packet.address.address}:${fields[0]}',
            name: kind.label,
            id: id,
          );
          if (device == null || exclude.contains(device.endpoint)) return;
          if (legacy && devices[device.endpoint]?.id != null) return;
          devices[device.endpoint] = device;
        }, onError: (Object _) => socket.close());
      } on IOException {
        // Try the remaining network interfaces.
      }
    }
    if (sockets.isEmpty) return const [];
    final queries = [
      ascii.encode(message),
      if (!proxy) ascii.encode(legacyMessage),
    ];
    for (var attempt = 0; attempt < 3; attempt++) {
      for (final socket in sockets) {
        try {
          for (final query in queries) {
            socket.send(
              query,
              _group,
              proxy ? _proxyDiscoveryPort : _discoveryPort,
            );
          }
        } on SocketException {
          // The interface may have gone down.
        }
        if (proxy) {
          try {
            socket.send(queries.first, _broadcast, _proxyDiscoveryPort);
          } on SocketException {
            // Some Wi-Fi networks allow multicast only.
          }
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 450));
    }
    return devices.values.toList()
      ..sort((a, b) => a.endpoint.compareTo(b.endpoint));
  } finally {
    for (final socket in sockets) {
      socket.close();
    }
    await LanNetwork.releaseMulticast();
  }
}
