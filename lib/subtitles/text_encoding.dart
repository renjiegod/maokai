import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:typed_data';

import 'cjk_tables.dart';

/// Character sets that subtitle files commonly come in.
enum SubtitleCharset { utf8, utf16le, utf16be, gb18030, big5 }

/// Text decoded from a subtitle file and the character set it was in.
class DecodedSubtitleText {
  const DecodedSubtitleText(this.text, this.charset);

  final String text;
  final SubtitleCharset charset;
}

/// Decodes subtitle bytes to text: a byte-order mark decides UTF-8 or
/// UTF-16; otherwise valid UTF-8 stays UTF-8, and Chinese legacy files are
/// read as GB18030 (which covers GBK and GB2312) or Big5, whichever fits.
DecodedSubtitleText decodeSubtitleBytes(Uint8List bytes) {
  if (_starts(bytes, const [0xEF, 0xBB, 0xBF])) {
    return DecodedSubtitleText(
      utf8.decode(bytes.sublist(3), allowMalformed: true),
      SubtitleCharset.utf8,
    );
  }
  if (_starts(bytes, const [0xFF, 0xFE])) {
    return DecodedSubtitleText(
      _utf16(bytes, 2, little: true),
      SubtitleCharset.utf16le,
    );
  }
  if (_starts(bytes, const [0xFE, 0xFF])) {
    return DecodedSubtitleText(
      _utf16(bytes, 2, little: false),
      SubtitleCharset.utf16be,
    );
  }
  if (_utf16Guess(bytes) case final bool little) {
    return DecodedSubtitleText(
      _utf16(bytes, 0, little: little),
      little ? SubtitleCharset.utf16le : SubtitleCharset.utf16be,
    );
  }
  try {
    return DecodedSubtitleText(utf8.decode(bytes), SubtitleCharset.utf8);
  } on FormatException {
    // Not UTF-8; try the Chinese legacy encodings below.
  }
  final gb = decodeGb18030(bytes);
  final big5 = decodeBig5(bytes);
  final SubtitleCharset charset;
  if (gb.errors != big5.errors) {
    charset = gb.errors < big5.errors
        ? SubtitleCharset.gb18030
        : SubtitleCharset.big5;
  } else {
    // Both read cleanly. Big5 puts many second bytes in 0x40-0x7E, which
    // GB2312 text, the bulk of GBK subtitles, never does.
    charset = _lowTrailShare(bytes) > 0.2
        ? SubtitleCharset.big5
        : SubtitleCharset.gb18030;
  }
  return DecodedSubtitleText(
    charset == SubtitleCharset.big5 ? big5.text : gb.text,
    charset,
  );
}

bool _starts(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

String _utf16(Uint8List bytes, int start, {required bool little}) {
  final units = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    units.add(
      little ? bytes[i] | bytes[i + 1] << 8 : bytes[i] << 8 | bytes[i + 1],
    );
  }
  return String.fromCharCodes(units);
}

/// UTF-16 without a byte-order mark: ASCII text leaves every other byte 0.
bool? _utf16Guess(Uint8List bytes) {
  final sample = bytes.length > 4096 ? 4096 : bytes.length & ~1;
  if (sample < 8) return null;
  var evenZeros = 0;
  var oddZeros = 0;
  for (var i = 0; i < sample; i += 2) {
    if (bytes[i] == 0) evenZeros++;
    if (bytes[i + 1] == 0) oddZeros++;
  }
  final pairs = sample ~/ 2;
  if (oddZeros > pairs * 0.3 && evenZeros < pairs * 0.05) return true;
  if (evenZeros > pairs * 0.3 && oddZeros < pairs * 0.05) return false;
  return null;
}

double _lowTrailShare(Uint8List bytes) {
  var pairs = 0;
  var low = 0;
  for (var i = 0; i + 1 < bytes.length; i++) {
    if (bytes[i] < 0x81 || bytes[i] == 0xFF) continue;
    final trail = bytes[i + 1];
    pairs++;
    if (trail >= 0x40 && trail <= 0x7E) low++;
    i++;
  }
  return pairs == 0 ? 0 : low / pairs;
}

/// Text decoded with a legacy table and how many byte sequences did not map.
typedef LegacyDecoding = ({String text, int errors});

Uint16List? _gbTable;
Uint16List? _big5Table;

