import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../diagnostics.dart';
import '../subtitles/web_client.dart';
import 'douban.dart';
import 'imdb.dart';

export 'douban.dart' show DoubanSubject, doubanBaseTitle, normalizeTitle;
export 'imdb.dart' show ImdbRating;

/// What identifies a film or a series on Douban.
class DoubanQuery {
  const DoubanQuery({
    this.doubanId,
    this.imdbId,
    this.titles = const [],
    this.year,
    this.tv = false,
    this.season,
  });

  /// From the server's metadata, when it uses a Douban plugin.
  final String? doubanId;

  /// The film's or the series' IMDb ID. Douban links a series' IMDb ID to
  /// its first season.
  final String? imdbId;

  /// Names to match Douban's titles against when there is no ID.
  final List<String> titles;

  /// The film's year, or the year the series started.
  final int? year;
  final bool tv;

  /// The season of a series to rate. Douban rates each season on its own.
  final int? season;

  bool get isEmpty =>
      doubanId == null && imdbId == null && titles.every((t) => t.isEmpty);

  String get key => jsonEncode([
    doubanId,
    imdbId,
    for (final title in titles) normalizeTitle(title),
    year,
    tv,
    season,
  ]);
}

/// Douban and IMDb ratings for detail pages. Lookups are kept on this
/// device for days, so opening a page again does not ask either site.
class ExternalRatings {
  ExternalRatings({this._web, RatingsCache? cache, this._diagnostics})
    : _cache = cache ?? RatingsCache();

  static const ratingAge = Duration(days: 3);
  static const linkAge = Duration(days: 30);
  static const missAge = Duration(days: 1);

  final WebClient? _web;
  final RatingsCache _cache;
  final DiagnosticLog? _diagnostics;
  late final WebClient _client = _web ?? IoWebClient();
  late final _douban = DoubanClient(_client);
  late final _imdb = ImdbClient(_client);
  final _pending = <String, Future<Object?>>{};
  Future<void> _doubanTurn = Future.value();

  /// IMDb's rating of [imdbId], or null when there is none or it cannot be
  /// read now.
  Future<ImdbRating?> imdb(String imdbId) async {
    if (!isImdbId(imdbId)) return null;
    try {
      return await _once('imdb:$imdbId', () async {
        final key = 'imdb:$imdbId';
        final cached = await _cache.read(key);
        if (cached != null) {
          return cached.isEmpty ? null : ImdbRating.fromJson(cached);
        }
        final rating = await _imdb.rating(imdbId);
        await _cache.write(
          key,
          rating?.toJson() ?? const {},
          rating == null ? missAge : ratingAge,
        );
        return rating;
      });
    } catch (error, stack) {
      _report('查询 IMDb 评分', 'imdb_lookup_failed', error, stack);
      return null;
    }
  }

  /// The Douban subject for [query], or null when none matches it surely
  /// or Douban cannot be read now.
  Future<DoubanSubject?> douban(DoubanQuery query) async {
    if (query.isEmpty) return null;
    try {
      return await _once('douban:${query.key}', () => _findDouban(query));
    } catch (error, stack) {
      _report('查询豆瓣评分', 'douban_lookup_failed', error, stack);
      return null;
    }
  }

  Future<DoubanSubject?> _findDouban(DoubanQuery query) async {
    final id = await _baseId(query);
    if (id == null) return null;
    final subject = await _subject(id, tv: query.tv);
    final season = query.season;
    if (subject == null ||
        !query.tv ||
        season == null ||
        season < 1 ||
        (subject.season ?? 1) == season) {
      return subject;
    }
    final seasonId = await _seasonId(subject, season);
    if (seasonId == null) return subject;
    return await _subject(seasonId, tv: true) ?? subject;
  }

