import 'dart:convert';

import '../emby/emby.dart';

enum DownloadState {
  queued,
  downloading,
  paused,
  failed,
  completed;

  static DownloadState parse(Object? value) =>
      values.where((state) => state.name == value).firstOrNull ?? paused;
}

String downloadKey(String accountKey, String itemId) => '$accountKey/$itemId';

/// A text subtitle saved next to a download.
class DownloadedSubtitle {
  const DownloadedSubtitle({
    required this.index,
    required this.path,
    required this.format,
    required this.label,
    this.language,
    this.external = false,
    this.forced = false,
  });

  factory DownloadedSubtitle.fromJson(Map<String, dynamic> json) =>
      DownloadedSubtitle(
        index: embyInt(json['index']) ?? -1,
        path: embyString(json['path']) ?? '',
        format: embyString(json['format']) ?? 'srt',
        label: embyString(json['label']) ?? '字幕',
        language: embyString(json['language']),
        external: json['external'] == true,
        forced: json['forced'] == true,
      );

  /// The Emby stream index.
  final int index;
  final String path;

  /// srt, vtt or ass.
  final String format;
  final String label;
  final String? language;

  /// Whether the server keeps this subtitle in its own file. Embedded
  /// subtitles are also inside the downloaded video.
  final bool external;
  final bool forced;

  String get mimeType => switch (format) {
    'vtt' => 'text/vtt',
    'ass' || 'ssa' => 'text/x-ssa',
    _ => 'application/x-subrip',
  };

  Map<String, Object?> toJson() => {
    'index': index,
    'path': path,
    'format': format,
    'label': label,
    'language': ?language,
    'external': external,
    'forced': forced,
  };
}

/// How far a title was watched offline, waiting to be sent to Emby.
class PendingProgress {
  const PendingProgress({
    required this.accountKey,
    required this.itemId,
    required this.positionTicks,
    required this.played,
    required this.updatedAt,
  });

  final String accountKey;
  final String itemId;
  final int positionTicks;

  /// Whether it was watched to the end at least once.
  final bool played;
  final DateTime updatedAt;

  String get key => downloadKey(accountKey, itemId);
}

/// A title saved, or being saved, for offline playback.
///
/// The manager changes tasks in place and notifies its listeners.
class DownloadTask {
  DownloadTask({
    required this.accountKey,
    required this.itemId,
    required Map<String, Object?> itemJson,
    required this.state,
    required this.sortOrder,
    required this.createdAt,
    required this.updatedAt,
    this.mediaSourceId,
    Map<String, Object?>? sourceJson,
    this.totalBytes,
    this.receivedBytes = 0,
    this.error,
    this.filePath,
    this.posterPath,
    this.thumbPath,
    this.subtitles = const [],
    this.listed = true,
  }) : _itemJson = itemJson,
       item = EmbyItem.fromJson(itemJson),
       _sourceJson = sourceJson,
       source = sourceJson == null
           ? null
           : EmbyMediaSource.fromJson(sourceJson);

