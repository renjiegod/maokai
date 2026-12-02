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
