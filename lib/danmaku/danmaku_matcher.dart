import '../emby/emby.dart';
import 'dandanplay_client.dart';

final _extension = RegExp(
  r'\.(mkv|mp4|m4v|avi|ts|m2ts|mov|wmv|flv|rmvb|webm|iso|strm|mpg|mpeg)$',
  caseSensitive: false,
);
final _brackets = RegExp(r'\[[^\]]*\]|【[^】]*】');
final _yearInParens = RegExp(r'[(（]\s*(?:19|20)\d{2}\s*[)）]');
final _episodeMarker = RegExp(
  r'(?:^|[\s._\-])(?:S\d{1,2}\s*E\d{1,4}|EP?\s?\d{1,4}(?![\dA-Za-z]))'
  r'|第\s*[\d一二三四五六七八九十百]+\s*[集话話回]',
  caseSensitive: false,
);
final _dashSuffix = RegExp(r'\s+[-–—]\s+(.+)$');
final _tagLike = RegExp(
  r'^(?:第?\s*\d{1,4}\s*[集话話回]?|EP?\s?\d{1,4}|'
  r'.*(?:\d{3,4}p|4k|web|bd|blu-?ray|hevc|x26[45]|h\.?26[45]|aac|flac|'
  r'hdr|10bit|mp4|mkv|简|繁|chs|cht|gb|big5).*)$',
  caseSensitive: false,
);
final _qualityTokens = RegExp(
  r'(?<![A-Za-z0-9])(?:\d{3,4}p|4k|uhd|hevc|avc|x26[45]|h\.?26[45]|aac|'
  r'flac|ddp?\d?\.?\d?|atmos|dts(?:-?hd)?(?:-?ma)?|truehd|e?ac-?3|'
  r'web-?dl|webrip|web|blu-?ray|bdrip|bd|hdtv|'
  r'hdr10?\+?|dv|10bit|8bit|remux|proper|repack|chs|cht|gb|big5)'
  r'(?![A-Za-z0-9])',
  caseSensitive: false,
);
final _releaseYear = RegExp(r'(?<=\s)(?:19|20)\d{2}(?=\s|$)');
final _liveActionWords = RegExp(
  r'真人|剧场版|劇場版|电影版|電影版|实写|實寫|live[\s-]?action|the movie',
  caseSensitive: false,
);

/// Cleans a series, movie or file name into a search keyword: drops the
/// extension, `[…]` groups, episode markers and what follows them, quality
/// tags, dash suffixes that are episode or quality tags, and subtitles
/// after a colon, but keeps names such as "Re:Zero".
String cleanTitle(String raw) {
  var text = raw.trim();
  var fileLike = _extension.hasMatch(text);
  text = text.replaceFirst(_extension, '');
  final groups = _brackets
      .allMatches(text)
      .map((match) => match[0]!.substring(1, match[0]!.length - 1).trim())
      .toList();
  text = text.replaceAll(_brackets, ' ').replaceAll(_yearInParens, ' ');
  if (text.trim().isEmpty && groups.isNotEmpty) {
    // Fansub names like "[Group][Title][01][1080p]" keep the title in a group.
    final candidates = groups
        .where((group) => !_tagLike.hasMatch(group) && group.length > 1)
        .toList();
    if (candidates.isNotEmpty) {
      text = candidates.reduce((a, b) => b.length > a.length ? b : a);
    }
  }
  // Dotted file names: "Show.Name.S01E02.1080p".
  if (!text.trim().contains(' ') && '.'.allMatches(text).length >= 2 ||
      text.contains('_')) {
    text = text.replaceAll(RegExp(r'[._]'), ' ');
    fileLike = true;
  }
  final marker = _episodeMarker.firstMatch(text);
  if (marker != null && marker.start > 0) {
    text = text.substring(0, marker.start);
  }
  final dash = _dashSuffix.firstMatch(text);
  if (dash != null && _tagLike.hasMatch(dash[1]!.trim())) {
    text = text.substring(0, dash.start);
  }
  fileLike |= _qualityTokens.hasMatch(text);
  text = text.replaceAll(_qualityTokens, ' ');
  // Release names put the year after the title: "Title 2020 1080p".
  final year = fileLike ? _releaseYear.firstMatch(text) : null;
  if (year != null) text = text.substring(0, year.start);
  text = _dropColonSubtitle(text);
  text = text
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[\s\-–—_.·:：]+|[\s\-–—_.·:：]+$'), '');
  return text.isEmpty ? raw.trim() : text;
}