  /// Reads a saved row; null when the row is damaged.
  static DownloadTask? fromRow(Map<String, Object?> row) {
    try {
      final itemJson = jsonDecode(row['item_json']! as String);
      final sourceText = row['source_json'] as String?;
      final sourceJson = sourceText == null ? null : jsonDecode(sourceText);
      return DownloadTask(
        accountKey: row['account_key']! as String,
        itemId: row['item_id']! as String,
        itemJson: embyObject(itemJson),
        sourceJson: sourceJson == null ? null : embyObject(sourceJson),
        mediaSourceId: row['media_source_id'] as String?,
        totalBytes: row['total_bytes'] as int?,
        receivedBytes: row['received_bytes'] as int? ?? 0,
        state: DownloadState.parse(row['state']),
        error: row['error'] as String?,
        filePath: row['file_path'] as String?,
        posterPath: row['poster_path'] as String?,
        thumbPath: row['thumb_path'] as String?,
        subtitles: embyObjects(
          jsonDecode(row['subtitles_json'] as String? ?? '[]'),
        ).map(DownloadedSubtitle.fromJson).toList(),
        listed: row['listed'] != 0,
        sortOrder: row['sort_order'] as int? ?? 0,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          row['created_at'] as int? ?? 0,
        ),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          row['updated_at'] as int? ?? 0,
        ),
      );
    } on Object {
      return null;
    }
  }

  final String accountKey;
  final String itemId;
  Map<String, Object?> _itemJson;
  Map<String, Object?>? _sourceJson;

  /// The title as Emby described it when it was last online, including the
  /// server's watch progress at that time.
  EmbyItem item;

  /// The version being downloaded.
  String? mediaSourceId;
  EmbyMediaSource? source;
  int? totalBytes;
  int receivedBytes;
  DownloadState state;

  /// Why the download failed or is waiting, for the user.
  String? error;
  String? filePath;

  /// A portrait poster: the movie's, or the series' for an episode.
  String? posterPath;

  /// An episode's own still.
  String? thumbPath;
  List<DownloadedSubtitle> subtitles;

  /// Whether the download manager still lists it. 清除已完成 hides finished
  /// downloads from the list; they stay in 已下载.
  bool listed;
  int sortOrder;
  final DateTime createdAt;
  DateTime updatedAt;

  /// Bytes per second while downloading.
  double speed = 0;

  String get key => downloadKey(accountKey, itemId);
  Map<String, Object?> get itemJson => _itemJson;
  bool get isEpisode => item.type == 'Episode';
  bool get completed => state == DownloadState.completed;

  /// Paused by a lost connection rather than by the user; retried later.
  bool get waitingForNetwork => state == DownloadState.paused && error != null;

  /// Downloading, queued or about to retry.
  bool get active =>
      state == DownloadState.downloading ||
      state == DownloadState.queued ||
      waitingForNetwork;

  /// From 0 to 1, or null while the size is unknown.
  double? get progress {
    if (completed) return 1;
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (receivedBytes / total).clamp(0.0, 1.0);
  }

  /// Bytes the download takes on disk, about.
  int get storedBytes =>
      completed ? totalBytes ?? receivedBytes : receivedBytes;

  /// The file extension for the downloaded video.
  String get extension {
    final candidates = [
      ...?source?.container?.split(','),
      ?source?.path?.split('.').lastOrNull,
    ];
    for (final candidate in candidates) {
      final value = candidate.trim().toLowerCase();
      if (RegExp(r'^[a-z0-9]{2,5}$').hasMatch(value)) return value;
    }
    return 'mkv';
  }

  void updateItem(Map<String, Object?> json) {
    _itemJson = json;
    item = EmbyItem.fromJson(json);
  }

  void updateSource(EmbyMediaSource value) {
    final json = offlineSourceJson(value);
    _sourceJson = json;
    source = EmbyMediaSource.fromJson(json);
    mediaSourceId = value.id;
  }

  /// The item with other watch progress, e.g. progress made offline.
  EmbyItem withProgress({required int positionTicks, required bool played}) =>
      EmbyItem.fromJson({
        ..._itemJson,
        'UserData': {
          ...embyObject(_itemJson['UserData']),
          'PlaybackPositionTicks': positionTicks,
          'Played': played,
        },
      });

  Map<String, Object?> toRow() => {
    'account_key': accountKey,
    'item_id': itemId,
    'item_type': item.type,
    'title': item.name,
    'series_id': item.seriesId,
    'series_name': item.seriesName,
    'season_number': item.seasonNumber,
    'episode_number': item.episodeNumber,
    'media_source_id': mediaSourceId,
    'container': source == null ? null : extension,
    'total_bytes': totalBytes,
    'received_bytes': receivedBytes,
    'state': state.name,
    'error': error,
    'file_path': filePath,
    'poster_path': posterPath,
    'thumb_path': thumbPath,
    'subtitles_json': jsonEncode([
      for (final entry in subtitles) entry.toJson(),
    ]),
    'item_json': jsonEncode(_itemJson),
    'source_json': _sourceJson == null ? null : jsonEncode(_sourceJson),
    'listed': listed ? 1 : 0,
    'sort_order': sortOrder,
    'created_at': createdAt.millisecondsSinceEpoch,
    'updated_at': updatedAt.millisecondsSinceEpoch,
  };
}

