import '../emby/emby.dart';
import '../playback/direct_media.dart';
import '../playback/player_engine.dart';
import 'storage_client.dart';
import 'storage_models.dart';

/// A stable player id for a file, so its resume point survives restarts.
/// The path is hashed: these ids can reach the Emby server in artwork
/// requests, and share paths are none of its business.
String storageItemId(StorageConnection connection, String path) =>
    'net:${connection.id}:${embyStorageKey([connection.id, normalizeStoragePath(path)]).substring(0, 32)}';

/// The player's view of a video file on a share.
EmbyItem storageVideoItem(
  StorageConnection connection,
  StorageEntry video, {
  int positionTicks = 0,
}) => EmbyItem(
  id: storageItemId(connection, video.path),
  name: video.name,
  type: 'Video',
  path: video.path,
  userData: EmbyUserData(positionTicks: positionTicks),
);

/// A subtitle file next to a video, with what to call it in the player.
class SideSubtitle {
  const SideSubtitle(this.entry, this.label, this.language);

  final StorageEntry entry;
  final String label;
  final String? language;
}

/// Subtitles in [entries] that belong to [video]: same name, optionally
/// with a language tag such as `movie.chs.srt`. A folder with one video
/// gets every subtitle in it.
List<SideSubtitle> sideSubtitles(
  StorageEntry video,
  List<StorageEntry> entries,
) {
  final subtitles = entries.where((entry) => entry.isSubtitle).toList();
  final base = _stem(video.name).toLowerCase();
  final onlyVideo = entries.where((entry) => entry.isVideo).length == 1;
  final matches = <SideSubtitle>[];
  for (final subtitle in subtitles) {
    final stem = _stem(subtitle.name);
    final lower = stem.toLowerCase();
    String? tag;
    if (lower == base) {
      tag = '';
    } else if (lower.startsWith(base) &&
        const ['.', '_', '-', ' '].contains(lower[base.length])) {
      tag = stem.substring(base.length + 1);
    } else if (onlyVideo) {
      tag = stem;
    }
    if (tag == null) continue;
    final (label, language) = _describe(tag, subtitle.extension);
    matches.add(SideSubtitle(subtitle, label, language));
  }
  return matches;
}

String _stem(String name) {
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? name : name.substring(0, dot);
}

const _languages = <String, (String, String)>{
  'chs': ('简体中文', 'zh'),
  'sc': ('简体中文', 'zh'),
  'gb': ('简体中文', 'zh'),
  'zhs': ('简体中文', 'zh'),
  'hans': ('简体中文', 'zh'),
  'zh-hans': ('简体中文', 'zh'),
  'zh-cn': ('简体中文', 'zh'),
  '简体': ('简体中文', 'zh'),
  '简中': ('简体中文', 'zh'),
  'cht': ('繁体中文', 'zh'),
  'tc': ('繁体中文', 'zh'),
  'big5': ('繁体中文', 'zh'),
  'zht': ('繁体中文', 'zh'),
  'hant': ('繁体中文', 'zh'),
  'zh-hant': ('繁体中文', 'zh'),
  'zh-tw': ('繁体中文', 'zh'),
  'zh-hk': ('繁体中文', 'zh'),
  '繁体': ('繁体中文', 'zh'),
  '繁體': ('繁体中文', 'zh'),
  '繁中': ('繁体中文', 'zh'),
  'zh': ('中文', 'zh'),
  'chi': ('中文', 'zh'),
  'zho': ('中文', 'zh'),
  'chinese': ('中文', 'zh'),
  '中文': ('中文', 'zh'),
  '中字': ('中文', 'zh'),
  'en': ('English', 'en'),
  'eng': ('English', 'en'),
  'english': ('English', 'en'),
  '英文': ('English', 'en'),
  'ja': ('日本語', 'ja'),
  'jp': ('日本語', 'ja'),
  'jpn': ('日本語', 'ja'),
  'japanese': ('日本語', 'ja'),
  '日语': ('日本語', 'ja'),
  'ko': ('한국어', 'ko'),
  'kor': ('한국어', 'ko'),
  'korean': ('한국어', 'ko'),
};

(String, String?) _describe(String tag, String extension) {
  final lower = tag.toLowerCase();
  final whole = _languages[lower];
  if (whole != null) return whole;
  final found = <(String, String)>[];
  for (final token in lower.split(RegExp(r'[.\s_&+\-]+'))) {
    final language = _languages[token];
    if (language != null && !found.contains(language)) found.add(language);
  }
  if (found.isNotEmpty) {
    return (found.map((entry) => entry.$1).join(' / '), found.first.$2);
  }
  return (tag.isEmpty ? extension.toUpperCase() : tag, null);
}

/// Plays the videos of one folder of a share. The queue is the folder's
/// videos in display order, so next, previous and auto-next follow the
/// folder.
class StorageDirectPlayback extends DirectPlayback {
  StorageDirectPlayback({
    required this.connection,
    required this.client,
    required List<StorageEntry> entries,
  }) : _entries = List.unmodifiable(entries),
       videos = List.unmodifiable(entries.where((entry) => entry.isVideo));

  @override
  String get storageId => connection.id;

  final StorageConnection connection;
  final StorageClient client;
  final List<StorageEntry> _entries;
  final List<StorageEntry> videos;

  late final Map<String, StorageEntry> _byId = {
    for (final video in videos) storageItemId(connection, video.path): video,
  };

  /// The player queue, starting each video where it was left in [positions]
  /// (ticks by item id).
  List<EmbyItem> queue([Map<String, int> positions = const {}]) => [
    for (final video in videos)
      storageVideoItem(
        connection,
        video,
        positionTicks: positions[storageItemId(connection, video.path)] ?? 0,
      ),
  ];

  @override
  Future<DirectMedia?> mediaFor(EmbyItem item) async {
    final video = _byId[item.id];
    if (video == null) {
      throw const StorageException(EmbyErrorKind.notFound, '找不到这个文件。');
    }
    final subtitles = sideSubtitles(video, _entries);
    final published = await client.stream(
      video,
      subtitles: [for (final subtitle in subtitles) subtitle.entry],
    );
    final tracks = [
      for (final (index, subtitle) in subtitles.indexed)
        if (index < published.subtitles.length)
          PlayerSubtitle(
            published.subtitles[index],
            index,
            storageMimeType(subtitle.entry.name),
            subtitle.label,
            subtitle.language,
          ),
    ];
    return DirectMedia(
      url: published.url,
      subtitles: tracks,
      defaultSubtitleIndex: tracks.firstOrNull?.index,
      label: connection.title,
    );
  }

  /// Stops serving files once the player has closed.
  Future<void> close() => client.releaseStreams();
}