String _dropColonSubtitle(String text) {
  final full = text.indexOf('：');
  final ascii = text.indexOf(RegExp(r':\s'));
  final cut = [full, ascii].where((index) => index > 0).fold<int>(-1, (a, b) {
    return a < 0 || b < a ? b : a;
  });
  if (cut <= 0) return text;
  final left = text.substring(0, cut).trim();
  final cjk = RegExp(r'[぀-ヿ㐀-鿿]').allMatches(left).length;
  final latin = RegExp('[A-Za-z]').allMatches(left).length;
  // "Re：从零开始…" and "Re: Zero" keep their short prefix.
  return cjk >= 2 || latin >= 4 ? left : text;
}

/// Lower case without spaces or punctuation, with full-width letters and
/// digits folded to ASCII, for comparing titles.
String normalizeTitle(String text) {
  final folded = String.fromCharCodes(
    text.runes.map(
      (rune) => rune >= 0xFF01 && rune <= 0xFF5E ? rune - 0xFEE0 : rune,
    ),
  ).toLowerCase();
  return folded.replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');
}

const _chineseDigits = {
  '一': 1,
  '二': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
  '十': 10,
};

int? _number(String value) =>
    int.tryParse(value) ??
    (value.length == 2 && value.startsWith('十')
        ? 10 + (_chineseDigits[value[1]] ?? 0)
        : value.length == 2 && value.endsWith('十')
        ? (_chineseDigits[value[0]] ?? 0) * 10
        : value.length == 3 && value[1] == '十'
        ? (_chineseDigits[value[0]] ?? 0) * 10 + (_chineseDigits[value[2]] ?? 0)
        : _chineseDigits[value]);

/// The season a title names, e.g. 第二季, Season 2 or 2nd Season.
int? seasonInTitle(String title) {
  final chinese = RegExp(r'第\s*([\d一二三四五六七八九十]+)\s*[季期部]').firstMatch(title);
  if (chinese != null) return _number(chinese[1]!);
  final english = RegExp(
    r'season\s*(\d+)|(\d+)(?:st|nd|rd|th)\s+season|(?<![A-Za-z])S(\d{1,2})(?!\d)',
    caseSensitive: false,
  ).firstMatch(title);
  if (english != null) {
    return int.tryParse(english[1] ?? english[2] ?? english[3]!);
  }
  return null;
}

/// The episode number in a file or episode name: S01E02, 第2集, EP02,
/// "Title - 02" or "[02]".
int? episodeInName(String name) {
  final patterns = [
    RegExp(r'S\d{1,2}\s*E(\d{1,4})', caseSensitive: false),
    RegExp(r'第\s*([\d一二三四五六七八九十]+)\s*[集话話回]'),
    RegExp(r'(?<![A-Za-z])EP?\s?(\d{1,4})(?![\dA-Za-z])', caseSensitive: false),
    RegExp(r'\s[-–—]\s(\d{1,4})(?:v\d)?(?:\s|\[|\(|\.|$)'),
    RegExp(r'\[(\d{1,4})(?:v\d)?\]'),
    RegExp(r'^#?(\d{1,4})(?:\s|$|\.)'),
  ];
  for (final pattern in patterns) {
    final match = pattern.firstMatch(name);
    if (match != null) return _number(match[1]!);
  }
  return null;
}

int? _seasonInName(String name) {
  final match = RegExp(
    r'S(\d{1,2})\s*E\d',
    caseSensitive: false,
  ).firstMatch(name);
  return match == null ? seasonInTitle(name) : int.parse(match[1]!);
}

/// What to look up on the danmaku server for the title on screen.
class DanmakuTarget {
  const DanmakuTarget({
    required this.keyword,
    required this.seriesKey,
    this.episode,
    this.season,
    this.movie = false,
  });

  /// The cleaned search keyword.
  final String keyword;

  /// Identifies the series (or movie) for remembered picks and offsets.
  final String seriesKey;
  final int? episode;
  final int? season;
  final bool movie;
}

