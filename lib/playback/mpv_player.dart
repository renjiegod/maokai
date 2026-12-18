import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:xml/xml.dart';

import '../emby/models.dart' show recordFailure;
import 'audio_focus.dart';
import 'desktop_player.dart';

/// The mpv kernel on Android. libmpv decodes with MediaCodec where the device
/// can and falls back to FFmpeg software decoding, so it plays audio, video
/// and subtitle formats that ExoPlayer cannot. Unlike ExoPlayer it does not
/// request audio focus itself; [AudioFocusControl] does.
class MpvPlayer extends MediaKitPlayer with AudioFocusControl {
  MpvPlayer({
    this.audioFocus = const MethodChannelAudioFocusHost(),
    MpvDecoding decoding = MpvDecoding.automatic,
  }) : super(setup: _setup(decoding));

  @override
  final AudioFocusHost audioFocus;

  @override
  Duration get stallTimeout => const Duration(seconds: 15);

  static MediaKitSetup _setup(MpvDecoding decoding) {
    MediaKit.ensureInitialized();
    return androidMpvSetup(subtitleFont: _font, decoding: decoding);
  }

  static final _font = SubtitleFont.find();
}

enum MpvDecoding {
  automatic(null),
  compatible('mediacodec-copy'),
  software('no');

  const MpvDecoding(this.hwdec);
  final String? hwdec;
}

/// Android settings for libmpv. libass draws styled ASS and bitmap subtitles
/// when a system font is available; otherwise Flutter shows subtitle text.
MediaKitSetup androidMpvSetup({
  SubtitleFont? subtitleFont,
  MpvDecoding decoding = MpvDecoding.automatic,
}) => MediaKitSetup(
  player: PlayerConfiguration(
    libass: subtitleFont != null,
    logLevel: MPVLogLevel.warn,
  ),
  captureWarnings: true,
  video: VideoControllerConfiguration(
    hwdec: decoding.hwdec,
    // Without an OpenGL ES context, as in the Android emulator, mpv plays on
    // without a picture. With `gpu` alone it refuses every title the player
    // opens after the first, such as a replay after the end or the next
    // episode, and media_kit never reports that.
    vo: 'gpu,null',
    // The video output gets its Android surface once the video size is known.
    androidAttachSurfaceAfterVideoParameters: true,
  ),
  properties: () async {
    final device = await _deviceFacts();
    return {
      // AudioTrack keeps audio in sync better than OpenSL ES, which stays as
      // the fallback.
      'ao': 'audiotrack,opensles',
      // On devices, try zero-copy MediaCodec before the copy-back decoder.
      'hwdec':
          decoding.hwdec ??
          (device['isEmulator'] == true ? 'no' : 'mediacodec,mediacodec-copy'),
      // The bundled Android libmpv exposes this under the vd-lavc name.
      if (decoding == MpvDecoding.compatible)
        'vd-lavc-software-fallback': 'no',
      ...mpvMemoryProperties(device),
      ...?await subtitleFont?.mpvProperties(),
    };
  },
  // media_kit reports every decoder error. These ones only mean that mpv
  // moves on to the next decoder, or skips a damaged frame.
  recoverableErrors: RegExp(
    r'^(Could not open codec\.|Error while decoding frame)',
  ),
  capabilities: () async =>
      mpvCapabilities(await _deviceFacts(), libass: subtitleFont != null),
  unresponsiveMessage: 'mpv 内核暂时没有响应。可以稍后重试或改用 ExoPlayer。',
  // Anime4K's shaders get every frame as an ordinary texture.
  shaderHwdec: decoding == MpvDecoding.automatic ? 'mediacodec-copy' : null,
);

Future<Map<String, Object?>> _deviceFacts() async =>
    await const MethodChannel('maokai/player')
        .invokeMapMethod<String, Object?>('capabilities') ??
    const {};

/// Bounds libmpv's demuxer cache on 32-bit (armeabi-v7a) and <= 3.5 GiB RAM
/// TVs so 4K remux playback does not exhaust native virtual address space.
Map<String, String> mpvMemoryProperties(Map<String, Object?> device) {
  final is64Bit = device['is64Bit'] != false;
  final totalRamMb = device['totalRamMb'];
  final lowRam =
      device['isLowRam'] == true ||
      (totalRamMb is num && totalRamMb > 0 && totalRamMb <= 3584);
  final tv = device['isTelevision'] == true;
  if (!is64Bit || lowRam || tv) {
    return const {
      'cache': 'yes',
      'demuxer-max-bytes': '24MiB',
      'demuxer-max-back-bytes': '8MiB',
      'demuxer-readahead-secs': '15',
      'vd-lavc-threads': '4',
      'cache-pause-wait': '1',
    };
  }
  return const {
    'cache': 'yes',
    'demuxer-max-bytes': '64MiB',
    'demuxer-max-back-bytes': '16MiB',
  };
}

/// What mpv plays on Android, given the device facts the ExoPlayer bridge
/// reports. FFmpeg decodes in software what MediaCodec lacks; the hardware
/// size limit stays a soft hint because software decoding of larger video
/// is too slow on most devices. libass is needed for bitmap subtitles.
Map<String, Object?> mpvCapabilities(
  Map<String, Object?> device, {
  required bool libass,
}) => {
  ...device,
  'supportsPip': false,
  'hasH264': true,
  'hasHevc': true,
  'hasHevcMain10': true,
  'hasAv1': true,
  'hasAc3': true,
  'hasEac3': true,
  'hasDts': true,
  'hasTrueHd': true,
  'ass': true,
  'pgs': libass,
};

