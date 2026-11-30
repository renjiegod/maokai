import 'dart:convert';
import 'dart:io' show ZLibDecoder;
import 'dart:typed_data';

import 'text_encoding.dart';

/// A file in a ZIP archive, found through its central directory.
class ZipEntry {
  const ZipEntry({
    required this.name,
    required this.method,
    required this.compressedSize,
    required this.size,
    required this.localOffset,
    this.encrypted = false,
  });

  final String name;

  /// 0 for stored, 8 for deflate.
  final int method;
  final int compressedSize;
  final int size;
  final int localOffset;
  final bool encrypted;

  bool get isDirectory => name.endsWith('/');
}

class ZipFormatException implements Exception {
  const ZipFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

bool isZip(Uint8List bytes) =>
    bytes.length >= 4 &&
    bytes[0] == 0x50 &&
    bytes[1] == 0x4B &&
    bytes[2] == 0x03 &&
    bytes[3] == 0x04;

/// Lists the entries of a ZIP archive held in memory. ZIP64 and
/// multi-part archives are not supported.
List<ZipEntry> readZipEntries(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final end = _endOfDirectory(data);
  if (end < 0) throw const ZipFormatException('压缩包已损坏：找不到文件目录。');
  final count = data.getUint16(end + 10, Endian.little);
  var offset = data.getUint32(end + 16, Endian.little);
  final entries = <ZipEntry>[];
  for (var i = 0; i < count; i++) {
    if (offset + 46 > bytes.length ||
        data.getUint32(offset, Endian.little) != 0x02014b50) {
      throw const ZipFormatException('压缩包已损坏：文件目录不完整。');
    }
    final flags = data.getUint16(offset + 8, Endian.little);
    final nameLength = data.getUint16(offset + 28, Endian.little);
    final extraLength = data.getUint16(offset + 30, Endian.little);
    final commentLength = data.getUint16(offset + 32, Endian.little);
    if (offset + 46 + nameLength > bytes.length) {
      throw const ZipFormatException('压缩包已损坏：文件名不完整。');
    }
    final rawName = Uint8List.sublistView(
      bytes,
      offset + 46,
      offset + 46 + nameLength,
    );
    entries.add(
      ZipEntry(
        name: _name(rawName, utf8Flag: flags & 0x800 != 0),
        method: data.getUint16(offset + 10, Endian.little),
        compressedSize: data.getUint32(offset + 20, Endian.little),
        size: data.getUint32(offset + 24, Endian.little),
        localOffset: data.getUint32(offset + 42, Endian.little),
        encrypted: flags & 1 != 0,
      ),
    );
    offset += 46 + nameLength + extraLength + commentLength;
  }
  return entries;
}

int _endOfDirectory(ByteData data) {
  final last = data.lengthInBytes - 22;
  final first = last - 0xFFFF < 0 ? 0 : last - 0xFFFF;
  for (var i = last; i >= first; i--) {
    if (data.getUint32(i, Endian.little) == 0x06054b50) return i;
  }
  return -1;
}

String _name(Uint8List raw, {required bool utf8Flag}) {
  if (utf8Flag) return utf8.decode(raw, allowMalformed: true);
  try {
    return utf8.decode(raw);
  } on FormatException {
    // Archives made on Chinese Windows keep names in GBK.
    return decodeGb18030(raw).text;
  }
}

/// The uncompressed bytes of [entry], refusing more than [maxBytes].
Uint8List extractZipEntry(
  Uint8List bytes,
  ZipEntry entry, {
  int maxBytes = 16 << 20,
}) {
  if (entry.encrypted) throw const ZipFormatException('压缩包有密码，无法解压。');
  if (entry.size > maxBytes) throw const ZipFormatException('压缩包里的字幕文件过大。');
  final data = ByteData.sublistView(bytes);
  final local = entry.localOffset;
  if (local + 30 > bytes.length ||
      data.getUint32(local, Endian.little) != 0x04034b50) {
    throw const ZipFormatException('压缩包已损坏：文件头无效。');
  }
  final start =
      local +
      30 +
      data.getUint16(local + 26, Endian.little) +
      data.getUint16(local + 28, Endian.little);
  final stop = start + entry.compressedSize;
  if (stop > bytes.length) throw const ZipFormatException('压缩包已损坏：数据不完整。');
  final compressed = Uint8List.sublistView(bytes, start, stop);
  switch (entry.method) {
    case 0:
      return Uint8List.fromList(compressed);
    case 8:
      // Inflates in slices so that a zip bomb stops at the limit.
      final output = _CappedSink(maxBytes);
      try {
        final input = ZLibDecoder(raw: true).startChunkedConversion(output);
        for (var i = 0; i < compressed.length; i += 1 << 16) {
          final next = i + (1 << 16);
          input.add(
            Uint8List.sublistView(
              compressed,
              i,
              next < compressed.length ? next : compressed.length,
            ),
          );
        }
        input.close();
      } on FormatException {
        throw const ZipFormatException('压缩包已损坏：无法解压。');
      }
      return output.bytes.takeBytes();
    default:
      throw const ZipFormatException('不支持这种压缩方式。');
  }
}

class _CappedSink implements Sink<List<int>> {
  _CappedSink(this.limit);

  final int limit;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > limit) {
      throw const ZipFormatException('压缩包里的字幕文件过大。');
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}
