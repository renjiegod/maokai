import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../emby/emby.dart';
import 'online_subtitles.dart';
import 'subtitle_file.dart';
import 'web_client.dart';

class SubtitleProviderException implements Exception {
  const SubtitleProviderException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Subtitles found and downloaded by the Emby server's own providers
/// (e.g. its OpenSubtitles plugin). A download is saved by the server next
/// to the media and becomes an external stream of the item; its text is
/// then read back like any other stream.
class EmbySubtitleProvider extends OnlineSubtitleProvider {
  EmbySubtitleProvider({
    required this.api,
    required this.account,
    required this.itemId,
    required this.mediaSourceId,
    this.language = 'chi',
    this.pollDelay = const Duration(milliseconds: 1500),
    this.polls = 5,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final String itemId;
  final String mediaSourceId;
  final String language;
  final Duration pollDelay;
  final int polls;

  @override
  String get id => 'emby';

  @override
  String get label => 'Emby';

  @override
  Future<List<OnlineSubtitleResult>> search(String keyword) async {
    final found = await api.searchRemoteSubtitles(
      account,
      itemId: itemId,
      language: language,
    );
    return [
      for (final json in found)
        if (embyString(json['Id']) case final String subtitleId)
          OnlineSubtitleResult(
            provider: id,
            id: subtitleId,
            title: embyString(json['Name']) ?? subtitleId,
            format: embyString(json['Format'])?.toLowerCase(),
            language: embyString(json['ThreeLetterISOLanguageName']),
            hashMatch: json['IsHashMatch'] == true,
            detail: [
              ?embyString(json['ProviderName']),
              if (embyInt(json['DownloadCount']) case final int count)
                '下载 $count 次',
            ].join(' · '),
          ),
    ];
  }

  Future<List<EmbyMediaStream>> _subtitleStreams() async {
    final item = await api.detail(account, itemId);
    final source =
        item.mediaSources
            .where((source) => source.id == mediaSourceId)
            .firstOrNull ??
        item.mediaSources.firstOrNull;
    return [
      for (final stream in source?.streams ?? const <EmbyMediaStream>[])
        if (stream.type == 'Subtitle') stream,
    ];
  }

  @override
  Future<SubtitleFile> download(OnlineSubtitleResult result) async {
    final before = {
      for (final stream in await _subtitleStreams()) stream.index,
    };
    await api.downloadRemoteSubtitle(
      account,
      itemId: itemId,
      subtitleId: result.id,
    );
    for (var attempt = 0; attempt < polls; attempt++) {
      if (attempt > 0) await Future<void>.delayed(pollDelay);
      final added = (await _subtitleStreams())
          .where((stream) => !before.contains(stream.index))
          .toList();
      if (added.isEmpty) continue;
      final stream =
          added.where((stream) => stream.isExternal).firstOrNull ?? added.first;
      final text = await api.subtitleText(
        account,
        itemId: itemId,
        mediaSourceId: mediaSourceId,
        streamIndex: stream.index,
        format: 'srt',
      );
      return readSubtitleFile(
        Uint8List.fromList(utf8.encode(text)),
        name: '${result.title}.srt',
      );
    }
    throw const SubtitleProviderException(
      'Emby 已下载字幕，但它还没出现在媒体信息里。稍后重新打开播放即可看到。',
    );
  }
}

/// Xunlei's subtitle index (unofficial, keyless).
class XunleiSubtitleProvider extends OnlineSubtitleProvider {
  XunleiSubtitleProvider(this.web);

  static final endpoint = Uri.parse(
    'https://api-shoulei-ssl.xunlei.com/oracle/subtitle',
  );

  final WebClient web;

  @override
  String get id => 'xunlei';

  @override
  String get label => '迅雷';

  @override
  Future<List<OnlineSubtitleResult>> search(String keyword) async {
    final response = await web.get(
      endpoint.replace(queryParameters: {'name': keyword}),
      headers: const {'Accept': 'application/json'},
    );
    if (!response.ok) {
      throw SubtitleProviderException('迅雷字幕返回错误（HTTP ${response.statusCode}）。');
    }
    return parseXunleiResults(response.text);
  }

  @override
  Future<SubtitleFile> download(OnlineSubtitleResult result) async {
    final url = result.url;
    if (url == null) throw const SubtitleProviderException('字幕没有下载地址。');
    final response = await web.get(
      url,
      maxBytes: maxSubtitleBytes,
      publicOnly: true,
    );
    if (!response.ok) {
      throw SubtitleProviderException('字幕下载失败（HTTP ${response.statusCode}）。');
    }
    return readSubtitleFile(
      response.body,
      name: result.format == null
          ? result.title
          : '${result.title}.${result.format}',
      contentType: response.contentType,
    );
  }
}

/// Reads Xunlei's `{code: 0, result: "ok", data: [{name, extra_name, ext,
/// url}]}`. Plain http links are upgraded to https.
List<OnlineSubtitleResult> parseXunleiResults(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw const SubtitleProviderException('迅雷字幕返回的数据无效。');
  }
  if (decoded is! Map) throw const SubtitleProviderException('迅雷字幕返回的数据无效。');
  final data = decoded['data'];
  if (decoded['code'] != 0 || data is! List) return const [];
  final results = <OnlineSubtitleResult>[];
  final seen = <String>{};
  for (final entry in data.whereType<Map>()) {
    final link = entry['url'];
    var url = link is String ? Uri.tryParse(link.trim()) : null;
    if (url == null || url.host.isEmpty) continue;
    if (url.scheme == 'http') url = url.replace(scheme: 'https');
    if (url.scheme != 'https' || !seen.add(url.toString())) continue;
    final ext = entry['ext'] is String
        ? (entry['ext'] as String).toLowerCase().replaceFirst('.', '')
        : null;
    final name = entry['name'] is String ? entry['name'] as String : '';
    final extra = entry['extra_name'] is String
        ? (entry['extra_name'] as String).trim()
        : '';
    final languages = entry['languages'];
    results.add(
      OnlineSubtitleResult(
        provider: 'xunlei',
        id: url.toString(),
        title: name.isEmpty ? url.pathSegments.lastOrNull ?? '字幕' : name,
        format: ext,
        url: url,
        language: languages is List
            ? languages.whereType<String>().join(',')
            : null,
        detail: extra.isEmpty ? null : extra,
      ),
    );
  }
  return results;
}

/// SubtitleCat: machine-translated subtitles found by searching its site
/// and opening each result page for an available download.
class SubtitleCatProvider extends OnlineSubtitleProvider {
  SubtitleCatProvider(this.web);

