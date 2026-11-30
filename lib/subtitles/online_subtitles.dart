import '../danmaku/danmaku_matcher.dart';
import '../emby/emby.dart';
import 'subtitle_file.dart';

/// A subtitle a provider found.
class OnlineSubtitleResult {
  const OnlineSubtitleResult({
    required this.provider,
    required this.id,
    required this.title,
    this.format,
    this.language,
    this.url,
    this.detail,
    this.hashMatch = false,
    this.score = 0,
  });

  /// The [OnlineSubtitleProvider.id] that found it.
  final String provider;

  /// What the provider needs to download it, e.g. Emby's subtitle ID.
  final String id;

  /// Usually the subtitle's file name.
  final String title;
  final String? format;
  final String? language;
  final Uri? url;

  /// Extra information to show, e.g. downloads or the source.
  final String? detail;

  /// Whether the provider matched the video file itself.
  final bool hashMatch;

  /// 0 to 100; see [scoreSubtitle].
  final int score;

  OnlineSubtitleResult withScore(int value) => OnlineSubtitleResult(
    provider: provider,
    id: id,
    title: title,
    format: format,
    language: language,
    url: url,
    detail: detail,
    hashMatch: hashMatch,
    score: value,
  );
}

/// Looks subtitles up and downloads them. Implementations: the Emby
/// server's own subtitle providers, Xunlei and SubtitleCat.
abstract class OnlineSubtitleProvider {
  String get id;
  String get label;
  Future<List<OnlineSubtitleResult>> search(String keyword);
  Future<SubtitleFile> download(OnlineSubtitleResult result);
}

/// What is known about the title on screen, for keywords and scores.
class SubtitleSearchInfo {
  const SubtitleSearchInfo({
    required this.title,
    required this.name,
    this.fileName,
    this.releaseCode,
    this.season,
    this.episode,
    this.year,
  });

  /// The cleaned series or movie title.
  final String title;

  /// The Emby title.
  final String name;

  /// The media file name without its folder or extension.
  final String? fileName;

  /// A release ID such as ABC-123 in the file or title.
  final String? releaseCode;
  final int? season;
  final int? episode;
  final int? year;
}

const _notCodes = {
  'WEB',
  'DTS',
  'DDP',
  'DD',
  'AAC',
  'AC',
  'HDR',
  'MP',
  'FLAC',
  'HEVC',
  'AVC',
  'TRUEHD',
  'ATMOS',
  'DV',
  'BD',
  'HDTV',
  'NF',
  'AMZN',
  'REMUX',
  'DOVI',
  'UHD',
  'SDR',
  'HLG',
  'OPUS',
  'EAC',
  'LPCM',
  'PCM',
  'XVID',
  'DIVX',
  'CH',
  'ID',
};

/// A release ID such as "ABC-123" in [text], upper-cased.
String? releaseCodeIn(String text) {
  for (final match in RegExp(
    r'(?<![A-Za-z0-9])([A-Za-z]{2,6})-(\d{2,5})(?![0-9A-Za-z])',
  ).allMatches(text)) {
    final letters = match[1]!.toUpperCase();
    if (_notCodes.contains(letters) || RegExp(r'^S\d').hasMatch(letters)) {
      continue;
    }
    return '$letters-${match[2]}';
  }
  return null;
}