  /// The subject of the film or of the series' first season.
  Future<String?> _baseId(DoubanQuery query) async {
    final direct = query.doubanId;
    if (direct != null && RegExp(r'^\d{1,12}$').hasMatch(direct)) {
      return direct;
    }
    final imdbId = query.imdbId;
    if (imdbId != null && isImdbId(imdbId)) {
      final id = await _link(
        'douban-imdb:$imdbId',
        () => _turn(() => _douban.findByImdb(imdbId)),
      );
      if (id != null) return id;
    }
    final titles = {
      for (final title in query.titles)
        if (title.trim().isNotEmpty) title.trim(),
    }.take(2).toList();
    if (titles.isEmpty) return null;
    return _link('douban-title:${query.tv ? 'tv' : 'movie'}:${query.year}:'
        '${titles.map(normalizeTitle).join('|')}', () async {
      for (final title in titles) {
        final suggestions = await _turn(() => _douban.suggest(title));
        final match = pickDoubanSuggestion(
          suggestions,
          titles: titles,
          year: query.year,
          tv: query.tv,
        );
        if (match != null) return match.id;
      }
      return null;
    });
  }

  Future<String?> _seasonId(DoubanSubject first, int season) {
    final base = doubanBaseTitle(first.title);
    return _link('douban-season:${first.id}:$season', () async {
      final suggestions = await _turn(() => _douban.suggest(base));
      final names = {
        normalizeTitle(base),
        if (first.originalTitle case final String original)
          normalizeTitle(doubanBaseTitle(original)),
      }..remove('');
      return suggestions
          .where(
            (entry) =>
                entry.id != first.id &&
                entry.season == season &&
                (names.contains(normalizeTitle(doubanBaseTitle(entry.title))) ||
                    names.contains(
                      normalizeTitle(doubanBaseTitle(entry.subtitle ?? '')),
                    )),
          )
          .firstOrNull
          ?.id;
    });
  }

  Future<DoubanSubject?> _subject(String id, {required bool tv}) async {
    final key = 'douban-subject:$id';
    final cached = await _cache.read(key);
    if (cached != null) {
      return cached.isEmpty ? null : DoubanSubject.fromJson(cached);
    }
    final subject = await _turn(() => _douban.subject(id, tv: tv));
    await _cache.write(
      key,
      subject?.toJson() ?? const {},
      subject == null ? missAge : ratingAge,
    );
    return subject;
  }

  /// A Douban ID found by [find], kept for a month, or for a day when
  /// nothing was found.
  Future<String?> _link(String key, Future<String?> Function() find) async {
    final cached = await _cache.read(key);
    if (cached != null) return cached['id'] as String?;
    final id = await find();
    await _cache.write(key, {'id': ?id}, id == null ? missAge : linkAge);
    return id;
  }

  /// Asks Douban one request at a time, so that browsing quickly does not
  /// look like scraping.
  Future<T> _turn<T>(Future<T> Function() request) {
    final result = _doubanTurn.then((_) => request());
    _doubanTurn = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// Shares one lookup between callers asking for the same thing at once.
  Future<T> _once<T>(String key, Future<T> Function() lookup) {
    final pending = _pending[key];
    if (pending != null) return pending.then((value) => value as T);
    final future = lookup();
    _pending[key] = future;
    return future.whenComplete(() => _pending.remove(key));
  }

  void _report(String operation, String code, Object error, StackTrace stack) {
    (_diagnostics ?? DiagnosticLog.shared).record(
      operation: operation,
      code: code,
      message: error is WebException ? error.message : '查询失败。',
      statusCode: error is WebException ? error.statusCode : null,
      cause: error,
      stackTrace: error is WebException ? null : stack,
    );
  }
}

/// The suggestion that is surely the title: the same name and year, and a
/// film for films or a first season for series.
DoubanSuggestion? pickDoubanSuggestion(
  List<DoubanSuggestion> suggestions, {
  required List<String> titles,
  int? year,
  bool tv = false,
}) {
  final names = {for (final title in titles) normalizeTitle(title)}..remove('');
  if (names.isEmpty) return null;
  bool named(String? title) =>
      title != null && names.contains(normalizeTitle(doubanBaseTitle(title)));
  final candidates = suggestions
      .where(
        (entry) =>
            (named(entry.title) || named(entry.subtitle)) &&
            (tv ? (entry.season ?? 1) == 1 : entry.episodes == null),
      )
      .toList();
  if (year == null) return candidates.length == 1 ? candidates.single : null;
  return candidates.where((entry) => entry.year == year).firstOrNull ??
      candidates
          .where(
            (entry) => entry.year != null && (entry.year! - year).abs() == 1,
          )
          .firstOrNull;
}

/// Lookups kept in `external_ratings.json` under the app support folder.
/// Entries expire on their own and the oldest go first once [capacity] is
/// reached.
class RatingsCache {
  RatingsCache({
    Future<File> Function()? file,
    DateTime Function()? clock,
    this.capacity = 400,
  }) : _file = file ?? _defaultFile,
       _clock = clock ?? DateTime.now;

