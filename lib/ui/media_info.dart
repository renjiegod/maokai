import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'theme.dart';
import 'tv_controls.dart';
import 'widgets.dart';

/// Technical facts about one media version: container, size, bitrate and
/// every video, audio and subtitle stream.
class MediaInfoCard extends StatelessWidget {
  const MediaInfoCard({
    super.key,
    required this.source,
    required this.television,
    this.showPath = true,
  });

  final EmbyMediaSource source;
  final bool television;

  /// File paths are long and rarely useful from a sofa, so TV hides them.
  final bool showPath;

  @override
  Widget build(BuildContext context) {
    final video = source.video;
    final audio = source.streams.where((stream) => stream.type == 'Audio');
    final subtitles = source.streams.where(
      (stream) => stream.type == 'Subtitle',
    );
    final summary = [
      ?resolutionLabel(video),
      ?_codec(video?.codec),
      ?dynamicRangeLabel(video),
      if (video?.bitDepth case final int depth when depth > 8) '${depth}bit',
      ?source.container?.toUpperCase(),
      ?sizeLabel(source.size),
      ?bitrateLabel(source.bitrate),
    ];
    final path = source.path;
    final card = Material(
      color: MaokaiColors.panel,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: MaokaiColors.border),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '媒体信息',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                if (source.hasChineseSubtitles)
                  const MediaBadge(label: '中字', semanticLabel: '有中文字幕'),
              ],
            ),
            if (source.name?.isNotEmpty == true) ...[
              const SizedBox(height: 4),
              Text(
                source.name!,
                style: const TextStyle(color: MaokaiColors.muted),
              ),
            ],
            if (summary.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [for (final label in summary) _Fact(label)],
              ),
            ],
            if (video != null) ...[
              const SizedBox(height: 14),
              _StreamGroup(title: '视频', lines: [videoDescription(video)]),
            ],
            if (audio.isNotEmpty) ...[
              const SizedBox(height: 12),
              _StreamGroup(
                title: '音频',
                lines: [for (final stream in audio) audioDescription(stream)],
              ),
            ],
            if (subtitles.isNotEmpty) ...[
              const SizedBox(height: 12),
              _StreamGroup(
                title: '字幕',
                lines: [
                  for (final stream in subtitles) subtitleDescription(stream),
                ],
                chinese: [
                  for (final stream in subtitles) isChineseSubtitle(stream),
                ],
              ),
            ],
            if (showPath && path != null && path.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                '文件位置',
                style: TextStyle(
                  color: MaokaiColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              SelectableText(
                path,
                style: const TextStyle(fontSize: 13, height: 1.45),
              ),
            ],
          ],
        ),
      ),
    );
    return television ? TvReadingPane(child: card) : card;
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: MaokaiColors.raised,
      borderRadius: BorderRadius.circular(7),
    ),
    child: Text(
      label,
      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
    ),
  );
}

class _StreamGroup extends StatelessWidget {
  const _StreamGroup({
    required this.title,
    required this.lines,
    this.chinese = const [],
  });

  final String title;
  final List<String> lines;

  /// Marks the lines that are Chinese subtitles.
  final List<bool> chinese;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 44,
        child: Text(
          title,
          style: const TextStyle(
            color: MaokaiColors.muted,
            fontWeight: FontWeight.w600,
            height: 1.5,
          ),
        ),
      ),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, line) in lines.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    Text(line, style: const TextStyle(height: 1.5)),
                    if (index < chinese.length && chinese[index])
                      const MediaBadge(label: '中字'),
                  ],
                ),
              ),
          ],
        ),
      ),
    ],
  );
}

/// 4K, 2K, 1080p, 720p or the height, from the larger of width and height so
/// cropped widescreen films still count as 4K or 1080p.
String? resolutionLabelForSize(int? width, int? height) {
  final w = width ?? 0;
  final h = height ?? 0;
  if (w <= 0 && h <= 0) return null;
  if (w >= 3200 || h >= 2000) return '4K';
  if (w >= 2400 || h >= 1400) return '2K';
  if (w >= 1800 || h >= 1000) return '1080p';
  if (w >= 1200 || h >= 700) return '720p';
  return h > 0 ? '${h}p' : 'SD';
}

/// 4K, 1080p, 720p or the height, from the larger of width and height so
/// cropped widescreen films still count as 4K or 1080p.
String? resolutionLabel(EmbyMediaStream? video) =>
    resolutionLabelForSize(video?.width, video?.height);

/// Exact pixel dimensions when both width and height are known, e.g. `3840×2160`.
String? resolutionDimensionsForSize(int? width, int? height) {
  if (width == null || width <= 0 || height == null || height <= 0) return null;
  return '$width×$height';
}

/// Exact pixel dimensions of [video], e.g. `3840×2160`.
String? resolutionDimensions(EmbyMediaStream? video) =>
    resolutionDimensionsForSize(video?.width, video?.height);

/// Tier label with exact pixel dimensions when known, e.g. `4K (3840×2160)`.
String? resolutionSummaryForSize(int? width, int? height) {
  final label = resolutionLabelForSize(width, height);
  if (label == null) return null;
  final dimensions = resolutionDimensionsForSize(width, height);
  return dimensions == null ? label : '$label ($dimensions)';
}

