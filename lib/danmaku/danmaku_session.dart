import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../playback/playback_controller.dart';
import '../subtitles/web_client.dart';
import 'dandanplay_client.dart';
import 'danmaku_comment.dart';
import 'danmaku_matcher.dart';
import 'danmaku_settings.dart';

enum DanmakuStatus { idle, matching, loading, ready, noMatch, failed }

class DanmakuMatch {
  const DanmakuMatch({
    required this.anime,
    required this.episode,
    required this.count,
    this.manual = false,
  });

  final DandanAnime anime;
  final DandanEpisode episode;

  /// Comments before block words are applied.
  final int count;

  /// Chosen by hand or from a remembered manual choice.
  final bool manual;
}

/// The danmaku of the title on screen: matching it on the danmaku server,
/// loading its comments and the time offset.
class DanmakuSession extends ChangeNotifier {
  DanmakuSession({
    required this.player,
    required this.store,
    required this.web,
  });

  /// Comments by server and episode, so replaying an episode is instant.
  static final _cache = <String, List<DanmakuComment>>{};
  static const _cacheLimit = 12;
  static const _cachedCommentLimit = 250000;

  final PlaybackController player;
  final DanmakuStore store;
  final WebClient web;

  DanmakuStatus status = DanmakuStatus.idle;
  String? message;
  DanmakuMatch? match;
  DanmakuTarget? target;

  /// The comments to show, without blocked words, sorted by time.
  List<DanmakuComment> comments = const [];
  List<DanmakuComment> _all = const [];
  String _blocked = '';

  /// Positive shows comments later.
  Duration offset = Duration.zero;

  /// Whether [offset] is saved for this series.
  bool offsetSaved = false;

  /// Changes whenever [comments] change, so the renderer starts over.
  int revision = 0;
  String? _itemId;
  int _generation = 0;
  bool _started = false;
  bool _disposed = false;

  DanmakuSettings get settings => store.settings;
  bool get enabled => settings.enabled;
  bool get busy =>
      status == DanmakuStatus.matching || status == DanmakuStatus.loading;

  void start() {
    if (_started) return;
    _started = true;
    unawaited(
      store.load().then((_) {
        if (_disposed) return;
        // Do not match before the personal server address is restored.
        player.addListener(_onPlayer);
        store.addListener(_onStore);
        _blocked = settings.blockWords.join('\n');
        _onPlayer();
        _notify();
      }),
    );
  }

  DandanplayClient client() => DandanplayClient(
    web: web,
    server: settings.server,
    appId: settings.appId,
    appSecret: store.appSecret,
  );

  String? get _fileName {
    final media = player.directMedia;
    if (media == null) return null;
    final segments = media.url.pathSegments.where((part) => part.isNotEmpty);
    return segments.isEmpty ? null : segments.last;
  }

  void _onPlayer() {
    if (player.plan == null || player.item.id == _itemId) return;
    _itemId = player.item.id;
    _generation++;
    match = null;
    _all = const [];
    comments = const [];
    revision++;
    final next = danmakuTarget(player.item, fileName: _fileName);
    target = next;
    final saved = store.seriesOffset(next.seriesKey);
    offset = saved ?? settings.offset;
    offsetSaved = saved != null;
    _set(DanmakuStatus.idle, null);
    if (enabled) unawaited(_autoMatch());
  }

  void _onStore() {
    final blocked = settings.blockWords.join('\n');
    if (blocked != _blocked) {
      _blocked = blocked;
      comments = filterDanmaku(_all, settings.blockWords);
      revision++;
    }
    _notify();
  }

  void _set(DanmakuStatus next, String? text) {
    status = next;
    message = text;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    await store.update(settings.copyWith(enabled: value));
    if (value && match == null && !busy && target != null) {
      await _autoMatch();
    }
  }

  /// Matches again; [forget] drops a remembered manual choice first.
  Future<void> rematch({bool forget = false}) async {
    final key = target?.seriesKey;
    if (forget && key != null) await store.savePick(key, null);
    _generation++;
    await _autoMatch();
  }

