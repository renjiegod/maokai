import 'dart:async';

import 'package:flutter/widgets.dart';

import '../emby/emby.dart';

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
    streamIndex: map['streamIndex'] as int?,
    selected: map['selected'] == true,
    supported: map['supported'] != false,
  );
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
    this.videoCodec,
    this.audioCodec,
    this.droppedFrames,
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
  final String? videoCodec;
  final String? audioCodec;
  final int? droppedFrames;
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
  Widget surface();

  Future<Map<String, Object?>> capabilities();
  Future<void> open(PlayerOpen request);
  Future<void> play();
  Future<void> pause();
  Future<bool> seek(Duration position);
  Future<void> speed(double value);

  /// Player volume from 0 to 1, used when a DLNA controller sets it.
  Future<void> volume(double value) async {}
  bool get supportsSubtitleDelay => false;
  Future<void> subtitleDelay(Duration offset) async {}
  Future<bool> pictureInPicture() async => false;
  Future<void> selectAudio(String id);
  Future<void> selectSubtitle(String? id);
  Future<void> stop();
  Future<void> dispose();
}
