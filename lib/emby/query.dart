/// Filters for `Users/{userId}/Items`, shared by libraries, favorites,
/// genres, people and search.
class EmbyQuery {
  const EmbyQuery({
    this.parentId,
    this.ids = const [],
    this.includeTypes = const ['Movie', 'Series'],
    this.recursive = true,
    this.sortBy = const ['SortName'],
    this.descending = false,
    this.filters = const {},
    this.genreIds = const [],
    this.years = const [],
    this.personIds = const [],
    this.studioIds = const [],
    this.tagIds = const [],
    this.searchTerm,
    this.resolution,
    this.minRating,
    this.excludeVirtual = true,
    this.tags = const [],
    this.officialRatings = const [],
    this.hasSubtitles,
    this.isFolder,
    this.mediaTypes = const [],
  });

  final String? parentId;
  final List<String> ids;

  /// Empty includes every type, which folder browsing needs.
  final List<String> includeTypes;
  final bool recursive;

  /// Emby sort fields, applied in order.
  final List<String> sortBy;
  final bool descending;

  /// Emby item filters: IsPlayed, IsUnplayed, IsFavorite, IsResumable.
  final Set<String> filters;
  final List<String> genreIds;
  final List<int> years;
  final List<String> personIds;
  final List<String> studioIds;
  final List<String> tagIds;
  final String? searchTerm;
  final EmbyResolution? resolution;

  /// Lowest community rating, from 0 to 10.
  final double? minRating;

  /// Hides episodes the library lists without a file.
  final bool excludeVirtual;

  /// Tag names; titles with any of them match.
  final List<String> tags;

  /// Content ratings such as PG-13; titles with any of them match.
  final List<String> officialRatings;

  /// True keeps titles with subtitles, false those without.
  final bool? hasSubtitles;

  /// False leaves out folders, series and collections, e.g. for 随机播放.
  final bool? isFolder;

  /// Emby media types such as Video.
  final List<String> mediaTypes;

  bool get isRandom => sortBy.contains('Random');

  /// Equal for queries that ask the server for the same list.
  String get signature =>
      parameters(startIndex: 0, limit: 0, fields: '').toString();

  /// How many filters narrow the list, for the filter button badge.
  int get narrowing =>
      filters.where((filter) => filter != 'IsFavorite').length +
      (genreIds.isEmpty ? 0 : 1) +
      (years.isEmpty ? 0 : 1) +
      (resolution == null ? 0 : 1) +
      (minRating == null ? 0 : 1) +
      (tags.isEmpty ? 0 : 1) +
      (officialRatings.isEmpty ? 0 : 1) +
      (hasSubtitles == null ? 0 : 1);

  EmbyQuery copyWith({
    String? parentId,
    List<String>? ids,
    List<String>? includeTypes,
    bool? recursive,
    List<String>? sortBy,
    bool? descending,
    Set<String>? filters,
    List<String>? genreIds,
    List<int>? years,
    List<String>? personIds,
    List<String>? studioIds,
    List<String>? tagIds,
    String? searchTerm,
    EmbyResolution? resolution,
    bool clearResolution = false,
    double? minRating,
    bool clearMinRating = false,
    bool? excludeVirtual,
    List<String>? tags,
    List<String>? officialRatings,
    bool? hasSubtitles,
    bool clearHasSubtitles = false,
    bool? isFolder,
    List<String>? mediaTypes,
  }) => EmbyQuery(
    parentId: parentId ?? this.parentId,
    ids: ids ?? this.ids,
    includeTypes: includeTypes ?? this.includeTypes,
    recursive: recursive ?? this.recursive,
    sortBy: sortBy ?? this.sortBy,
    descending: descending ?? this.descending,
    filters: filters ?? this.filters,
    genreIds: genreIds ?? this.genreIds,
    years: years ?? this.years,
    personIds: personIds ?? this.personIds,
    studioIds: studioIds ?? this.studioIds,
    tagIds: tagIds ?? this.tagIds,
    searchTerm: searchTerm ?? this.searchTerm,
    resolution: clearResolution ? null : resolution ?? this.resolution,
    minRating: clearMinRating ? null : minRating ?? this.minRating,
    excludeVirtual: excludeVirtual ?? this.excludeVirtual,
    tags: tags ?? this.tags,
    officialRatings: officialRatings ?? this.officialRatings,
    hasSubtitles: clearHasSubtitles ? null : hasSubtitles ?? this.hasSubtitles,
    isFolder: isFolder ?? this.isFolder,
    mediaTypes: mediaTypes ?? this.mediaTypes,
  );

  Map<String, Object?> parameters({
    required int startIndex,
    required int limit,
    required String fields,
  }) {
    final term = searchTerm?.trim();
    return {
      'ParentId': parentId,
      if (ids.isNotEmpty) 'Ids': ids.join(','),
      'SearchTerm': term == null || term.isEmpty ? null : term,
      'IncludeItemTypes': includeTypes.isEmpty ? null : includeTypes.join(','),
      'Recursive': recursive,
      'StartIndex': startIndex,
      'Limit': limit,
      // Emby ranks search results by relevance when no order is given.
      'SortBy': sortBy.isEmpty ? null : sortBy.join(','),
      'SortOrder': sortBy.isEmpty
          ? null
          : descending
          ? 'Descending'
          : 'Ascending',
      'Filters': filters.isEmpty ? null : (filters.toList()..sort()).join(','),
      'GenreIds': genreIds.isEmpty ? null : genreIds.join('|'),
      'Years': years.isEmpty ? null : years.join(','),
      'PersonIds': personIds.isEmpty ? null : personIds.join(','),
      'StudioIds': studioIds.isEmpty ? null : studioIds.join('|'),
      'TagIds': tagIds.isEmpty ? null : tagIds.join('|'),
      'IsHD': resolution == EmbyResolution.hd ? true : null,
      'Is4K': resolution == EmbyResolution.uhd ? true : null,
      'MinCommunityRating': minRating,
      'ExcludeLocationTypes': excludeVirtual ? 'Virtual' : null,
      'Tags': tags.isEmpty ? null : tags.join('|'),
      'OfficialRatings': officialRatings.isEmpty
          ? null
          : officialRatings.join('|'),
      'HasSubtitles': hasSubtitles,
      'IsFolder': isFolder,
      'MediaTypes': mediaTypes.isEmpty ? null : mediaTypes.join(','),
      'Fields': fields,
      'EnableUserData': true,
      'EnableTotalRecordCount': true,
    };
  }
}

enum EmbyResolution {
  hd('高清'),
  uhd('4K');

  const EmbyResolution(this.label);

  final String label;
}
