import '../emby/emby.dart';
import 'player_engine.dart';

/// A title that plays without asking an Emby server, such as a downloaded
/// copy or a file on network storage.
class DirectMedia {
  const DirectMedia({
    required this.url,
    this.headers = const {},
    this.subtitles = const [],
    this.defaultSubtitleIndex,
    this.source,
    this.label = '本地文件',
    this.hls = false,
    this.relay,
    this.route,
  });

  /// A `file:` URI for local files, or the http(s) address to stream.
  final Uri url;

  /// Request headers for http(s) addresses, e.g. storage credentials.
  final Map<String, String> headers;

  /// Side-loaded subtitles, e.g. files saved next to a download.
  final List<PlayerSubtitle> subtitles;

  /// Index of a side-loaded track to select when subtitles are enabled.
  final int? defaultSubtitleIndex;

  /// What is known about the file's streams, e.g. the Emby media source a
  /// download was made from. Null for files without metadata.
  final EmbyMediaSource? source;

  /// Where the title plays from, shown by the player, e.g. 离线 or the
  /// storage name.
  final String label;

  /// Whether [url] is an HLS playlist (e.g. `.m3u8`).
  final bool hls;

  /// Receiver-selected route for a cast. Other direct media keep their
  /// original file or storage transport.
  final EmbyRoute? route;

  /// Overrides whether desktop playback goes through the local relay.
  /// Defaults to true for network URLs and false for local files.
  final bool? relay;

  bool get isLocalFile => url.scheme == 'file';

  bool get useRelay => relay ?? !isLocalFile;
}

/// Plays some titles directly instead of streaming them from Emby.
///
/// The player asks [mediaFor] before each title. Direct titles skip Emby's
/// playback negotiation and session reports; [saveProgress] keeps how far
/// they were watched instead.
abstract class DirectPlayback {
  const DirectPlayback();

  /// Whether playback saves local resume points in the database.
  bool get persistResume => true;

  /// Identifies a saved network share, so history can reopen its folder
  /// without mistaking a local file for an Emby item.
  String? get storageId => null;

  /// The media for [item], or null to stream it from the Emby server.
  Future<DirectMedia?> mediaFor(EmbyItem item);

  /// Called while a direct title plays and when it stops. [finished] is true
  /// when it played to the end. Emby titles can sync this back later.
  Future<void> saveProgress(
    EmbyItem item,
    Duration position, {
    required bool finished,
  }) async {}
}
