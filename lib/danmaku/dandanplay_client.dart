import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../subtitles/web_client.dart';
import 'danmaku_comment.dart';

const defaultDanmakuServer = 'https://api.dandanplay.net';

class DanmakuException implements Exception {
  const DanmakuException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// An anime (or other title) in dandanplay's catalogue.
class DandanAnime {
  const DandanAnime({
    required this.id,
    required this.title,
    this.type = '',
    this.typeDescription = '',
    this.episodeCount,
  });

  factory DandanAnime.fromJson(Map<Object?, Object?> json) => DandanAnime(
    id: _int(json['animeId']) ?? 0,
    title: (json['animeTitle'] ?? '').toString(),
    type: (json['type'] ?? '').toString(),
    typeDescription: (json['typeDescription'] ?? '').toString(),
    episodeCount: _int(json['episodeCount']),
  );

  final int id;
  final String title;

  /// tvseries, tvspecial, ova, movie, musicvideo, web, other, jpmovie,
  /// jpdrama or unknown.
  final String type;
  final String typeDescription;
  final int? episodeCount;

  bool get isMovie => type == 'movie' || type == 'jpmovie';
  bool get isTv => type == 'tvseries' || type == 'web';
}

class DandanEpisode {
  const DandanEpisode({required this.id, required this.title, this.number});

  factory DandanEpisode.fromJson(Map<Object?, Object?> json) => DandanEpisode(
    id: _int(json['episodeId']) ?? 0,
    title: (json['episodeTitle'] ?? '').toString(),
    // The API sends numbers as text, e.g. "1", "S1" for specials.
    number: _int(json['episodeNumber']),
  );

  final int id;
  final String title;
  final int? number;
}

int? _int(Object? value) => switch (value) {
  int() => value,
  num() => value.toInt(),
  String() => int.tryParse(value.trim()),
  _ => null,
};

/// A dandanplay-compatible danmaku API: the official server or a
/// self-hosted one such as danmu_api, whose base may include a path.
class DandanplayClient {
  DandanplayClient({
    required this.web,
    String server = defaultDanmakuServer,
    this.appId = '',
    this.appSecret = '',
    DateTime Function()? now,
  }) : base = _base(server),
       _now = now ?? DateTime.now;

  final WebClient web;
  final Uri base;
  final String appId;
  final String appSecret;
  final DateTime Function() _now;

  static Uri _base(String server) {
    var text = server.trim();
    if (text.isEmpty) text = defaultDanmakuServer;
    if (!text.contains('://')) text = 'https://$text';
    final parsed = Uri.tryParse(text);
    if (parsed == null ||
        !(parsed.scheme == 'https' || parsed.scheme == 'http') ||
        parsed.host.isEmpty) {
      throw const DanmakuException('弹幕服务器地址无效。');
    }
    final path = parsed.path.endsWith('/')
        ? parsed.path.substring(0, parsed.path.length - 1)
        : parsed.path;
    return parsed.replace(path: path, query: null, fragment: null);
  }

  /// `Base64(SHA256(appId + timestamp + path + appSecret))` over the raw
  /// digest bytes, with the path of the URL and no query string.
  static String signature({
    required String appId,
    required int timestamp,
    required String path,
    required String appSecret,
  }) => base64.encode(
    sha256.convert(utf8.encode('$appId$timestamp$path$appSecret')).bytes,
  );

  /// The headers that sign a request to [url], or none without
  /// credentials, which only no-auth and self-hosted servers accept.
  Map<String, String> signatureHeaders(Uri url) {
    if (appId.trim().isEmpty || appSecret.trim().isEmpty) return const {};
    final timestamp = _now().millisecondsSinceEpoch ~/ 1000;
    return {
      'X-AppId': appId.trim(),
      'X-Timestamp': '$timestamp',
      'X-Signature': signature(
        appId: appId.trim(),
        timestamp: timestamp,
        path: url.path,
        appSecret: appSecret.trim(),
      ),
    };
  }

  Uri endpoint(String path, [Map<String, String>? query]) => base.replace(
    path: '${base.path}$path',
    queryParameters: query == null || query.isEmpty ? null : query,
  );

  Future<Map<Object?, Object?>> _get(Uri url) async {
    final WebResponse response;
    try {
      response = await web.get(
        url,
        headers: {'Accept': 'application/json', ...signatureHeaders(url)},
        maxBytes: 24 << 20,
      );
    } on WebException catch (error) {
      throw DanmakuException('连接弹幕服务器失败：${error.message}');
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const DanmakuException(
        '弹幕服务器拒绝了请求。官方服务器需要在设置里填写 AppId 和 AppSecret。',
      );
    }
    if (!response.ok) {
      throw DanmakuException('弹幕服务器返回错误（HTTP ${response.statusCode}）。');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(response.text);
    } on FormatException {
      throw const DanmakuException('弹幕服务器返回的数据无效。');
    }
    if (decoded is! Map) throw const DanmakuException('弹幕服务器返回的数据无效。');
    if (decoded['success'] == false) {
      final message = decoded['errorMessage'];
      throw DanmakuException(
        message is String && message.isNotEmpty
            ? '弹幕服务器：$message'
            : '弹幕服务器返回错误。',
      );
    }
    return decoded;
  }

  Future<List<DandanAnime>> searchAnime(String keyword) async {
    final json = await _get(
      endpoint('/api/v2/search/anime', {'keyword': keyword.trim()}),
    );
    final animes = json['animes'];
    if (animes is! List) return const [];
    return [
      for (final anime in animes.whereType<Map>())
        if (DandanAnime.fromJson(anime) case final parsed when parsed.id != 0)
          parsed,
    ];
  }

  Future<List<DandanEpisode>> episodes(int animeId) async {
    final json = await _get(endpoint('/api/v2/bangumi/$animeId'));
    final bangumi = json['bangumi'];
    final episodes = bangumi is Map ? bangumi['episodes'] : null;
    if (episodes is! List) return const [];
    return [
      for (final episode in episodes.whereType<Map>())
        if (DandanEpisode.fromJson(episode) case final parsed
            when parsed.id != 0)
          parsed,
    ];
  }

  Future<List<DanmakuComment>> comments(
    int episodeId, {
    bool withRelated = true,
  }) async => parseDandanComments(
    await _get(
      endpoint('/api/v2/comment/$episodeId', {
        'withRelated': '$withRelated',
        'chConvert': '0',
      }),
    ),
  );
}
