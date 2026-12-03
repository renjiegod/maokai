import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../dlna/network.dart';

final _group = InternetAddress('239.255.81.71');
const _discoveryPort = 39821;
const _prefix = 'MAOKAI-NEARBY/1';

enum NearbyDeviceKind {
  mac('Mac'),
  phone('Android 手机'),
  tv('Android TV'),
  windows('Windows');

  const NearbyDeviceKind(this.label);

  final String label;

  static NearbyDeviceKind? fromName(String value) =>
      values.where((kind) => kind.name == value).firstOrNull;
}

class NearbyDevice {
  const NearbyDevice._(this.address, this.port, this.name);

  final InternetAddress address;
  final int port;
  final String name;

  String get endpoint => '${address.address}:$port';

  static NearbyDevice? fromEndpoint(String text, {String name = '附近设备'}) {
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
    return NearbyDevice._(address, port, name);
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
  }) async {
    await LanNetwork.acquireMulticast();
    try {
      final socket = await LanNetwork.listenMulticast(_group, _discoveryPort);
      final query = RegExp(r'^MAOKAI-NEARBY/1 [0-9a-f]{8}$');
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
        try {
          socket.send(
            ascii.encode('$message $port ${kind.name}'),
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
}) async {
  final message = '$_prefix ${const Uuid().v4().substring(0, 8)}';
  final devices = <String, NearbyDevice>{};
  final sockets = <RawDatagramSocket>[];
  await LanNetwork.acquireMulticast();
  try {
    for (final address in await LanNetwork.addresses()) {
      try {
        final socket = await RawDatagramSocket.bind(address, 0);
        sockets.add(socket);
        socket.multicastHops = 1;
        socket.listen((event) {
          if (event != RawSocketEvent.read) return;
          final packet = socket.receive();
          if (packet == null || packet.data.length > 64) return;
          final reply = ascii.decode(packet.data, allowInvalid: true);
          if (!reply.startsWith('$message ')) return;
          final fields = reply.substring(message.length + 1).split(' ');
          if (fields.length != 2) return;
          final kind = NearbyDeviceKind.fromName(fields[1]);
          if (kind == null) return;
          final device = NearbyDevice.fromEndpoint(
            '${packet.address.address}:${fields[0]}',
            name: kind.label,
          );
          if (device != null && !exclude.contains(device.endpoint)) {
            devices[device.endpoint] = device;
          }
        }, onError: (Object _) => socket.close());
      } on IOException {
        // Try the remaining network interfaces.
      }
    }
    if (sockets.isEmpty) return const [];
    final query = ascii.encode(message);
    for (var attempt = 0; attempt < 3; attempt++) {
      for (final socket in sockets) {
        try {
          socket.send(query, _group, _discoveryPort);
        } on SocketException {
          // The interface may have gone down.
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
