import 'dart:convert';

import '../subtitles/web_client.dart';

/// A film, or one season of a series, as Douban lists it. Douban rates each
/// season of a series separately.
class DoubanSubject {
  const DoubanSubject({
    required this.id,
    required this.title,
    this.originalTitle,
    this.year,
    this.rating,
    this.ratingCount = 0,
    this.tv = false,
    this.episodes,
    this.genres = const [],
    this.countries = const [],
    this.languages = const [],
    this.durations = const [],
    this.releaseDates = const [],
    this.directors = const [],
    this.actors = const [],
    this.aliases = const [],
    this.honors = const [],
    this.intro,
  });

  /// Reads the subject from Douban's mobile API.
  static DoubanSubject? fromRexxar(Object? json) {
    if (json is! Map) return null;
    final id = _text(json['id']);
    final title = _text(json['title']);
    if (id == null || !_digits.hasMatch(id) || title == null) return null;
    final rating = json['rating'];
    final value = rating is Map ? _number(rating['value']) : null;
    final count = rating is Map ? _number(rating['count'])?.toInt() : null;
    return DoubanSubject(
      id: id,
      title: title,
      originalTitle: _text(json['original_title']),
      year: int.tryParse(_text(json['year']) ?? ''),
      rating: value != null && value > 0 ? value : null,
      ratingCount: count ?? 0,
      tv: json['is_tv'] == true || json['type'] == 'tv',
      episodes: switch (_number(json['episodes_count'])?.toInt()) {
        final int count when count > 0 => count,
        _ => null,
      },
      genres: _texts(json['genres']),
      countries: _texts(json['countries']),
      languages: _texts(json['languages']),
      durations: _texts(json['durations']),
      releaseDates: _texts(json['pubdate']),
      directors: _names(json['directors']).take(6).toList(),
      actors: _names(json['actors']).take(8).toList(),
      aliases: _texts(json['aka']).take(5).toList(),
      honors: [
        for (final honor in _list(json['honor_infos']))
          if (honor is Map)
            if (_text(honor['title']) case final String name)
              switch (_number(honor['rank'])?.toInt()) {
                final int rank when rank > 0 => '$name No.$rank',
                _ => name,
              },
      ],
      intro: _text(json['intro']),
    );
  }

  /// Reads a subject saved by [toJson].
  static DoubanSubject? fromJson(Map<String, Object?> json) {
    final id = _text(json['id']);
    final title = _text(json['title']);
    if (id == null || title == null) return null;
    return DoubanSubject(
      id: id,
      title: title,
      originalTitle: _text(json['originalTitle']),
      year: _number(json['year'])?.toInt(),
      rating: _number(json['rating']),
      ratingCount: _number(json['ratingCount'])?.toInt() ?? 0,
      tv: json['tv'] == true,
      episodes: _number(json['episodes'])?.toInt(),
      genres: _texts(json['genres']),
      countries: _texts(json['countries']),
      languages: _texts(json['languages']),
      durations: _texts(json['durations']),
      releaseDates: _texts(json['releaseDates']),
      directors: _texts(json['directors']),
      actors: _texts(json['actors']),
      aliases: _texts(json['aliases']),
      honors: _texts(json['honors']),
      intro: _text(json['intro']),
    );
  }

  final String id;

  /// The Chinese title. Seasons end in 第二季 and the like.
  final String title;
  final String? originalTitle;
  final int? year;

  /// Out of 10, or null while too few people have rated it.
  final double? rating;
  final int ratingCount;
  final bool tv;

  /// Episodes in this season, for series.
  final int? episodes;
  final List<String> genres;
  final List<String> countries;
  final List<String> languages;

  /// Such as 142分钟.
  final List<String> durations;

  /// Such as 2010-12-16(中国大陆).
  final List<String> releaseDates;
  final List<String> directors;
  final List<String> actors;
  final List<String> aliases;

  /// Chart places such as 豆瓣电影Top250 No.1.
  final List<String> honors;
  final String? intro;

  /// This subject's season of its series, from its title.
  int? get season => doubanSeason(title) ?? doubanSeason(originalTitle ?? '');

  Uri get url => Uri.https('movie.douban.com', '/subject/$id/');

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'originalTitle': ?originalTitle,
    'year': ?year,
    'rating': ?rating,
    'ratingCount': ratingCount,
    'tv': tv,
    'episodes': ?episodes,
    'genres': genres,
    'countries': countries,
    'languages': languages,
    'durations': durations,
    'releaseDates': releaseDates,
    'directors': directors,
    'actors': actors,
    'aliases': aliases,
    'honors': honors,
    'intro': ?intro,
  };
}

/// One entry of Douban's title suggestions.
class DoubanSuggestion {
  const DoubanSuggestion({
    required this.id,
    required this.title,
    this.subtitle,
    this.year,
    this.episodes,
  });

  final String id;
  final String title;

  /// Usually the original title.
  final String? subtitle;
  final int? year;

  /// Set for TV seasons, empty for films.
  final int? episodes;

  int? get season => doubanSeason(title) ?? doubanSeason(subtitle ?? '');
}

/// Subject IDs in the order Douban's site search lists them.
List<String> parseDoubanSearch(String html) {
  final ids = <String>[];
  for (final match in _searchResult.allMatches(html)) {
    final id = match.group(1) ?? match.group(2);
    if (id != null && !ids.contains(id)) ids.add(id);
  }
  return ids;
}

