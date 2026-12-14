import 'dart:async';

import 'package:flutter/widgets.dart';

import '../audio/mpv_audio.dart';
import '../emby/emby.dart';
import '../subtitles/subtitle_style.dart';
import 'anime4k.dart';

enum EngineState { idle, buffering, playing, paused, ended, error }

class PlayerTrack {
  const PlayerTrack({
    required this.id,
    required this.label,
    this.language,
    this.format,
    this.streamIndex,
    this.selected = false,
    this.supported = true,
  });

  final String id;
  final String label;
  final String? language;
  final String? format;
  final int? streamIndex;
  final bool selected;
  final bool supported;

  factory PlayerTrack.fromMap(Map<Object?, Object?> map) => PlayerTrack(
    id: map['id'].toString(),
    label: (map['label'] ?? map['language'] ?? map['id']).toString(),
    language: map['language'] as String?,
    format: map['format'] as String?,
    streamIndex:
        map['streamIndex'] as int? ?? externalStreamIndex(map['formatId']),
    selected: map['selected'] == true,
    supported: map['supported'] != false,
  );

  /// The Emby stream index of a side-loaded subtitle, whose native format ID
  /// keeps the `external:<index>` ID given to the player, possibly prefixed.
  static int? externalStreamIndex(Object? formatId) => formatId is String
      ? int.tryParse(
          RegExp(r'external:(\d+)$').firstMatch(formatId)?.group(1) ?? '',
        )
      : null;
}

/// How the video fills the player surface.
enum VideoFit {
  contain('适应画面'),
  cover('填充裁切'),
  fill('拉伸铺满'),
  ratio16x9('强制 16:9'),
  ratio4x3('强制 4:3');

  const VideoFit(this.label);

  final String label;

  /// The display aspect ratio forced on the video, if any.
  double? get aspectRatio => switch (this) {
    ratio16x9 => 16 / 9,
    ratio4x3 => 4 / 3,
    _ => null,
  };
}

class PlayerSnapshot {
  const PlayerSnapshot({
    this.generation = -1,
    this.state = EngineState.idle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffered = Duration.zero,
    this.seekable = false,
    this.firstFrame = false,
    this.speed = 1,
    this.audioTracks = const [],
    this.subtitleTracks = const [],
    this.errorCode,
    this.errorStatus,
    this.errorDetails = const {},
    this.errorStack,
    this.videoWidth,
    this.videoHeight,
    this.videoCodec,
    this.audioCodec,
    this.droppedFrames,
    this.hardwareDecoder,
    this.audioDecoder,
    this.decoderRetry,
    this.tunneling,
    this.inPictureInPicture = false,
  });

  final int generation;
  final EngineState state;
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final bool seekable;
  final bool firstFrame;
  final double speed;
  final List<PlayerTrack> audioTracks;
  final List<PlayerTrack> subtitleTracks;
  final String? errorCode;
  final int? errorStatus;
  final Map<String, Object?> errorDetails;
  final StackTrace? errorStack;
  final int? videoWidth;
  final int? videoHeight;
  final String? videoCodec;
  final String? audioCodec;
  final int? droppedFrames;
  final String? hardwareDecoder;
  final String? audioDecoder;
  final String? decoderRetry;
  final bool? tunneling;
  final bool inPictureInPicture;
}

class PlayerSubtitle {
  const PlayerSubtitle(
    this.url,
    this.index,
    this.mimeType,
    this.label,
    this.language,
  );

  final Uri url;
  final int index;
  final String mimeType;
  final String label;
  final String? language;

  String get id => 'external:$index';

  Map<String, Object?> toMap() => {
    'id': id,
    'url': url.toString(),
    'mimeType': mimeType,
    'label': label,
    'language': language,
  };
}

class PlayerOpen {
  const PlayerOpen({
    required this.generation,
    required this.diagnosticId,
    required this.url,
    required this.route,
    required this.headers,
    required this.position,
    required this.subtitles,
    this.hls = false,
    this.playWhenReady = true,
    this.relay = true,
  });

  final int generation;
  final String diagnosticId;
  final Uri url;
  final EmbyRoute route;
  final Map<String, String> headers;
  final Duration position;
  final List<PlayerSubtitle> subtitles;
  final bool hls;
  final bool playWhenReady;

  /// Whether desktop playback reads the URL through the credential relay.
  /// DLNA streams from other apps carry no Emby credentials and may redirect
  /// to other hosts, so they open directly.
  final bool relay;
}

abstract class PlayerEngine {
  Stream<PlayerSnapshot> get snapshots;
  Duration get startupTimeout => const Duration(seconds: 35);
  Duration? get stallTimeout => null;
  Widget surface();

  Future<Map<String, Object?>> capabilities();
  Future<void> open(PlayerOpen request);
  Future<void> play();
  Future<void> pause();
  Future<bool> seek(Duration position);
  Future<void> speed(double value);

  /// Player volume from 0 to 1, used when a DLNA controller sets it.
  Future<void> volume(double value) async {}

  /// The fits [fit] can apply. Engines without a choice return an empty set.
  Set<VideoFit> get supportedFits => const {};
  Future<void> fit(VideoFit value) async {}
  bool get supportsSubtitleDelay => false;
  Future<void> subtitleDelay(Duration offset) async {}

  /// Whether [addSubtitle] can add a subtitle file while a title plays.
  /// Without it, the controller reopens the title with the file side-loaded.
  bool get supportsAddingSubtitles => false;

  /// Adds [subtitle] to the playing title and shows it.
  Future<void> addSubtitle(PlayerSubtitle subtitle) async {}

  /// Draws text subtitles in [style] from now on, also for titles opened
  /// later. Engines without a way to style subtitles ignore it.
  Future<void> subtitleStyle(SubtitleStyle style) async {}

  /// Whether [anime4k] can run Anime4K shaders, which needs mpv.
  bool get supportsAnime4k => false;

  /// Runs the Anime4K shaders of [preset] on the video, or none when null.
  Future<void> anime4k(Anime4kPreset? preset) async {}

  Future<bool> pictureInPicture() async => false;
  MpvAudio? get onlineAudio => null;
  Future<void> selectAudio(String id);
  Future<void> selectSubtitle(String? id);
  Future<void> stop();
  Future<void> dispose();
}

/// Thrown when an engine command times out or is waiting for a timed-out
/// command to finish.
class EngineUnresponsive implements Exception {
  const EngineUnresponsive(
    this.message, {
    this.diagnosticId,
    this.diagnosticContext = const {},
  });

  /// Shown to the user: what happened and what still works.
  final String message;
  final String? diagnosticId;
  final Map<String, Object?> diagnosticContext;

  @override
  String toString() => 'EngineUnresponsive: $message';
}
