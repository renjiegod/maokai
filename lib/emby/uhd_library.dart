import 'models.dart';

/// Stream IDs do not necessarily identify the same item in the Emby API.
class UhdTitle {
  UhdTitle._(this.title, this.type, Map<String, dynamic> data)
    : original = embyString(data['origin_title']),
      poster = embyString(data['poster_url']),
      year = embyInt(data['release_year']),
      tmdb = embyString(data['tmdb_id']),
      imdb = embyString(data['imdb_id']),
      score = embyDouble(data['rating']),
      genres = embyObjects(data['genres'])
          .map((g) => embyString(g['name']))
          .nonNulls
          .take(3)
          .toList(),
      airDate = embyString(embyObject(data['schedule'])['air_date']),
      estimated = embyObject(data['schedule'])['estimated'] == true;

  final String title, type;
  final String? original, tmdb, imdb, airDate, poster;
  final int? year;
  final double? score;
  final List<String> genres;
  final bool estimated;

  static List<UhdTitle> parse(Object? items, {required bool calendar}) {
    final titles = <UhdTitle>[];
    for (final row in embyObjects(items)) {
      final name = embyString(row['title'])?.trim();
      if (name == null || name.isEmpty) continue;
      final type = switch (row['type']) {
        'movie' => 'Movie',
        'tv' => 'Series',
        null when calendar => 'Series',
        _ => null,
      };
      if (type != null) titles.add(UhdTitle._(name, type, row));
    }
    return titles;
  }

  EmbyItem? match(List<EmbyItem> candidates) {
    final exact = <EmbyItem>[];
    final byName = <EmbyItem>[];
    final names = {title, original};
    for (final item in candidates) {
      if (item.type != type || item.isVirtual) continue;
      final ids = item.providerIds.map((k, v) => MapEntry(k.toLowerCase(), v));
      final comparisons = [
        if (tmdb != null && tmdb != '0' && ids['tmdb'] != null)
          tmdb == ids['tmdb'],
        if (imdb != null && ids['imdb'] != null) imdb == ids['imdb'],
      ];
      if (comparisons.contains(false)) continue;
      if (comparisons.isNotEmpty) {
        exact.add(item);
      } else if (year != null &&
          year! > 0 &&
          item.productionYear == year &&
          (names.contains(item.name) ||
              item.originalTitle != null &&
                  names.contains(item.originalTitle))) {
        byName.add(item);
      }
    }
    return (exact.isNotEmpty ? exact : byName).singleOrNull;
  }
}