  /// A cache that is lost when the app quits, for tests.
  RatingsCache.memory({DateTime Function()? clock, this.capacity = 400})
    : _file = null,
      _clock = clock ?? DateTime.now;

  static Future<File> _defaultFile() async => File(
    p.join(
      (await getApplicationSupportDirectory()).path,
      'external_ratings.json',
    ),
  );

  final Future<File> Function()? _file;
  final DateTime Function() _clock;
  final int capacity;
  Map<String, _CacheEntry>? _entries;
  Future<void>? _loading;
  Future<void> _saving = Future.value();
  File? _target;

  /// The value saved under [key], or null when there is none or it expired.
  Future<Map<String, Object?>?> read(String key) async {
    await _load();
    final entry = _entries![key];
    if (entry == null) return null;
    if (!_clock().isBefore(entry.expires)) {
      _entries!.remove(key);
      return null;
    }
    return entry.value;
  }

  Future<void> write(
    String key,
    Map<String, Object?> value,
    Duration maxAge,
  ) async {
    await _load();
    final now = _clock();
    final entries = _entries!..[key] = _CacheEntry(value, now.add(maxAge), now);
    entries.removeWhere((_, entry) => !now.isBefore(entry.expires));
    if (entries.length > capacity) {
      final oldest = entries.entries.toList()
        ..sort((a, b) => a.value.saved.compareTo(b.value.saved));
      for (final entry in oldest.take(entries.length - capacity)) {
        entries.remove(entry.key);
      }
    }
    await _save();
  }

  Future<void> _load() => _loading ??= () async {
    _entries = {};
    final open = _file;
    if (open == null) return;
    try {
      final file = await open();
      _target = file;
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      final entries = decoded is Map ? decoded['entries'] : null;
      if (entries is! Map) return;
      for (final MapEntry(:key, :value) in entries.entries) {
        if (key is String && value is Map<String, Object?>) {
          final entry = _CacheEntry.fromJson(value);
          if (entry != null) _entries![key] = entry;
        }
      }
    } catch (error) {
      // Lookups still work; they are just not kept.
      debugPrint('Ratings cache unavailable: ${error.runtimeType}');
    }
  }();

  Future<void> _save() {
    final file = _target;
    if (file == null) return Future.value();
    final text = jsonEncode({
      'version': 1,
      'entries': {
        for (final MapEntry(:key, :value) in _entries!.entries)
          key: value.toJson(),
      },
    });
    final result = _saving.then((_) async {
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(text, flush: true);
      await temporary.rename(file.path);
    });
    _saving = result.catchError((Object error) {
      debugPrint('Ratings cache not saved: ${error.runtimeType}');
    });
    return _saving;
  }
}

class _CacheEntry {
  const _CacheEntry(this.value, this.expires, this.saved);

  static _CacheEntry? fromJson(Map<String, Object?> json) {
    final value = json['v'];
    final expires = json['e'];
    final saved = json['s'];
    if (value is! Map<String, Object?> || expires is! int || saved is! int) {
      return null;
    }
    return _CacheEntry(
      value,
      DateTime.fromMillisecondsSinceEpoch(expires),
      DateTime.fromMillisecondsSinceEpoch(saved),
    );
  }

  final Map<String, Object?> value;
  final DateTime expires;
  final DateTime saved;

  Map<String, Object?> toJson() => {
    'v': value,
    'e': expires.millisecondsSinceEpoch,
    's': saved.millisecondsSinceEpoch,
  };
}
