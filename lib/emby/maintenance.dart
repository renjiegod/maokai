import 'models.dart';

/// How Emby refreshes an item and everything below it, and what it may
/// replace.
class EmbyRefresh {
  const EmbyRefresh._(
    this.mode, {
    this.replaceMetadata = false,
    this.replaceImages = false,
  });

  /// 扫描媒体库文件: finds new, changed and removed files and reads
  /// metadata only for new items.
  static const scan = EmbyRefresh._('Default');

  /// 补全缺失: downloads the metadata and images items lack.
  static const missing = EmbyRefresh._('FullRefresh');

  /// 全部替换: downloads all metadata again over what items have, and
  /// their images too with [images].
  const EmbyRefresh.replaceAll({bool images = false})
    : this._('FullRefresh', replaceMetadata: true, replaceImages: images);

  /// Emby's MetadataRefreshMode and ImageRefreshMode.
  final String mode;
  final bool replaceMetadata;
  final bool replaceImages;

  @override
  bool operator ==(Object other) =>
      other is EmbyRefresh &&
      other.mode == mode &&
      other.replaceMetadata == replaceMetadata &&
      other.replaceImages == replaceImages;

  @override
  int get hashCode => Object.hash(mode, replaceMetadata, replaceImages);

  @override
  String toString() =>
      'EmbyRefresh($mode, metadata: $replaceMetadata, images: $replaceImages)';
}

/// What a movie or series lacks that scraping fills in.
enum MissingMetadata {
  /// No TMDb, IMDb or TVDb id: no provider recognised the title.
  match('未匹配'),
  overview('无简介'),
  poster('无海报');

  const MissingMetadata(this.label);

  final String label;

  /// Provider ids that show a title was matched.
  static const providers = {'tmdb', 'imdb', 'tvdb'};

  /// What [item] lacks, in this order; empty when it looks scraped.
  static Set<MissingMetadata> of(EmbyItem item) => {
    if (!item.providerIds.entries.any(
      (entry) =>
          providers.contains(entry.key.toLowerCase()) &&
          entry.value.trim().isNotEmpty,
    ))
      match,
    if (item.overview?.trim().isEmpty ?? true) overview,
    if (item.primaryImageTag == null) poster,
  };
}

/// A title the server's metadata providers found for 手动匹配, as Emby's
/// RemoteSearchResult.
class EmbyRemoteMatch {
  const EmbyRemoteMatch(this.json);

  /// The result as the server sent it. Applying the match sends it back
  /// unchanged.
  final Map<String, dynamic> json;

  String get name => embyString(json['Name']) ?? '未命名';

  int? get year =>
      embyInt(json['ProductionYear']) ?? embyDate(json['PremiereDate'])?.year;

  String? get overview => embyString(json['Overview'])?.trim();

  /// The provider that found it, such as TheMovieDb.
  String? get provider => embyString(json['SearchProviderName']);

  String? get imageUrl => embyString(json['ImageUrl']);

  /// [imageUrl] at poster size where the provider has one; TMDb links to
  /// originals of several megabytes.
  String? get previewUrl => imageUrl?.replaceFirstMapped(
    RegExp(r'^(https?://image\.tmdb\.org/t/p/)original/'),
    (match) => '${match.group(1)}w342/',
  );
}
