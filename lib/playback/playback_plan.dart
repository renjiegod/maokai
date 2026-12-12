import 'package:uuid/uuid.dart';

import '../emby/emby.dart';
import 'player_engine.dart';

enum DeliveryMode {
  original('原画', 'DirectPlay'),
  serverStream('服务端串流', 'DirectStream'),
  transcode('转码', 'Transcode');

  const DeliveryMode(this.label, this.playMethod);
  final String label;
  final String playMethod;
}

int toTicks(Duration time) => time.inMicroseconds * 10;
Duration fromTicks(int? ticks) =>
    Duration(microseconds: ((ticks ?? 0) ~/ 10).clamp(0, 1 << 52));

Map<String, Object?> deviceProfile(
  Map<String, Object?> caps, {
  int? bitrate,
  bool compatibilityTranscode = false,
}) {
  final videos = [
    if (caps['hasH264'] != false) 'h264',
    if (caps['hasHevc'] == true) 'hevc',
    if (caps['hasAv1'] == true) 'av1',
  ];
  final audio = [
    'aac',
    'mp3',
    'flac',
    'opus',
    'vorbis',
    if (caps['hasAc3'] == true) 'ac3',
    if (caps['hasEac3'] == true) 'eac3',
    if (caps['hasDts'] == true) 'dts',
    if (caps['hasTrueHd'] == true) 'truehd',
  ];
  return {
    'Name': 'Maokai',
    'MaxStreamingBitrate': bitrate ?? 120000000,
    'SupportedMediaTypes': 'Video',
    'DirectPlayProfiles': [
      {
        'Type': 'Video',
        'Container': 'mp4,mkv,m4v,mov,webm',
        'VideoCodec': videos.join(','),
        'AudioCodec': audio.join(','),
      },
    ],
    'TranscodingProfiles': [
      {
        'Type': 'Video',
        'Context': 'Streaming',
        'Protocol': 'hls',
        'Container': 'ts',
        'VideoCodec': 'h264',
        'AudioCodec': 'aac',
        'MaxAudioChannels': '2',
        if (compatibilityTranscode) 'MaxWidth': 1920,
        if (compatibilityTranscode) 'MaxHeight': 1080,
        'MinSegments': 1,
        'BreakOnNonKeyFrames': false,
      },
    ],
    'CodecProfiles': [
      if (caps['hasHevc'] == true && caps['hasHevcMain10'] == false)
        {
          'Type': 'Video',
          'Codec': 'hevc',
          'Conditions': [
            {
              'Condition': 'LessThanEqual',
              'Property': 'VideoBitDepth',
              'Value': '8',
              'IsRequired': true,
            },
          ],
        },
      if (caps['maxWidth'] is int && (caps['maxWidth'] as int) > 0)
        {
          'Type': 'Video',
          'Conditions': [
            {
              'Condition': 'LessThanEqual',
              'Property': 'Width',
              'Value': caps['maxWidth'].toString(),
              'IsRequired': false,
            },
          ],
        },
    ],
    'SubtitleProfiles': [
      for (final format in ['srt', 'subrip', 'vtt', 'webvtt'])
        for (final method in ['Embed', 'External'])
          {'Format': format, 'Method': method},
      if (caps['ass'] == true)
        for (final format in ['ass', 'ssa'])
          for (final method in ['Embed', 'External'])
            {'Format': format, 'Method': method},
      if (caps['pgs'] == true)
        for (final format in ['pgs', 'pgssub', 'hdmv_pgs_subtitle'])
          {'Format': format, 'Method': 'Embed'},
      for (final format in [
        'ass',
        'ssa',
        'pgs',
        'pgssub',
        'hdmv_pgs_subtitle',
        'dvdsub',
        'vobsub',
      ])
        {'Format': format, 'Method': 'Encode'},
    ],
  };
}

class PlaybackPlan {
  const PlaybackPlan({
    required this.source,
    required this.url,
    required this.playSessionId,
    required this.mode,
    required this.hls,
    required this.subtitles,
    this.reason,
  });