/// The danmaku search for [item]. Titles that play directly without Emby
/// metadata, such as network files, match by [fileName].
DanmakuTarget danmakuTarget(EmbyItem item, {String? fileName}) {
  final series = item.seriesName?.trim();
  if (item.type == 'Episode' && series != null && series.isNotEmpty) {
    return DanmakuTarget(
      keyword: cleanTitle(series),
      seriesKey: 'series:${item.seriesId ?? normalizeTitle(series)}',
      episode: item.episodeNumber,
      season: item.seasonNumber,
    );
  }
  final name = fileName?.trim();
  if (name != null && name.isNotEmpty) {
    final episode = episodeInName(name);
    final keyword = cleanTitle(name);
    return DanmakuTarget(
      keyword: keyword,
      seriesKey: 'file:${normalizeTitle(keyword)}',
      episode: episode,
      season: _seasonInName(name),
      movie: episode == null,
    );
  }
  return DanmakuTarget(
    keyword: cleanTitle(item.name),
    seriesKey: 'item:${item.id}',
    episode: item.type == 'Episode' ? item.episodeNumber : null,
    season: item.seasonNumber,
    movie: item.type != 'Episode',
  );
}

// UHD decorates titles with a year, category and source. Keep those in
// manual search results, but compare just the work's name when ranking.
final _sourceSuffix = RegExp(
  r'\s*(?:[（(]\d{4}[）)])?\s*【[^】]+】\s*from\s+.+$',
  caseSensitive: false,
);

/// How well [anime] fits [target]; higher is better.
int scoreAnime(DandanAnime anime, DanmakuTarget target) {
  final query = normalizeTitle(target.keyword);
  final name = anime.title.replaceFirst(_sourceSuffix, '');
  final title = normalizeTitle(name);
  var score = 0;
  if (query.isNotEmpty && title == query) {
    score += 40;
  } else if (query.isNotEmpty && title.startsWith(query)) {
    score += 25;
  } else if (query.isNotEmpty &&
      (title.contains(query) || (title.length >= 2 && query.contains(title)))) {
    score += 10;
  }
  final ova = anime.type == 'ova' || anime.type == 'tvspecial';
  final liveAction =
      _liveActionWords.hasMatch(name) &&
      !_liveActionWords.hasMatch(target.keyword);
  if (target.movie) {
    if (anime.isMovie) {
      score += 20;
    } else if (anime.isTv) {
      score -= 10;
    }
    if (liveAction && !anime.isMovie) score -= 35;
  } else {
    if (anime.isTv && score > 0) score += 20;
    if (anime.isMovie || ova) score -= 10;
    if (liveAction) score -= 35;
    final episode = target.episode;
    final count = anime.episodeCount;
    if (episode != null && count != null && count > 0) {
      score += count >= episode ? 10 : -15;
    }
    final wanted = target.season ?? 1;
    final named = seasonInTitle(name);
    if (named != null) {
      score += named == wanted ? 15 : -10;
    } else if (wanted > 1) {
      score -= 5;
    }
  }
  return score;
}

/// The lowest score an automatic match accepts.
const autoMatchThreshold = 30;

/// [animes] ordered from the best fit for [target].
List<({DandanAnime anime, int score})> rankAnime(
  List<DandanAnime> animes,
  DanmakuTarget target,
) {
  final ranked = [
    for (final anime in animes)
      (anime: anime, score: scoreAnime(anime, target)),
  ];
  ranked.sort((a, b) => b.score.compareTo(a.score));
  return ranked;
}

/// The episode of a dandanplay title that matches Emby episode [number]
/// shifted by [delta]: by its number, else a number in its title, else its
/// position in the list. Movies take the first entry.
DandanEpisode? pickEpisode(
  List<DandanEpisode> episodes, {
  int? number,
  int delta = 0,
  bool movie = false,
}) {
  if (episodes.isEmpty) return null;
  if (number == null) {
    return movie || episodes.length == 1 ? episodes.first : null;
  }
  final wanted = number + delta;
  for (final episode in episodes) {
    if (episode.number == wanted) return episode;
  }
  for (final episode in episodes) {
    if (episodeInName(episode.title) == wanted) return episode;
  }
  final index = wanted - 1;
  return index >= 0 && index < episodes.length ? episodes[index] : null;
}

/// The number of [episode] for remembering a manual pick, from its number,
/// title or position in [episodes].
int? episodeNumberOf(DandanEpisode episode, List<DandanEpisode> episodes) {
  if (episode.number != null) return episode.number;
  final named = episodeInName(episode.title);
  if (named != null) return named;
  final index = episodes.indexWhere((candidate) => candidate.id == episode.id);
  return index < 0 ? null : index + 1;
}
