import 'dart:io';

import '../emby/emby.dart';
import '../playback/direct_media.dart';
import '../playback/player_engine.dart';
import 'download_manager.dart';
import 'download_models.dart';

/// What the player opens for a downloaded title: the title, the other
/// downloaded episodes of its series and where to start.
class OfflineSession {
  const OfflineSession({
    required this.item,
    required this.queue,
    required this.start,
  });

  final EmbyItem item;
  final List<EmbyItem> queue;
  final Duration start;
}

/// Plays downloaded titles from their files, without the Emby server, and
/// keeps the progress for [DownloadManager.syncProgress].
class OfflinePlayback extends DirectPlayback {
  const OfflinePlayback(this.downloads, this.account);

  final DownloadManager downloads;
  final EmbyAccount account;

  /// Opens [task] with the downloaded episodes of its series as the queue,
  /// so the previous, next and auto-next episodes play offline too. Each
  /// title starts from the newer of its offline and server progress.
  static Future<OfflineSession> session(
    DownloadManager downloads,
    DownloadTask task,
  ) async {
    final series = task.item.seriesId ?? task.item.seriesName;
    final episodes = <DownloadTask>[task];
    if (task.isEpisode) {
      for (final entry in downloads.completed(task.accountKey)) {
        if (entry == task ||
            !entry.isEpisode ||
            (entry.item.seriesId ?? entry.item.seriesName) != series) {
          continue;
        }
        // Episodes whose file was deleted would need the server.
        final path = entry.filePath;
        if (path != null && await File(path).exists()) episodes.add(entry);
      }
      episodes.sort(compareEpisodes);
    }
    final queue = [
      for (final entry in episodes)
        entry.withProgress(
          positionTicks: downloads.resumeState(entry).positionTicks,
          played: downloads.resumeState(entry).played,
        ),
    ];
    final item = queue.firstWhere((entry) => entry.id == task.itemId);
    return OfflineSession(
      item: item,
      queue: queue,
      start: Duration(microseconds: item.userData.positionTicks ~/ 10),
    );
  }

  static int compareEpisodes(DownloadTask a, DownloadTask b) {
    final season = (a.item.seasonNumber ?? 0).compareTo(
      b.item.seasonNumber ?? 0,
    );
    if (season != 0) return season;
    final episode = (a.item.episodeNumber ?? 0).compareTo(
      b.item.episodeNumber ?? 0,
    );
    return episode != 0 ? episode : a.item.name.compareTo(b.item.name);
  }

  @override
  Future<DirectMedia?> mediaFor(EmbyItem item) async {
    final task = downloads.task(account.key, item.id);
    final path = task?.filePath;
    if (task == null ||
        !task.completed ||
        path == null ||
        !await File(path).exists()) {
      return null;
    }
    return DirectMedia(
      url: Uri.file(path),
      subtitles: [
        // Embedded subtitles are already inside the downloaded file.
        for (final subtitle in task.subtitles)
          if (subtitle.external && await File(subtitle.path).exists())
            PlayerSubtitle(
              Uri.file(subtitle.path),
              subtitle.index,
              subtitle.mimeType,
              subtitle.label,
              subtitle.language,
            ),
      ],
      source: task.source,
      label: '离线',
    );
  }

  @override
  Future<void> saveProgress(
    EmbyItem item,
    Duration position, {
    required bool finished,
  }) =>
      downloads.recordProgress(account, item.id, position, finished: finished);
}