  Future<void> _autoMatch() async {
    final wanted = target;
    if (wanted == null) return;
    final generation = _generation;
    bool current() => !_disposed && generation == _generation;
    _set(DanmakuStatus.matching, '正在匹配弹幕…');
    try {
      final api = client();
      final pick = settings.rememberManual
          ? store.pick(wanted.seriesKey)
          : null;
      DandanAnime? anime;
      DandanEpisode? episode;
      if (pick != null) {
        final list = await api.episodes(pick.animeId);
        if (!current()) return;
        anime = DandanAnime(id: pick.animeId, title: pick.animeTitle);
        episode = pickEpisode(
          list,
          number: wanted.episode,
          delta: pick.episodeDelta,
          movie: wanted.movie,
        );
      } else {
        if (!settings.autoMatch) {
          _set(DanmakuStatus.idle, '自动匹配已关闭，请手动匹配。');
          return;
        }
        final found = await api.searchAnime(wanted.keyword);
        if (!current()) return;
        for (final candidate in rankAnime(found, wanted).take(3)) {
          if (candidate.score < autoMatchThreshold) break;
          final list = await api.episodes(candidate.anime.id);
          if (!current()) return;
          final mapped = pickEpisode(
            list,
            number: wanted.episode,
            movie: wanted.movie,
          );
          if (mapped != null) {
            anime = candidate.anime;
            episode = mapped;
            break;
          }
        }
        if (anime == null) {
          _set(
            DanmakuStatus.noMatch,
            found.isEmpty
                ? '没有找到「${wanted.keyword}」的弹幕，可以手动匹配。'
                : '没有可靠的匹配结果，请手动匹配。',
          );
          return;
        }
      }
      if (episode == null) {
        _set(DanmakuStatus.noMatch, '「${anime.title}」里没有对应的分集，请手动匹配。');
        return;
      }
      await _load(anime, episode, manual: pick != null, generation: generation);
    } on DanmakuException catch (error) {
      if (current()) _set(DanmakuStatus.failed, error.message);
    }
  }

  Future<void> _load(
    DandanAnime anime,
    DandanEpisode episode, {
    required bool manual,
    required int generation,
  }) async {
    _set(DanmakuStatus.loading, '正在加载弹幕…');
    final server = sha256.convert(utf8.encode(settings.server));
    final key = '$server|${episode.id}|${settings.withRelated}';
    final list =
        _cache.remove(key) ??
        await client().comments(episode.id, withRelated: settings.withRelated);
    _cache[key] = list;
    var count = _cache.values.fold<int>(0, (sum, list) => sum + list.length);
    while (_cache.length > _cacheLimit || count > _cachedCommentLimit) {
      count -= _cache.remove(_cache.keys.first)!.length;
    }
    if (_disposed || generation != _generation) return;
    _all = list;
    comments = filterDanmaku(list, settings.blockWords);
    revision++;
    match = DanmakuMatch(
      anime: anime,
      episode: episode,
      count: list.length,
      manual: manual,
    );
    _set(DanmakuStatus.ready, list.isEmpty ? '这一集还没有弹幕。' : null);
  }

  /// Titles for a manual search, the best fits first.
  Future<List<DandanAnime>> search(String keyword) async {
    final found = await client().searchAnime(keyword);
    final wanted = target;
    if (wanted == null) return found;
    final query = DanmakuTarget(
      keyword: keyword,
      seriesKey: wanted.seriesKey,
      episode: wanted.episode,
      season: wanted.season,
      movie: wanted.movie,
    );
    return [for (final entry in rankAnime(found, query)) entry.anime];
  }

  Future<List<DandanEpisode>> episodes(DandanAnime anime) =>
      client().episodes(anime.id);

  /// Shows the comments of [episode], chosen by hand from [episodes] of
  /// [anime], and remembers the choice for the series when allowed.
  Future<void> choose(
    DandanAnime anime,
    DandanEpisode episode,
    List<DandanEpisode> episodes,
  ) async {
    final generation = ++_generation;
    if (!enabled) await store.update(settings.copyWith(enabled: true));
    try {
      await _load(anime, episode, manual: true, generation: generation);
    } on DanmakuException catch (error) {
      if (generation == _generation) _set(DanmakuStatus.failed, error.message);
      return;
    }
    final wanted = target;
    if (wanted == null || !settings.rememberManual) return;
    final number = episodeNumberOf(episode, episodes);
    final episodeNumber = wanted.episode;
    await store.savePick(
      wanted.seriesKey,
      DanmakuPick(
        animeId: anime.id,
        animeTitle: anime.title,
        episodeDelta: number != null && episodeNumber != null
            ? number - episodeNumber
            : 0,
      ),
    );
  }

  void setOffset(Duration value) {
    offset = clampDanmakuOffset(value);
    final key = target?.seriesKey;
    offsetSaved = key != null && store.seriesOffset(key) == offset;
    _notify();
  }

  /// Keeps [offset] as the default of this series.
  Future<void> saveOffsetForSeries() async {
    final key = target?.seriesKey;
    if (key == null) return;
    await store.saveSeriesOffset(key, offset);
    offsetSaved = true;
    _notify();
  }

  Future<void> updateSettings(DanmakuSettings next) => store.update(next);

  @override
  void dispose() {
    _disposed = true;
    if (_started) {
      player.removeListener(_onPlayer);
      store.removeListener(_onStore);
    }
    super.dispose();
  }
}
