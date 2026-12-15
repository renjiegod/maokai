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

int favoriteTime(EmbyItem item, Map<String, int> times) {
  final recorded = times[item.id] ?? 0;
  if (recorded > 0) return recorded;
  return (item.userData.favoritedAt ?? item.dateCreated)
          ?.millisecondsSinceEpoch ??
      0;
}

/// Emby's DateCreated is a library date, not necessarily when the user
/// favorited the item. A fresh favorite may be on the last server page.
List<EmbyItem> orderFavorites(
  List<EmbyItem> items,
  Map<String, int> times, {
  bool descending = true,
}) {
  final ordered = sortFavorites(
    [...items],
    EmbyQuery(sortBy: const ['DateCreated'], descending: descending),
    (item) => favoriteTime(item, times),
    itemOf: (item) => item,
  );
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
  bool maokai = false,
}) async {
  final recorded = await times();
  if (maokai) {
    return _loadAccountFavorites(
      api,
      account,
      query,
      recorded,
      cancelToken,
      people: people,
    );
  }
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
    if (!pages.add(embyStorageKey(rows.map((item) => item.id)))) {
      break;
    }
    items.addAll(rows);
    if (total == null ? rows.length < limit : items.length >= total) break;
  }
  final result = people || query.sortBy.firstOrNull == 'DateCreated'
      ? orderFavorites(items, recorded, descending: query.descending)
      : uniqueFavorites(items);
  if (query.isRandom) result.shuffle();
  return EmbyPage(result, total: result.length);
}

/// Fetch only the IDs saved by this Maokai user. Do not send IsFavorite:
/// it describes the Emby user's list and would hide personal additions.
/// Restrict the response too, including on servers that ignore Ids.
Future<EmbyPage> _loadAccountFavorites(
  EmbyApi api,
  EmbyAccount account,
  EmbyQuery query,
  Map<String, int> times,
  CancelToken cancelToken, {
  bool people = false,
}) async {
  const limit = 80;
  final ids = [
    for (final entry in times.entries)
      if (entry.value > 0) entry.key,
  ];
  final items = <EmbyItem>[];
  final types = people ? const ['Person'] : query.includeTypes;
  for (
    var start = 0;
    start < ids.length && !cancelToken.isCancelled;
    start += limit
  ) {
    final batch = ids.skip(start).take(limit).toSet();
    final request = query.copyWith(
      ids: batch.toList(),
      filters: query.filters.difference(const {'IsFavorite'}),
      includeTypes: types,
      sortBy: query.isRandom ? const ['SortName'] : null,
    );
    var offset = 0;
    final seen = <String>{};
    while (!cancelToken.isCancelled) {
      final page = await api.browse(
        account,
        request,
        startIndex: offset,
        limit: limit,
        cancelToken: cancelToken,
      );
      final before = seen.length;
      for (final item in page.items) {
        if (batch.contains(item.id) &&
            seen.add(item.id) &&
            (types.isEmpty || types.contains(item.type))) {
          items.add(item);
        }
      }
      offset += page.items.length;
      if (before == seen.length ||
          seen.length == batch.length ||
          offset >= (page.total ?? batch.length)) {
        break;
      }
    }
  }
  final result = sortFavorites(
    items,
    query,
    (item) => favoriteTime(item, times),
    itemOf: (item) => item,
  );
  final unique = uniqueFavorites(result);
  return EmbyPage(unique, total: unique.length);
}

/// Apply the same ordering across ID batches and across account boundaries.
List<T> sortFavorites<T>(
  List<T> rows,
  EmbyQuery query,
  int Function(T) added, {
  required EmbyItem Function(T) itemOf,
}) {
  if (query.isRandom) return rows..shuffle();
  final field = query.sortBy.firstOrNull;
  num? value(T row) => switch (field) {
    'DateCreated' => switch (added(row)) {
      0 => null,
      final time => time,
    },
    'ProductionYear' => itemOf(row).productionYear,
    'PremiereDate' => itemOf(row).premiereDate?.millisecondsSinceEpoch,
    'CommunityRating' => itemOf(row).communityRating,
    'CriticRating' => itemOf(row).criticRating,
    'Runtime' => itemOf(row).runtimeTicks,
    'DatePlayed' => itemOf(row).userData.lastPlayedDate?.millisecondsSinceEpoch,
    'PlayCount' => itemOf(row).userData.playCount,
    _ => null,
  };
  return rows..sort((a, b) {
    final left = value(a);
    final right = value(b);
    if (left == null && right != null) return 1;
    if (right == null && left != null) return -1;
    final cmp = left?.compareTo(right!) ?? 0;
    if (cmp != 0) return query.descending ? -cmp : cmp;
    final name = itemOf(a).name
        .toLowerCase()
        .compareTo(itemOf(b).name.toLowerCase());
    if (name != 0) {
      return field == 'SortName' && query.descending ? -name : name;
    }
    return itemOf(a).id.compareTo(itemOf(b).id);
  });
}