Uint16List _unpack(String packed) {
  final raw = ZLibCodec().decode(base64.decode(packed));
  final data = ByteData.sublistView(Uint8List.fromList(raw));
  return Uint16List.fromList([
    for (var i = 0; i + 1 < data.lengthInBytes; i += 2)
      data.getUint16(i, Endian.little),
  ]);
}

/// Decodes GB18030, which includes GBK and GB2312, following the WHATWG
/// Encoding Standard. Invalid sequences become U+FFFD.
LegacyDecoding decodeGb18030(Uint8List bytes) {
  final table = _gbTable ??= _unpack(gb18030Table);
  final out = StringBuffer();
  var errors = 0;
  var i = 0;
  while (i < bytes.length) {
    final lead = bytes[i];
    if (lead < 0x80) {
      out.writeCharCode(lead);
      i++;
      continue;
    }
    if (lead == 0x80) {
      out.writeCharCode(0x20AC);
      i++;
      continue;
    }
    if (lead == 0xFF || i + 1 >= bytes.length) {
      errors++;
      out.writeCharCode(0xFFFD);
      i++;
      continue;
    }
    final second = bytes[i + 1];
    if (second >= 0x30 && second <= 0x39) {
      final code = i + 3 < bytes.length
          ? _gbFourByte(lead, second, bytes[i + 2], bytes[i + 3])
          : null;
      if (code == null) {
        errors++;
        out.writeCharCode(0xFFFD);
        i++;
      } else {
        out.writeCharCode(code);
        i += 4;
      }
      continue;
    }
    if (second >= 0x40 && second <= 0xFE && second != 0x7F) {
      final pointer =
          (lead - 0x81) * 190 + second - (second < 0x7F ? 0x40 : 0x41);
      final code = table[pointer];
      if (code == 0) {
        errors++;
        out.writeCharCode(0xFFFD);
      } else {
        out.writeCharCode(code);
      }
      i += 2;
      continue;
    }
    errors++;
    out.writeCharCode(0xFFFD);
    // An ASCII second byte is read again as its own character.
    i += second < 0x80 ? 1 : 2;
  }
  return (text: out.toString(), errors: errors);
}

int? _gbFourByte(int b1, int b2, int b3, int b4) {
  if (b3 < 0x81 || b3 > 0xFE || b4 < 0x30 || b4 > 0x39) return null;
  final pointer =
      ((b1 - 0x81) * 10 + b2 - 0x30) * 1260 + (b3 - 0x81) * 10 + b4 - 0x30;
  if (pointer >= 189000 && pointer <= 1237575) {
    return 0x10000 + pointer - 189000;
  }
  if (pointer > 39419) return null;
  // The last run that starts at or before the pointer.
  var low = 0;
  var high = gb18030Ranges.length ~/ 2 - 1;
  var found = -1;
  while (low <= high) {
    final middle = (low + high) >> 1;
    if (gb18030Ranges[middle * 2] <= pointer) {
      found = middle;
      low = middle + 1;
    } else {
      high = middle - 1;
    }
  }
  if (found < 0) return null;
  return gb18030Ranges[found * 2 + 1] + pointer - gb18030Ranges[found * 2];
}

/// Decodes Big5 as used by Windows (code page 950). Hong Kong extensions
/// and user-defined areas are not mapped.
LegacyDecoding decodeBig5(Uint8List bytes) {
  final table = _big5Table ??= _unpack(big5Table);
  final out = StringBuffer();
  var errors = 0;
  var i = 0;
  while (i < bytes.length) {
    final lead = bytes[i];
    if (lead < 0x80) {
      out.writeCharCode(lead);
      i++;
      continue;
    }
    if (i + 1 >= bytes.length) {
      errors++;
      out.writeCharCode(0xFFFD);
      break;
    }
    final trail = bytes[i + 1];
    final validTrail =
        (trail >= 0x40 && trail <= 0x7E) || (trail >= 0xA1 && trail <= 0xFE);
    if (lead >= 0xA1 && lead <= 0xF9 && validTrail) {
      final pointer =
          (lead - 0xA1) * 157 + trail - (trail < 0x7F ? 0x40 : 0x62);
      final code = table[pointer];
      if (code == 0) {
        errors++;
        out.writeCharCode(0xFFFD);
      } else {
        out.writeCharCode(code);
      }
      i += 2;
      continue;
    }
    errors++;
    out.writeCharCode(0xFFFD);
    i += validTrail ? 2 : 1;
  }
  return (text: out.toString(), errors: errors);
}
