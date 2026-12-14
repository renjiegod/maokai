import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../emby/emby.dart';
import '../network/global_proxy.dart';
import '../playback/desktop_media_source.dart';
import '../storage/network_storage.dart';
import '../storage/storage_client.dart';
import '../storage/storage_models.dart';
import '../subtitles/online_subtitles.dart';
import '../subtitles/web_client.dart';

/// Only a local relay URL reaches mpv. The resource remains live while selected.
class AudioInput {
  AudioInput(this.uri, this.close);

  final Uri uri;
  final Future<void> Function() close;
}

class AudioChoice {
  const AudioChoice({
    required this.label,
    required this.source,
    required this.open,
    this.ordinal = 0,
    this.duration,
    this.offset = Duration.zero,
  });

  final String label;
  final String source;
  final Future<AudioInput> Function() open;
  // Zero-based among embedded audio streams, not the container stream index.
  final int ordinal;
  final Duration? duration;
  final Duration offset;
}

Future<AudioInput> _relay(
  Uri uri,
  EmbyRoute route,
  Map<String, String> headers,
) async {
  final relay = DesktopMediaSource(
    route: route,
    headers: headers,
    operation: '在线音轨转发',
  );
  try {
    await relay.start();
    return AudioInput(relay.expose(uri), relay.close);
  } catch (_) {
    await relay.close();
    rethrow;
  }
}

const audioExtensions = {
  'mka',
  'm4a',
  'aac',
  'ac3',
  'eac3',
  'ec3',
  'dts',
  'dtshd',
  'truehd',
  'thd',
  'mp3',
  'flac',
  'wav',
  'ogg',
  'opus',
  'wma',
  'alac',
};

bool isAudioFile(Uri uri) =>
    uri.pathSegments.isNotEmpty &&
    audioExtensions.contains(storageExtension(uri.pathSegments.last));

/// A manually pasted URL can include a signed query, never stored or displayed.
AudioChoice remoteAudio(
  Uri uri, {
  String? label,
  Duration? duration,
  Duration offset = Duration.zero,
}) {
  if (!{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      !isAudioFile(uri)) {
    throw const FormatException('请输入 HTTP 或 HTTPS 音频文件直链');
  }
  return AudioChoice(
    label: label ?? uri.pathSegments.last,
    source: uri.host,
    duration: duration,
    offset: offset,
    open: () => _relay(
      uri,
      globalProxy.routeFor(EmbyRoute(baseUri: Uri.parse(uri.origin))),
      const {},
    ),
  );
}

Uri audioEndpoint(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      !isPublicHttpsUrl(uri) ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw const FormatException('请填写不含账号、参数和片段的公网 HTTPS 接口地址');
  }
  return uri;
}

typedef AudioListing = ({String title, Uri url});

Uri subHdSearch(String query) =>
    Uri(scheme: 'https', host: 'subhd.tv', pathSegments: ['search', query]);

/// Public search titles only. A mention of a dub on a subtitle site is
/// not evidence that the attachment contains a playable audio file.
Future<List<AudioListing>> searchAudioListings(
  WebClient web,
  String query,
) async {
  final url = subHdSearch(query);
  final page = await web.get(url, publicOnly: true, maxBytes: 2 << 20);
  if (!page.ok || page.url.origin != url.origin) {
    throw const WebException('无法读取 SubHD 搜索结果');
  }
  final titles = <String, List<String>>{};
  final links = RegExp(
    r'''<a\b[^>]*\bhref\s*=\s*["']/a/([A-Za-z0-9_-]+)["'][^>]*>([^<]{1,600})</a>''',
    caseSensitive: false,
  );
  for (final match in links.allMatches(page.text).take(120)) {
    final line = match[2]!
        .trim()
        .replaceAll('&amp;', '&')
        .replaceAll('&nbsp;', ' ');
    if (line.isNotEmpty) (titles[match[1]!] ??= []).add(line);
  }
  final mentions = RegExp(r'音[轨軌]|[国國粤粵]配|配音');
  return [
    for (final entry in titles.entries)
      if (entry.value.any(mentions.hasMatch))
        (
          title: entry.value.toSet().join(' · '),
          url: Uri.https('subhd.tv', '/a/${entry.key}'),
        ),
  ];
}