/// What a download keeps of [item], in the shape [EmbyItem.fromJson] reads.
Map<String, Object?> offlineItemJson(EmbyItem item) => _compact({
  'Id': item.id,
  'Name': item.name,
  'Type': item.type,
  'Overview': item.overview,
  'ProductionYear': item.productionYear,
  'RunTimeTicks': item.runtimeTicks,
  'SeriesId': item.seriesId,
  'SeriesName': item.seriesName,
  'SeasonId': item.seasonId,
  if (item.type == 'Season')
    'IndexNumber': item.seasonNumber
  else
    'ParentIndexNumber': item.seasonNumber,
  if (item.type == 'Episode') 'IndexNumber': item.episodeNumber,
  'ImageTags': _compact({
    'Primary': item.primaryImageTag,
    'Thumb': item.thumbImageTag,
    'Logo': item.logoImageTag,
  }),
  'BackdropImageTags': [?item.backdropImageTag],
  'SeriesPrimaryImageTag': item.seriesPrimaryImageTag,
  'ParentBackdropImageTags': [?item.parentBackdropImageTag],
  'ParentBackdropItemId': item.parentBackdropItemId,
  'ParentThumbItemId': item.parentThumbItemId,
  'ParentThumbImageTag': item.parentThumbImageTag,
  'SeriesThumbImageTag': item.seriesThumbImageTag,
  'ParentLogoItemId': item.parentLogoItemId,
  'ParentLogoImageTag': item.parentLogoImageTag,
  'CommunityRating': item.communityRating,
  'CriticRating': item.criticRating,
  'OfficialRating': item.officialRating,
  'UserData': offlineUserDataJson(item.userData),
  'MediaSources': [
    for (final source in item.mediaSources) offlineSourceJson(source),
  ],
  'Chapters': [
    for (final chapter in item.mediaSegments)
      _compact({
        'StartPositionTicks': chapter.startTicks,
        'Name': chapter.name,
        'ImageTag': chapter.imageTag,
      }),
  ],
  'ParentId': item.parentId,
  'Genres': item.genres,
  'PremiereDate': item.premiereDate?.toIso8601String(),
  'DateCreated': item.dateCreated?.toIso8601String(),
  'Taglines': [?item.tagline],
  'ProviderIds': item.providerIds,
});

Map<String, Object?> offlineUserDataJson(EmbyUserData data) => _compact({
  'Played': data.played,
  'IsFavorite': data.isFavorite,
  'PlaybackPositionTicks': data.positionTicks,
  'PlayCount': data.playCount,
  'LastPlayedDate': data.lastPlayedDate?.toIso8601String(),
});

/// The streams of a downloaded version, without server delivery details.
Map<String, Object?> offlineSourceJson(EmbyMediaSource source) => _compact({
  'Id': source.id,
  'Name': source.name,
  'Container': source.container,
  'SupportsDirectPlay': true,
  'RunTimeTicks': source.runTimeTicks,
  'DefaultAudioStreamIndex': source.defaultAudioStreamIndex,
  'DefaultSubtitleStreamIndex': source.defaultSubtitleStreamIndex,
  'Bitrate': source.bitrate,
  'Size': source.size,
  'Protocol': source.protocol,
  'MediaStreams': [
    for (final stream in source.streams)
      _compact({
        'Index': stream.index,
        'Type': stream.type,
        'Codec': stream.codec,
        'Language': stream.language,
        'DisplayTitle': stream.title,
        'IsExternal': stream.isExternal,
        'IsForced': stream.isForced,
        'IsDefault': stream.isDefault,
        'Channels': stream.channels,
        'Width': stream.width,
        'Height': stream.height,
        'BitRate': stream.bitRate,
        'BitDepth': stream.bitDepth,
        'Profile': stream.profile,
        'VideoRange': stream.videoRange,
        'ExtendedVideoType': stream.extendedVideoType,
        'ChannelLayout': stream.channelLayout,
        'SampleRate': stream.sampleRate,
        'RealFrameRate': stream.frameRate,
      }),
  ],
});

Map<String, Object?> _compact(Map<String, Object?> json) =>
    json..removeWhere((_, value) => value == null);