/// Reads `movie.douban.com/j/subject_suggest`. Throws [FormatException]
/// when the reply is not the suggestion list.
List<DoubanSuggestion> parseDoubanSuggestions(String text) {
  final decoded = jsonDecode(text);
  if (decoded is! List) throw const FormatException('Not a suggestion list');
  return [
    for (final entry in decoded)
      if (entry is Map)
        if ((_text(entry['id']), _text(entry['title']))
            case (final String id, final String title)
            when _digits.hasMatch(id))
          DoubanSuggestion(
            id: id,
            title: title,
            subtitle: _text(entry['sub_title']),
            year: int.tryParse(_text(entry['year']) ?? ''),
            episodes: int.tryParse(_text(entry['episode']) ?? ''),
          ),
  ];
}

/// The season in a title such as 绝命毒师 第二季 or Breaking Bad Season 2.
int? doubanSeason(String title) {
  final chinese = _chineseSeason.firstMatch(title);
  if (chinese != null) return chineseNumber(chinese.group(1)!);
  final english = _englishSeason.firstMatch(title);
  return english == null ? null : int.tryParse(english.group(1)!);
}

/// The title without its season: 绝命毒师 第二季 gives 绝命毒师.
String doubanBaseTitle(String title) =>
    title.replaceAll(_chineseSeason, '').replaceAll(_englishSeason, '').trim();

/// Parses 1 to 99 written as 二, 十二 or 二十一, or as digits.
int? chineseNumber(String text) {
  final digits = int.tryParse(text);
  if (digits != null) return digits;
  const values = {
    '零': 0,
    '〇': 0,
    '一': 1,
    '二': 2,
    '两': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  final ten = text.indexOf('十');
  if (ten < 0) return text.length == 1 ? values[text] : null;
  final tens = ten == 0 ? 1 : values[text.substring(0, ten)];
  final rest = text.substring(ten + 1);
  final ones = rest.isEmpty ? 0 : values[rest];
  if (tens == null || ones == null || ten > 1 || rest.length > 1) return null;
  return tens * 10 + ones;
}

/// Lower-cased with spaces and punctuation removed, for comparing titles.
String normalizeTitle(String title) =>
    title.toLowerCase().replaceAll(_punctuation, '');

/// Looks titles up on Douban. It has no public API, so this reads the pages
/// that its own site and mobile site use.
class DoubanClient {
  DoubanClient(this._web);

  final WebClient _web;

  /// The subject Douban links to [imdbId], found through its site search.
  Future<String?> findByImdb(String imdbId) async {
    final response = await _web.get(
      Uri.https('www.douban.com', '/search', {'cat': '1002', 'q': imdbId}),
      headers: const {'Accept-Language': 'zh-CN,zh;q=0.9'},
      maxBytes: 1 << 20,
    );
    _check(response, 'www.douban.com');
    return parseDoubanSearch(response.text).firstOrNull;
  }

  /// Films and seasons whose titles start like [query].
  Future<List<DoubanSuggestion>> suggest(String query) async {
    final response = await _web.get(
      Uri.https('movie.douban.com', '/j/subject_suggest', {'q': query}),
      maxBytes: 256 << 10,
    );
    _check(response, 'movie.douban.com');
    try {
      return parseDoubanSuggestions(response.text);
    } on FormatException {
      throw const WebException('豆瓣返回了无法识别的搜索结果。');
    }
  }

  /// The subject's rating and details, or null when Douban has no such
  /// subject. Douban redirects a series asked for as a film.
  Future<DoubanSubject?> subject(String id, {bool tv = false}) async {
    if (!_digits.hasMatch(id)) return null;
    final kind = tv ? 'tv' : 'movie';
    final response = await _web.get(
      Uri.https('m.douban.com', '/rexxar/api/v2/$kind/$id'),
      headers: {'Referer': 'https://m.douban.com/$kind/subject/$id/'},
      maxBytes: 1 << 20,
    );
    if (response.statusCode == 404) return null;
    _check(response, 'm.douban.com');
    try {
      final subject = DoubanSubject.fromRexxar(jsonDecode(response.text));
      if (subject == null) throw const FormatException('No subject');
      return subject;
    } on FormatException {
      throw const WebException('豆瓣返回了无法识别的条目信息。');
    }
  }

  /// Douban sends visitors it suspects of scraping to a check page.
  static void _check(WebResponse response, String host) {
    if (response.url.host != host) {
      throw WebException('豆瓣要求验证访问（${response.url.host}）。');
    }
    if (!response.ok) {
      throw WebException(
        '豆瓣返回 HTTP ${response.statusCode}。',
        statusCode: response.statusCode,
      );
    }
  }
}

final _digits = RegExp(r'^\d{1,12}$');
final _searchResult = RegExp(
  r"sid: (\d+), qcat: '1002'|movie\.douban\.com%2Fsubject%2F(\d+)%2F",
);
final _chineseSeason = RegExp(r'\s*第\s*([0-9零〇一二两三四五六七八九十]{1,3})\s*季');
final _englishSeason = RegExp(
  r'\s*\bSeason\s*(\d{1,2})\b',
  caseSensitive: false,
);
final _punctuation = RegExp(
  r'''[\s·・:：,，.。!！?？'"“”‘’()（）\[\]【】《》<>\-—–_/、&＆]+''',
);

String? _text(Object? value) => switch (value) {
  final String text when text.trim().isNotEmpty => text.trim(),
  final num number => '$number',
  _ => null,
};

double? _number(Object? value) => switch (value) {
  final num number => number.toDouble(),
  final String text => double.tryParse(text),
  _ => null,
};

List<Object?> _list(Object? value) => value is List ? value : const [];

List<String> _texts(Object? value) => [
  for (final entry in _list(value))
    if (_text(entry) case final String text) text,
];

List<String> _names(Object? value) => [
  for (final entry in _list(value))
    if (entry is Map)
      if (_text(entry['name']) case final String name) name,
];