  static final site = Uri.parse('https://subtitlecat.com/index.php');
  static const _pages = 8;

  final WebClient web;

  @override
  String get id => 'subtitlecat';

  @override
  String get label => 'SubtitleCat';

  Future<WebResponse> _page(Uri url) async {
    final response = await web.get(
      url,
      headers: const {
        'User-Agent': desktopUserAgent,
        'Accept': 'text/html,application/xhtml+xml',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      },
      publicOnly: true,
    );
    if (!response.ok) {
      throw SubtitleProviderException(
        'SubtitleCat 返回错误（HTTP ${response.statusCode}）。',
      );
    }
    return response;
  }

  @override
  Future<List<OnlineSubtitleResult>> search(String keyword) async {
    final page = await _page(
      site.replace(queryParameters: {'search': keyword}),
    );
    final rows = parseSubtitleCatSearch(page.text, page.url).take(_pages);
    final found = await Future.wait([
      for (final row in rows)
        _page(row.url)
            .then((detail) {
              final link = subtitleCatDownloadLink(detail.text, detail.url);
              return link == null
                  ? null
                  : OnlineSubtitleResult(
                      provider: id,
                      id: link.url.toString(),
                      title: row.title,
                      format: 'srt',
                      url: link.url,
                      language: link.language,
                      detail: '机器翻译 · ${link.language}',
                    );
            })
            .catchError((Object _) => null),
    ]);
    return found.nonNulls.toList();
  }

  @override
  Future<SubtitleFile> download(OnlineSubtitleResult result) async {
    final url = result.url;
    if (url == null) throw const SubtitleProviderException('字幕没有下载地址。');
    final response = await web.get(
      url,
      headers: const {'User-Agent': desktopUserAgent},
      maxBytes: maxSubtitleBytes,
      publicOnly: true,
    );
    if (!response.ok) {
      throw SubtitleProviderException('字幕下载失败（HTTP ${response.statusCode}）。');
    }
    return readSubtitleFile(
      response.body,
      name: '${result.title}.srt',
      contentType: response.contentType,
    );
  }
}

String _plain(String html) => html
    .replaceAll(RegExp(r'<[^>]*>'), ' ')
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&nbsp;', ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

String? _attribute(String tag, String name) => RegExp(
  '$name\\s*=\\s*["\']([^"\']*)["\']',
  caseSensitive: false,
).firstMatch(tag)?.group(1);

/// The result rows of a SubtitleCat search page: their titles and detail
/// pages, https only.
List<({String title, Uri url})> parseSubtitleCatSearch(String html, Uri page) {
  final table = RegExp(
    r'''<table[^>]*class\s*=\s*["'][^"']*\bsub-table\b[^"']*["'][^>]*>([\s\S]*?)</table>''',
    caseSensitive: false,
  ).firstMatch(html);
  if (table == null) return const [];
  final rows = <({String title, Uri url})>[];
  for (final row in RegExp(
    r'<tr[^>]*>([\s\S]*?)</tr>',
    caseSensitive: false,
  ).allMatches(table[1]!)) {
    final link = RegExp(
      r'<a\b([^>]*)>([\s\S]*?)</a>',
      caseSensitive: false,
    ).firstMatch(row[1]!);
    final href = link == null ? null : _attribute(link[1]!, 'href');
    if (link == null || href == null) continue;
    final url = page.resolve(href);
    final title = _plain(link[2]!);
    if (!isPublicHttpsUrl(url) || title.isEmpty) continue;
    rows.add((title: title, url: url));
  }
  return rows;
}

/// Prefers Chinese, then English, then the first available translation.
({Uri url, String language})? subtitleCatDownloadLink(String html, Uri page) {
  final links = <String, ({Uri url, String language})>{};
  final tags = RegExp(
    r'''<a\b[^>]*\bid\s*=\s*["']download_([a-z]{2,3}(?:-[a-z0-9]+)*)["'][^>]*>''',
    caseSensitive: false,
  );
  for (final tag in tags.allMatches(html)) {
    final href = _attribute(tag[0]!, 'href');
    if (href == null || href.isEmpty || href == '#') continue;
    final url = page.resolve(href);
    if (!isPublicHttpsUrl(url)) continue;
    final language = tag[1]!;
    links.putIfAbsent(
      language.toLowerCase(),
      () => (url: url, language: language),
    );
  }
  for (final preferred in const ['zh-cn', 'zh', 'zh-tw', 'en']) {
    if (links[preferred] case final link?) return link;
  }
  return links.values.firstOrNull;
}