/// A system font for libass, which cannot look up Android system fonts: mpv
/// loads it from a private directory that links to it.
class SubtitleFont {
  const SubtitleFont(this.path, this.family);

  final String path;

  /// The family name libass matches, e.g. `Noto Sans CJK SC`.
  final String family;

  static Future<Map<String, String>>? _properties;

  /// The system font for Simplified Chinese, which also covers Latin text.
  static SubtitleFont? find({String system = '/system'}) {
    for (final (path, index) in _candidates(system)) {
      try {
        final family = fontFamily(File(path), index: index);
        if (family != null) return SubtitleFont(path, family);
      } on Exception {
        // Unreadable or unknown font file; try the next one.
      }
    }
    return null;
  }

  static Iterable<(String, int)> _candidates(String system) sync* {
    for (final name in ['font_fallback.xml', 'fonts.xml']) {
      final file = File('$system/etc/$name');
      final List<(String, int)> fonts;
      try {
        if (!file.existsSync()) continue;
        fonts = simplifiedChineseFonts(file.readAsStringSync());
      } on Exception {
        continue;
      }
      for (final (font, index) in fonts) {
        yield ('$system/fonts/$font', index);
      }
    }
    yield ('$system/fonts/NotoSansCJK-Regular.ttc', 2);
    yield ('$system/fonts/NotoSansSC-Regular.otf', 0);
    yield ('$system/fonts/DroidSansFallbackFull.ttf', 0);
    yield ('$system/fonts/DroidSansFallback.ttf', 0);
  }

  /// mpv's font directory and default font, prepared once per app run.
  Future<Map<String, String>> mpvProperties() =>
      _properties ??= _prepare().catchError((Object error, StackTrace stack) {
        recordFailure(error, stack, operation: '准备 mpv 字幕字体');
        _properties = null;
        return const <String, String>{};
      });

  Future<Map<String, String>> _prepare() async {
    final support = await getApplicationSupportDirectory();
    final directory = Directory(p.join(support.path, 'mpv-fonts'));
    await linkInto(directory);
    return {'sub-fonts-dir': directory.path, 'sub-font': family};
  }

  /// Makes [directory] hold only a link to this font, because libass reads
  /// every file there into memory.
  Future<void> linkInto(Directory directory) async {
    await directory.create(recursive: true);
    final link = Link(p.join(directory.path, p.basename(path)));
    await for (final entry in directory.list(followLinks: false)) {
      if (entry.path != link.path ||
          entry is! Link ||
          await entry.target() != path) {
        await entry.delete(recursive: true);
      }
    }
    if (!await link.exists()) await link.create(path);
  }
}

/// The fonts that an Android `fonts.xml` or `font_fallback.xml` assigns to
/// Simplified Chinese, as file names with their collection index.
List<(String, int)> simplifiedChineseFonts(String config) => [
  for (final family in XmlDocument.parse(config).findAllElements('family'))
    if ((family.getAttribute('lang') ?? '')
        .split(RegExp(r'[\s,]+'))
        .any((language) => language == 'zh-Hans' || language == 'zh-CN'))
      for (final font in family.findElements('font'))
        if (font.getAttribute('fallbackFor') == null &&
            font.innerText.trim().isNotEmpty)
          (
            font.innerText.trim(),
            int.tryParse(font.getAttribute('index') ?? '') ?? 0,
          ),
];

/// The family name (name ID 1) of face [index] in a TrueType or OpenType font
/// or collection: the name libass matches. Prefers the US English name.
String? fontFamily(File file, {int index = 0}) {
  final font = file.openSync();
  try {
    ByteData read(int offset, int length) {
      font.setPositionSync(offset);
      final bytes = font.readSync(length);
      if (bytes.length != length) {
        throw const FormatException('Truncated font file.');
      }
      return ByteData.sublistView(bytes);
    }

    var face = 0;
    var header = read(0, 12);
    if (header.getUint32(0) == 0x74746366) {
      // 'ttcf': a collection lists the offset of each face.
      if (index >= header.getUint32(8)) return null;
      face = read(12 + 4 * index, 4).getUint32(0);
      header = read(face, 12);
    } else if (index != 0) {
      return null;
    }
    final tables = header.getUint16(4);
    final directory = read(face + 12, 16 * tables);
    for (var i = 0; i < tables; i++) {
      if (directory.getUint32(16 * i) != 0x6e616d65) continue; // 'name'
      return _familyName(
        read(directory.getUint32(16 * i + 8), directory.getUint32(16 * i + 12)),
      );
    }
    return null;
  } finally {
    font.closeSync();
  }
}

String? _familyName(ByteData table) {
  final count = table.getUint16(2);
  final strings = table.getUint16(4);
  String? other;
  for (var i = 0; i < count; i++) {
    final record = 6 + 12 * i;
    final platform = table.getUint16(record);
    final encoding = table.getUint16(record + 2);
    if (table.getUint16(record + 6) != 1 ||
        platform != 3 ||
        (encoding != 1 && encoding != 10)) {
      continue;
    }
    final length = table.getUint16(record + 8);
    final offset = strings + table.getUint16(record + 10);
    final name = String.fromCharCodes([
      for (var unit = 0; unit + 1 < length; unit += 2)
        table.getUint16(offset + unit),
    ]);
    if (table.getUint16(record + 4) == 0x409) return name;
    other ??= name;
  }
  return other;
}
