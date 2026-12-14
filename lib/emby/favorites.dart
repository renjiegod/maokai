import 'package:dio/dio.dart';

import 'api.dart';
import 'models.dart';
import 'query.dart';

/// Different copies can have different Emby IDs. Don't merge names or rely on
/// a show's external ID to identify an episode.
String _identity(EmbyItem item) {
  if (item.type == 'Episode') {
    if (item
        case EmbyItem(
          seriesId: final String series,
          seasonNumber: final int season,
          episodeNumber: final int episode,
        )
        when series.isNotEmpty) {
      return 'episode:$series:$season:$episode';
    }
  } else {
    for (final provider in const ['tmdb', 'imdb', 'tvdb']) {
      final id = item.providerIds[provider]?.trim().toLowerCase();
      if (id != null && id.isNotEmpty && id != '0') {
        return '${item.type}:$provider:$id';
      }
    }
  }
  return 'item:${item.id}';
}

List<EmbyItem> uniqueFavorites(Iterable<EmbyItem> items) {
  final ids = <String>{};
  final titles = <String>{};
  return [
    for (final item in items)
      if (item.id.isNotEmpty && ids.add(item.id) && titles.add(_identity(item)))
        item,
  ];
}

/// Emby's DateCreated is a library date, not necessarily when the user
/// favorited the item. A fresh favorite may be on the last server page.
List<EmbyItem> orderFavorites(
  List<EmbyItem> items,
  Map<String, int> times, {
  bool descending = true,
}) {
  int added(EmbyItem item) {
    final recorded = times[item.id] ?? 0;
    if (recorded > 0) return recorded;
    return (item.userData.favoritedAt ?? item.dateCreated)
            ?.millisecondsSinceEpoch ??
        0;
  }

  final ordered = [...items]
    ..sort((a, b) {
      final left = added(a);
      final right = added(b);
      if (left != right) {
        if (left == 0) return 1;
        if (right == 0) return -1;
        return descending ? right.compareTo(left) : left.compareTo(right);
      }
      final name = a.name.compareTo(b.name);
      return name != 0 ? name : a.id.compareTo(b.id);
    });
  return uniqueFavorites(ordered);
}

/// Count raw rows for the server cursor. Compatible servers may cap the
/// requested page size or ignore StartIndex entirely.
Future<EmbyPage> loadFavorites(
  EmbyApi api,
  EmbyAccount account,
  EmbyQuery query,
  Future<Map<String, int>> Function() times,
  CancelToken cancelToken, {
  bool people = false,
}) async {
  const limit = 200;
  // Page a stable order and shuffle once. Independent random requests can
  // leave gaps and duplicates, especially in a large collection.
  final request = query.isRandom
      ? query.copyWith(sortBy: const ['SortName'])
      : query;
  final items = <EmbyItem>[];
  final pages = <String>{};
  while (!cancelToken.isCancelled) {
    final page = people
        ? EmbyPage(
            await api.people(
              account,
              favoritesOnly: true,
              startIndex: items.length,
              limit: limit,
              cancelToken: cancelToken,
            ),
          )
        : await api.browse(
            account,
            request,
            startIndex: items.length,
            limit: limit,
            cancelToken: cancelToken,
          );
    final rows = page.items;
    final total = page.total;
    if (rows.isEmpty) break;
    if (total == null &&
        !pages.add(embyStorageKey(rows.map((item) => item.id)))) {
      break;
    }
    items.addAll(rows);
    if (total == null ? rows.length < limit : items.length >= total) break;
  }
  final result = people || query.sortBy.firstOrNull == 'DateCreated'
      ? orderFavorites(items, await times(), descending: query.descending)
      : uniqueFavorites(items);
  if (query.isRandom) result.shuffle();
  return EmbyPage(result, total: result.length);
}