/// Dolby Vision, HDR10+, HDR10, HLG or HDR. SDR returns null.
String? dynamicRangeLabel(EmbyMediaStream? video) {
  final extended = video?.extendedVideoType?.toLowerCase();
  switch (extended) {
    case 'dolbyvision':
      return 'Dolby Vision';
    case 'hdr10plus':
      return 'HDR10+';
    case 'hdr10':
      return 'HDR10';
    case 'hyperloggamma' || 'hlg':
      return 'HLG';
  }
  final range = video?.videoRange?.toUpperCase();
  return range == null || range == 'SDR' || range.isEmpty ? null : range;
}

String? sizeLabel(int? bytes) {
  if (bytes == null || bytes <= 0) return null;
  const gib = 1024 * 1024 * 1024;
  const mib = 1024 * 1024;
  if (bytes >= gib) return '${(bytes / gib).toStringAsFixed(1)} GB';
  return '${(bytes / mib).toStringAsFixed(bytes >= 100 * mib ? 0 : 1)} MB';
}

String? bitrateLabel(int? bitsPerSecond) {
  if (bitsPerSecond == null || bitsPerSecond <= 0) return null;
  if (bitsPerSecond >= 1000000) {
    return '${(bitsPerSecond / 1000000).toStringAsFixed(1)} Mbps';
  }
  return '${(bitsPerSecond / 1000).round()} kbps';
}

String videoDescription(EmbyMediaStream video) {
  final rate = video.frameRate;
  return [
    [?_codec(video.codec), ?video.profile].join(' '),
    ?resolutionDimensions(video),
    if (rate != null && rate > 0)
      '${rate.toStringAsFixed(rate == rate.roundToDouble() ? 0 : 3)} fps',
    ?dynamicRangeLabel(video),
    if (video.bitDepth case final int depth) '${depth}bit',
    ?bitrateLabel(video.bitRate),
  ].where((part) => part.isNotEmpty).join(' · ');
}

String audioDescription(EmbyMediaStream audio) => [
  languageName(audio.language) ?? audio.title ?? '音轨 ${audio.index}',
  ?_codec(audio.codec),
  ?channelLabel(audio),
  if (audio.isDefault) '默认',
].join(' · ');

String subtitleDescription(EmbyMediaStream subtitle) {
  final title = subtitle.title?.trim();
  final language = languageName(subtitle.language);
  return [
    title?.isNotEmpty == true ? title! : language ?? '字幕 ${subtitle.index}',
    if (title?.isNotEmpty == true &&
        language != null &&
        !title!.contains(language))
      language,
    ?_codec(subtitle.codec),
    subtitle.isExternal ? '外挂' : '内嵌',
    if (subtitle.isForced) '强制',
    if (subtitle.isDefault) '默认',
  ].join(' · ');
}

String? channelLabel(EmbyMediaStream audio) {
  final layout = audio.channelLayout?.replaceAll(RegExp(r'\(.*\)'), '').trim();
  if (layout != null && layout.isNotEmpty) {
    return switch (layout) {
      'mono' => '单声道',
      'stereo' => '立体声',
      _ => layout,
    };
  }
  return switch (audio.channels) {
    null => null,
    1 => '单声道',
    2 => '立体声',
    6 => '5.1',
    8 => '7.1',
    final count => '$count 声道',
  };
}

/// Chinese names for the ISO 639 codes Emby reports most often.
String? languageName(String? code) {
  if (code == null || code.isEmpty) return null;
  return switch (code.toLowerCase()) {
    'chi' || 'zho' || 'zh' || 'cmn' => '中文',
    'chs' || 'zh-cn' || 'zh-hans' => '简体中文',
    'cht' || 'zh-tw' || 'zh-hk' || 'zh-hant' => '繁体中文',
    'yue' => '粤语',
    'eng' || 'en' => '英语',
    'jpn' || 'ja' => '日语',
    'kor' || 'ko' => '韩语',
    'fre' || 'fra' || 'fr' => '法语',
    'ger' || 'deu' || 'de' => '德语',
    'spa' || 'es' => '西班牙语',
    'ita' || 'it' => '意大利语',
    'rus' || 'ru' => '俄语',
    'por' || 'pt' => '葡萄牙语',
    'tha' || 'th' => '泰语',
    'vie' || 'vi' => '越南语',
    'ara' || 'ar' => '阿拉伯语',
    'hin' || 'hi' => '印地语',
    'und' => null,
    final other => other,
  };
}

String? _codec(String? codec) {
  if (codec == null || codec.isEmpty) return null;
  final value = codec.toLowerCase();
  if (value.startsWith('pcm')) return 'PCM';
  return switch (value) {
    'hevc' || 'h265' => 'HEVC',
    'h264' || 'avc' => 'H.264',
    'av1' => 'AV1',
    'vp9' => 'VP9',
    'mpeg2video' => 'MPEG-2',
    'mpeg4' => 'MPEG-4',
    'vc1' => 'VC-1',
    'aac' => 'AAC',
    'ac3' => 'AC3',
    'eac3' => 'E-AC3',
    'truehd' => 'TrueHD',
    'dts' || 'dca' => 'DTS',
    'flac' => 'FLAC',
    'opus' => 'Opus',
    'mp3' => 'MP3',
    'subrip' || 'srt' => 'SRT',
    'ass' || 'ssa' => 'ASS',
    'pgssub' || 'pgs' => 'PGS',
    'dvdsub' || 'dvd_subtitle' => 'VobSub',
    'webvtt' || 'vtt' => 'WebVTT',
    'mov_text' => 'TX3G',
    _ => codec.toUpperCase(),
  };
}
