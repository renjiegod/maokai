import 'dart:convert';

import '../subtitles/web_client.dart';

/// A title's IMDb rating.
class ImdbRating {
  const ImdbRating({
    required this.id,
    required this.rating,
    required this.votes,
    this.rank,
    this.chart,
  });

  /// Reads the rating saved by [toJson].
  static ImdbRating? fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final rating = json['rating'];
    if (id is! String || rating is! num) return null;
    final votes = json['votes'];
    final rank = json['rank'];
    final chart = json['chart'];
    return ImdbRating(
      id: id,
      rating: rating.toDouble(),
      votes: votes is num ? votes.toInt() : 0,
      rank: rank is num ? rank.toInt() : null,
      chart: chart is String ? chart : null,
    );
  }

  /// tt followed by digits.
  final String id;

  /// Out of 10.
  final double rating;
  final int votes;

  /// The place in [chart], for titles in IMDb's Top 250 lists.
  final int? rank;

  /// Top 250 or Top 250 TV.
  final String? chart;

  Uri get url => Uri.https('www.imdb.com', '/title/$id/');

  Map<String, Object?> toJson() => {
    'id': id,
    'rating': rating,
    'votes': votes,
    'rank': ?rank,
    'chart': ?chart,
  };
}

/// Whether [id] is an IMDb title ID such as tt0111161.
bool isImdbId(String id) => _imdbId.hasMatch(id);

/// Reads the reply of IMDb's rating widget data, a JSONP call such as
/// `imdb.rating.run({...})`. Returns null for titles nobody has rated.
ImdbRating? parseImdbRating(String text, String id) {
  final start = text.indexOf('(');
  final end = text.lastIndexOf(')');
  if (start < 0 || end <= start) {
    throw const FormatException('Not an IMDb rating reply');
  }
  final decoded = jsonDecode(text.substring(start + 1, end));
  final resource = decoded is Map ? decoded['resource'] : null;
  if (resource is! Map) throw const FormatException('No rating resource');
  final rating = resource['rating'];
  if (rating is! num || rating <= 0) return null;
  final votes = resource['ratingCount'];
  int? rank;
  String? chart;
  final top = resource['topRank'];
  if (top is num && top > 0 && top <= 250) {
    rank = top.toInt();
    chart = 'Top 250';
  }
  final others = resource['otherRanks'];
  if (rank == null && others is List) {
    for (final entry in others) {
      if (entry is! Map) continue;
      final place = entry['rank'];
      final label = entry['label'];
      if (place is num && place > 0 && place <= 250 && label is String) {
        rank = place.toInt();
        chart = label;
        break;
      }
    }
  }
  return ImdbRating(
    id: id,
    rating: rating.toDouble(),
    votes: votes is num ? votes.toInt() : 0,
    rank: rank,
    chart: chart,
  );
}

/// Reads ratings from the data IMDb publishes for its embeddable rating
/// widget. It needs no key and is cached for a day by IMDb's CDN.
class ImdbClient {
  ImdbClient(this._web);

  final WebClient _web;

  /// The rating of [id], or null when IMDb has no rating for it.
  Future<ImdbRating?> rating(String id) async {
    if (!isImdbId(id)) return null;
    final response = await _web.get(
      Uri.parse(
        'https://p.media-imdb.com/static-content/documents/v1/title/$id/'
        'ratings%3Fjsonp=imdb.rating.run:imdb.api.title.ratings/data.json',
      ),
      maxBytes: 64 << 10,
    );
    // The CDN denies titles it has no rating document for.
    if (response.statusCode == 403 || response.statusCode == 404) return null;
    if (!response.ok) {
      throw WebException(
        'IMDb 返回 HTTP ${response.statusCode}。',
        statusCode: response.statusCode,
      );
    }
    try {
      return parseImdbRating(response.text, id);
    } on FormatException {
      throw const WebException('IMDb 返回了无法识别的评分数据。');
    }
  }
}

final _imdbId = RegExp(r'^tt\d{5,10}$');
