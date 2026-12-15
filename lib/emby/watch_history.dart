import 'models.dart';

/// A snapshot of one movie or episode on one local calendar day.
/// Keep the original wall clock even if the device changes time zones.
class WatchEntry {
  const WatchEntry({
    required this.item,
    required this.watchedAt,
    required this.positionTicks,
    required this.runtimeTicks,
    required this.finished,
    this.imported = false,
    this.downloaded = false,
    this.storageId,
  });

  final EmbyItem item;
  final DateTime watchedAt;
  final int positionTicks;
  final int runtimeTicks;
  final bool finished;
  final bool imported;
  final bool downloaded;
  final String? storageId;

  String get day => dateKey(watchedAt);
  static String dateKey(DateTime date) =>
      date.toLocal().toIso8601String().substring(0, 10);

  /// Whitelist only display metadata. Never cache an Emby path, media
  /// source, request URL or player headers. Shares use folder-relative paths.
  Map<String, Object?> toJson() => {
    'Id': item.id,
    'Name': item.name,
    'Type': item.type,
    'ProductionYear': ?item.productionYear,
    'RunTimeTicks': runtimeTicks,
    'SeriesId': ?item.seriesId,
    'SeriesName': ?item.seriesName,
    'SeasonId': ?item.seasonId,
    'ParentIndexNumber': ?item.seasonNumber,
    'IndexNumber': ?item.episodeNumber,
    'ImageTags': {
      'Primary': ?item.primaryImageTag,
      'Thumb': ?item.thumbImageTag,
    },
    'BackdropImageTags': [?item.backdropImageTag],
    'SeriesPrimaryImageTag': ?item.seriesPrimaryImageTag,
    'ParentBackdropImageTags': [?item.parentBackdropImageTag],
    'ParentBackdropItemId': ?item.parentBackdropItemId,
    'ParentThumbItemId': ?item.parentThumbItemId,
    'ParentThumbImageTag': ?item.parentThumbImageTag,
    'SeriesThumbImageTag': ?item.seriesThumbImageTag,
    'UserData': {'Played': finished, 'PlaybackPositionTicks': positionTicks},
    if (imported) 'Imported': true,
    if (downloaded) 'Downloaded': true,
    if (storageId != null) ...{'StorageId': storageId, 'Path': item.path},
  };

  factory WatchEntry.fromJson(DateTime watchedAt, Map<String, dynamic> data) {
    final item = EmbyItem.fromJson(data);
    return WatchEntry(
      item: item,
      watchedAt: watchedAt,
      positionTicks: item.userData.positionTicks,
      runtimeTicks: item.runtimeTicks ?? 0,
      finished: item.userData.played,
      imported: data['Imported'] == true,
      downloaded: data['Downloaded'] == true,
      storageId: data['StorageId'] as String?,
    );
  }
}

/// Servers only retain the last play of each item. Never guess a date from
/// the library's creation time or from the position alone.
Iterable<WatchEntry> serverWatchEntries(
  Iterable<EmbyItem> items,
  DateTime now,
) sync* {
  for (final item in items) {
    final data = item.userData;
    final at = data.lastPlayedDate;
    if (!item.isPlayable ||
        item.id.isEmpty ||
        at == null ||
        at.isAfter(now) ||
        !(data.played || data.positionTicks > 0 || data.playCount > 0)) {
      continue;
    }
    yield WatchEntry(
      item: item,
      watchedAt: at.toLocal(),
      positionTicks: data.positionTicks,
      runtimeTicks: item.runtimeTicks ?? 0,
      finished: data.played && data.positionTicks == 0,
      imported: true,
    );
  }
}