String _baseName(String path) {
  final name = path.split(RegExp(r'[\\/]')).last;
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

/// What to search for [item], whose media file is [path] when known.
SubtitleSearchInfo subtitleSearchInfo(EmbyItem item, {String? path}) {
  final fileName = path == null || path.isEmpty ? null : _baseName(path);
  final series = item.seriesName?.trim();
  final episode = item.type == 'Episode' ? item.episodeNumber : null;
  final fromFile = fileName == null ? null : episodeInName(fileName);
  // The cleaned Emby title comes first; the file name is the fallback.
  final named = cleanTitle(
    item.type == 'Episode' && series != null && series.isNotEmpty
        ? series
        : item.name,
  );
  final title = named.isNotEmpty ? named : cleanTitle(fileName ?? '');
  return SubtitleSearchInfo(
    title: title.isEmpty ? item.name : title,
    name: item.name,
    fileName: fileName,
    releaseCode: releaseCodeIn(fileName ?? '') ?? releaseCodeIn(item.name),
    season: item.type == 'Episode' ? item.seasonNumber : null,
    episode: episode ?? fromFile,
    year: item.productionYear,
  );
}

String _cap(String text) {
  final trimmed = text.trim();
  return trimmed.length <= 80 ? trimmed : trimmed.substring(0, 80).trim();
}

/// The search keyword: a release ID, else the cleaned title (with SxxEyy
/// for episodes), else the file name, else the Emby title; at most 80
/// characters.
String subtitleKeyword(SubtitleSearchInfo info) {
  if (info.releaseCode case final String code) return code;
  if (info.title.trim().isNotEmpty) {
    final episode = info.episode;
    if (episode == null) return _cap(info.title);
    final season = (info.season ?? 1).toString().padLeft(2, '0');
    return _cap(
      '${info.title} S${season}E${episode.toString().padLeft(2, '0')}',
    );
  }
  if (info.fileName case final String file when file.trim().isNotEmpty) {
    return _cap(file);
  }
  return _cap(info.name);
}

final _chineseMarks = RegExp(
  r'简|繁|中文|中字|双语|chs|cht|zh|chi|chinese|gb|big5',
  caseSensitive: false,
);

/// How well [result] fits [info], from 0 to 100: 85 and above is a close
/// match, 70 good, 50 fair.
int scoreSubtitle(OnlineSubtitleResult result, SubtitleSearchInfo info) {
  if (result.hashMatch) return 98;
  final name = result.title;
  final normalized = normalizeTitle(name);
  var score = 30;
  final code = info.releaseCode;
  if (code != null) {
    final bare = normalizeTitle(code);
    if (normalized.contains(bare)) return 92;
    score -= 20;
  }
  final title = normalizeTitle(info.title);
  if (title.isNotEmpty && normalized.contains(title)) {
    score += 35;
  } else {
    final words = info.title
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((word) => word.length > 1)
        .toList();
    if (words.isNotEmpty) {
      final found = words.where(name.toLowerCase().contains).length;
      score += (25 * found / words.length).round();
    }
  }
  final file = info.fileName;
  if (file != null && file.length > 6) {
    final base = normalizeTitle(_baseName(name));
    final media = normalizeTitle(file);
    if (base.length > 6 && (media.contains(base) || base.contains(media))) {
      score += 15;
    }
  }
  final episode = info.episode;
  if (episode != null) {
    final found = episodeInName(name);
    final season = RegExp(
      r'S(\d{1,2})\s*E\d',
      caseSensitive: false,
    ).firstMatch(name);
    final seasonFound = season == null ? null : int.parse(season[1]!);
    if (found == episode &&
        (seasonFound == null ||
            info.season == null ||
            seasonFound == info.season)) {
      score += 20;
    } else if (found != null) {
      score -= 35;
    }
  }
  if (info.year case final int year when name.contains('$year')) score += 5;
  final language = result.language ?? '';
  if (_chineseMarks.hasMatch(name) || _chineseMarks.hasMatch(language)) {
    score += 8;
  }
  if (result.format == 'ass' || result.format == 'srt') score += 2;
  return score.clamp(0, 100);
}

String subtitleScoreLabel(int score) => score >= 85
    ? '高匹配'
    : score >= 70
    ? '较好'
    : score >= 50
    ? '一般'
    : '较低';

/// Whether a media file name marks a version with Chinese subtitles
/// burned in or bundled, where downloading more is pointless.
bool hasChineseSubtitleMark(String? name) =>
    name != null &&
    RegExp(
      r'中字|中文字幕|简中|繁中|简繁|双语|内封|内嵌|chs|cht|zh-?(cn|tw|hans|hant)',
      caseSensitive: false,
    ).hasMatch(name);
