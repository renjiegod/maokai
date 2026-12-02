import 'dart:typed_data';

/// Video preview thumbnails in Roku's BIF format, the file Emby serves from
/// `Videos/{id}/index.bif`: a 64-byte header, an index of frame times and
/// offsets, then the JPEG frames.
///
/// The frames are views into the downloaded bytes; nothing is copied.
class BifFile {
  BifFile._(this._bytes, this._times, this._offsets);

  /// Reads [bytes], throwing a [FormatException] when they are not a
  /// complete BIF file. A file with no frames is valid; Emby sends one for
  /// titles it has not extracted thumbnails for.
  factory BifFile.parse(Uint8List bytes) {
    if (bytes.length < headerSize) {
      throw const FormatException('The BIF header is incomplete.');
    }
    for (var i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) {
        throw const FormatException('This is not a BIF file.');
      }
    }
    final data = ByteData.sublistView(bytes);
    final version = data.getUint32(8, Endian.little);
    if (version != 0) {
      throw FormatException('BIF version $version is not supported.');
    }
    final count = data.getUint32(12, Endian.little);
    final multiplier = data.getUint32(16, Endian.little);
    // A multiplier of 0 means the times are in seconds.
    final unit = multiplier == 0 ? 1000 : multiplier;
    // The index has one entry per frame and an end entry.
    final indexEnd = headerSize + (count + 1) * 8;
    if (bytes.length < indexEnd) {
      throw const FormatException('The BIF index is incomplete.');
    }
    final times = List<int>.filled(count, 0);
    final offsets = List<int>.filled(count + 1, 0);
    for (var i = 0; i <= count; i++) {
      final entry = headerSize + i * 8;
      offsets[i] = data.getUint32(entry + 4, Endian.little);
      if (i == count) break;
      times[i] = data.getUint32(entry, Endian.little) * unit;
      if (i > 0 && times[i] < times[i - 1]) {
        throw const FormatException('The BIF frame times are out of order.');
      }
    }
    if (count > 0) {
      if (offsets.first < indexEnd) {
        throw const FormatException('A BIF frame overlaps the index.');
      }
      for (var i = 0; i < count; i++) {
        if (offsets[i + 1] <= offsets[i]) {
          throw const FormatException('A BIF frame is empty or out of order.');
        }
      }
      if (offsets.last > bytes.length) {
        throw const FormatException('The BIF frames are incomplete.');
      }
    }
    return BifFile._(bytes, times, offsets);
  }

  static const headerSize = 64;
  static const _magic = [0x89, 0x42, 0x49, 0x46, 0x0d, 0x0a, 0x1a, 0x0a];

  final Uint8List _bytes;

  /// Frame times in milliseconds, in order.
  final List<int> _times;

  /// Where each frame starts, then where the last one ends.
  final List<int> _offsets;

  int get length => _times.length;
  bool get isEmpty => _times.isEmpty;

  /// The size of the whole file in memory.
  int get byteLength => _bytes.lengthInBytes;

  Duration time(int index) => Duration(milliseconds: _times[index]);

  /// The JPEG data of frame [index].
  Uint8List frame(int index) =>
      Uint8List.sublistView(_bytes, _offsets[index], _offsets[index + 1]);

  /// The frame whose time is nearest to [position], or -1 without frames.
  /// Ties go to the earlier frame.
  int nearest(Duration position) {
    if (_times.isEmpty) return -1;
    final ms = position.inMilliseconds;
    // The number of frames at or before [ms].
    var low = 0;
    var high = _times.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_times[middle] <= ms) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    if (low == 0) return 0;
    if (low == _times.length) return low - 1;
    return ms - _times[low - 1] <= _times[low] - ms ? low - 1 : low;
  }
}