/// Search opt-in providers. No path, Emby identifier, server or token is sent.
Future<List<AudioChoice>> searchAudioProvider(
  WebClient web,
  Uri endpoint,
  String query,
  SubtitleSearchInfo info,
) async {
  final url = audioEndpoint(endpoint.toString()).replace(
    queryParameters: {
      'q': query,
      if (info.year case final year?) 'year': '$year',
      if (info.season case final season?) 'season': '$season',
      if (info.episode case final episode?) 'episode': '$episode',
    },
  );
  final response = await web.get(url, publicOnly: true, maxBytes: 512 * 1024);
  if (!response.ok || response.url.origin != url.origin) {
    throw const WebException('音轨服务未返回有效结果');
  }
  final payload = jsonDecode(response.text);
  if (payload is! Map || payload['audioTracks'] is! List) {
    throw const FormatException('无效的音轨列表');
  }
  final results = <AudioChoice>[];
  final seen = <Uri>{};
  for (final row in (payload['audioTracks'] as List).take(100)) {
    if (row is! Map || row['url'] is! String) continue;
    try {
      final uri = endpoint.resolve(row['url'] as String);
      if (!isPublicHttpsUrl(uri) ||
          uri.origin != endpoint.origin ||
          !isAudioFile(uri) ||
          !seen.add(uri)) {
        continue;
      }
      final labels = [
        for (final key in ['label', 'language', 'codec', 'channels'])
          if (row[key] case final String value
              when value.trim().isNotEmpty && value.length <= 128)
            value.trim(),
      ];
      final ms = row['durationMs'];
      final offset = row['offsetMs'];
      results.add(
        remoteAudio(
          uri,
          label: labels.isEmpty ? null : labels.join(' · '),
          duration: ms is int && ms > 0 && ms <= 86400000
              ? Duration(milliseconds: ms)
              : null,
          offset: offset is int && offset.abs() <= 60000
              ? Duration(milliseconds: offset)
              : Duration.zero,
        ),
      );
    } on FormatException {
      continue;
    }
  }
  return results;
}

String _normalize(String name) =>
    name.toLowerCase().replaceAll(RegExp(r'[\s._\-]+'), '');

/// A new client for playback keeps a search or folder change from closing
/// the stream that the player is still reading.
Future<({List<AudioChoice> tracks, List<StorageEntry> folders})> searchShare(
  NetworkStorage storage,
  StorageConnection connection,
  String path,
  String query, {
  StoragePrompts? prompts,
}) async {
  final client = await storage.open(connection, prompts: prompts);
  try {
    final entries = await client.list(path);
    final needle = _normalize(query);
    return (
      folders: entries.where((e) => e.isDirectory && !e.isHidden).toList(),
      tracks: [
        for (final file in entries)
          if (!file.isDirectory &&
              !file.isHidden &&
              audioExtensions.contains(file.extension) &&
              _normalize(file.name).contains(needle))
            AudioChoice(
              label: file.name,
              source: connection.title,
              open: () async {
                final media = await storage.open(connection, prompts: prompts);
                try {
                  final stream = await media.stream(file);
                  return AudioInput(stream.url, media.close);
                } catch (_) {
                  await media.close();
                  rethrow;
                }
              },
            ),
      ],
    );
  } finally {
    await client.close();
  }
}