  final EmbyMediaSource source;
  final Uri url;
  final String playSessionId;
  final DeliveryMode mode;
  final bool hls;
  final List<PlayerSubtitle> subtitles;
  final String? reason;

  static PlaybackPlan resolve({
    required EmbyApi api,
    required EmbyAccount account,
    required EmbyItem item,
    required EmbyPlaybackInfo info,
    String? sourceId,
    bool originalOnly = false,
    bool forceTranscode = false,
    int? bitrate,
    Set<String> subtitleFormats = const {'srt', 'subrip', 'vtt', 'webvtt'},
  }) {
    final options =
        <({EmbyMediaSource source, DeliveryMode mode, String? path})>[];
    for (final source in info.mediaSources) {
      if (source.id.isEmpty || (sourceId != null && source.id != sourceId)) {
        continue;
      }
      final withinBitrate = bitrate == null || (source.bitrate ?? 0) <= bitrate;
      if (!forceTranscode && withinBitrate && source.supportsDirectPlay) {
        options.add((source: source, mode: DeliveryMode.original, path: null));
      }
      if (!originalOnly &&
          !forceTranscode &&
          withinBitrate &&
          source.supportsDirectStream &&
          source.directStreamUrl != null) {
        options.add((
          source: source,
          mode: DeliveryMode.serverStream,
          path: source.directStreamUrl,
        ));
      }
      if (!originalOnly &&
          source.supportsTranscoding &&
          source.transcodingUrl != null) {
        options.add((
          source: source,
          mode: DeliveryMode.transcode,
          path: source.transcodingUrl,
        ));
      }
    }
    if (options.isEmpty) {
      throw EmbyException(
        EmbyErrorKind.server,
        originalOnly ? '当前设备无法原画播放这份片源。' : 'Emby 没有返回可播放的媒体版本。',
      );
    }
    var selected = options.first;
    for (final option in options.skip(1)) {
      if (option.mode.index < selected.mode.index) selected = option;
    }
    final source = selected.source;
    final uri = selected.path == null
        ? null
        : api.resolveMediaUri(account, selected.path!);
    final session =
        uri?.queryParameters.entries
            .where((entry) => entry.key.toLowerCase() == 'playsessionid')
            .firstOrNull
            ?.value ??
        info.playSessionId ??
        const Uuid().v4();
    final url =
        uri ??
        api.staticMediaUri(
          account,
          item.id,
          mediaSourceId: source.id,
          playSessionId: session,
        );
    final hls =
        url.path.toLowerCase().endsWith('.m3u8') ||
        (selected.mode == DeliveryMode.transcode &&
            source.transcodingSubProtocol?.toLowerCase() == 'hls');
    final subtitles = <PlayerSubtitle>[];
    for (final stream in source.streams) {
      final format = stream.codec?.toLowerCase();
      final delivery = stream.deliveryMethod?.toLowerCase();
      final path = stream.deliveryUrl;
      if (stream.type.toLowerCase() != 'subtitle' ||
          (!stream.isExternal && delivery != 'external') ||
          delivery == 'encode' ||
          path == null ||
          !subtitleFormats.contains(format)) {
        continue;
      }
      final mimeType = switch (format) {
        'vtt' || 'webvtt' => 'text/vtt',
        'ass' || 'ssa' => 'text/x-ssa',
        _ => 'application/x-subrip',
      };
      try {
        subtitles.add(
          PlayerSubtitle(
            api.resolveMediaUri(account, path),
            stream.index,
            mimeType,
            stream.title ?? stream.language ?? '字幕 ${stream.index}',
            stream.language,
          ),
        );
      } on EmbyException {
        // Optional external tracks remain unavailable outside the verified route.
      }
    }
    return PlaybackPlan(
      source: source,
      url: url,
      playSessionId: session,
      mode: selected.mode,
      hls: hls,
      subtitles: subtitles,
      reason: url.queryParameters.entries
          .where((entry) => entry.key.toLowerCase() == 'transcodereasons')
          .firstOrNull
          ?.value,
    );
  }
}
