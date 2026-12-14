import 'dart:io';
import 'dart:typed_data';

/// Whether [address] is loopback, private, link-local or otherwise not on
/// the public internet.
bool isPrivateAddress(InternetAddress address) {
  final raw = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    final a = raw[0];
    final b = raw[1];
    return a == 0 ||
        a == 10 ||
        a == 127 ||
        (a == 100 && b >= 64 && b <= 127) ||
        (a == 169 && b == 254) ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        a >= 224;
  }
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return true;
  }
  if ((raw[0] & 0xFE) == 0xFC) return true;
  final unspecified = raw.every((byte) => byte == 0);
  if (unspecified) return true;
  // IPv4-mapped addresses (::ffff:a.b.c.d).
  final mapped =
      raw.sublist(0, 10).every((byte) => byte == 0) &&
      raw[10] == 0xFF &&
      raw[11] == 0xFF;
  if (mapped) {
    return isPrivateAddress(
      InternetAddress.fromRawAddress(Uint8List.fromList(raw.sublist(12))),
    );
  }
  return false;
}

/// Local sender URLs must remain reachable without going via a proxy.
bool isLocalHost(String name) {
  final host = name.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  final address = InternetAddress.tryParse(host);
  if (address != null) return isPrivateAddress(address);
  return !host.contains('.') ||
      host.endsWith('.localhost') ||
      host.endsWith('.local') ||
      host.endsWith('.lan') ||
      host.endsWith('.home.arpa');
}