/// Separate library items have to be the same release family. A shared
/// series ID alone never identifies the episode.
bool sameTitle(EmbyItem item, EmbyItem candidate) {
  if (item.id == candidate.id || item.type != candidate.type) return false;
  if (item.type == 'Episode') {
    if (item.episodeNumber == null ||
        item.seasonNumber == null ||
        item.episodeNumber != candidate.episodeNumber ||
        item.seasonNumber != candidate.seasonNumber) {
      return false;
    }
  } else if (item.type != 'Movie') {
    return false;
  }
  String? provider(EmbyItem entry, String key) => entry.providerIds.entries
      .where((e) => e.key.toLowerCase() == key && e.value.isNotEmpty)
      .firstOrNull
      ?.value;
  var matched = false;
  for (final key in ['imdb', 'tmdb', 'tvdb']) {
    final a = provider(item, key), b = provider(candidate, key);
    if (a == null || b == null) continue;
    if (a != b) return false;
    matched = true;
  }
  if (matched) return true;
  if (item.type == 'Episode') {
    return item.seriesId?.isNotEmpty == true &&
        item.seriesId == candidate.seriesId;
  }
  return item.type == 'Movie' &&
      item.productionYear != null &&
      item.productionYear == candidate.productionYear &&
      _normalize(item.name) == _normalize(candidate.name);
}

List<AudioChoice> embyAudio({
  required EmbyApi api,
  required EmbyAccount account,
  required String itemId,
  required Iterable<EmbyMediaSource> sources,
  String? exclude,
}) {
  final results = <AudioChoice>[];
  for (final source in sources) {
    if (source.id.isEmpty || source.id == exclude) continue;
    final audio =
        source.streams
            .where((s) => s.type.toLowerCase() == 'audio' && !s.isExternal)
            .toList()
          ..sort((a, b) => a.index.compareTo(b.index));
    for (final (ordinal, track) in audio.indexed) {
      final ticks = source.runTimeTicks;
      results.add(
        AudioChoice(
          source: 'Emby · ${source.name ?? source.container ?? "其他版本"}',
          label: [
            track.title ?? track.language ?? '音轨 ${ordinal + 1}',
            if (track.codec case final c?) c.toUpperCase(),
            if (track.channels case final n?) '$n 声道',
          ].join(' · '),
          duration: ticks != null && ticks > 0
              ? Duration(microseconds: ticks ~/ 10)
              : null,
          ordinal: ordinal,
          open: () {
            final url = api.staticMediaUri(
              account,
              itemId,
              mediaSourceId: source.id,
              playSessionId: const Uuid().v4(),
            );
            return _relay(
              url,
              globalProxy.routeFor(account.route),
              api.mediaHeaders(account, url),
            );
          },
        ),
      );
    }
  }
  return results;
}

/// Refresh an Emby item in case PlaybackInfo was scoped to the chosen
/// source, then include separately listed copies matching this title.
Future<List<AudioChoice>> otherVersions({
  required EmbyApi api,
  required EmbyAccount account,
  required EmbyItem item,
  required String currentSource,
  required List<EmbyMediaSource> known,
}) async {
  final sources = {for (final source in known) source.id: source};
  final choices = <AudioChoice>[];
  List<AudioChoice> read(String id, Iterable<EmbyMediaSource> media) =>
      embyAudio(
        api: api,
        account: account,
        itemId: id,
        sources: media,
        exclude: id == item.id ? currentSource : null,
      );
  var failed = false;
  var identity = item;
  try {
    final detail = await api.detail(account, item.id);
    if (detail.providerIds.isNotEmpty) identity = detail;
    for (final source in detail.mediaSources) {
      if (source.streams.isNotEmpty) sources[source.id] = source;
    }
  } catch (_) {
    failed = true;
  }
  choices.addAll(read(item.id, sources.values));
  if (item.type == 'Movie' || item.type == 'Episode') {
    try {
      final related = await api.items(
        account,
        searchTerm: item.name,
        includeTypes: [item.type],
        limit: 30,
      );
      for (final other
          in related.where((other) => sameTitle(identity, other)).take(5)) {
        var media = other.mediaSources;
        if (media.isEmpty || media.every((s) => s.streams.isEmpty)) {
          try {
            media = (await api.detail(account, other.id)).mediaSources;
          } catch (_) {
            failed = true;
            continue;
          }
        }
        choices.addAll(
          read(other.id, media.where((s) => !sources.containsKey(s.id))),
        );
      }
    } catch (_) {
      failed = true;
    }
  }
  if (choices.isEmpty && failed) throw const WebException('无法查询其他版本');
  return choices;
}
