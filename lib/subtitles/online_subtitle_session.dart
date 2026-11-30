import 'dart:async';

import 'package:flutter/foundation.dart';

import '../emby/emby.dart';
import '../playback/playback_controller.dart';
import '../playback/player_engine.dart';
import '../playback/player_extras.dart';
import 'online_subtitles.dart';
import 'subtitle_file.dart';
import 'subtitle_library.dart';
import 'subtitle_providers.dart';
import 'subtitle_settings.dart';
import 'web_client.dart';

/// Online subtitles for the title on screen: searching the providers,
/// downloading into the library and attaching to the player.
class OnlineSubtitleSession extends ChangeNotifier {
  OnlineSubtitleSession({required this.player, required this.extras});

  /// Recent searches, so that reopening the panel does not search again.
  static final _searches =
      <
        String,
        ({
          DateTime at,
          List<OnlineSubtitleResult> results,
          Map<String, String> errors,
        })
      >{};
  static const _searchLife = Duration(minutes: 10);
  static const _searchLimit = 12;

  final PlaybackController player;
  final PlayerExtras extras;

  String keyword = '';
  Set<String> providers = const {};
  List<OnlineSubtitleResult> results = const [];

  /// Provider ID to the reason its search failed.
  Map<String, String> errors = const {};
  bool searching = false;
  bool searched = false;

  /// The result being downloaded.
  String? downloading;
  String? message;
  List<SavedSubtitle> saved = const [];
  SubtitleSearchInfo? info;

  final _indices = <String, int>{};
  int _nextIndex = 0;
  String? _itemId;
  int _generation = 0;
  bool _autoDone = false;
  bool _started = false;
  bool _disposed = false;
  Timer? _reattach;
  Timer? _autoTimer;

  OnlineSubtitleSettings get settings => extras.subtitleSettings.settings;
  String get _serverKey => player.account.serverId;

  void start() {
    if (_started) return;
    _started = true;
    player.addListener(_onPlayer);
    unawaited(extras.subtitleSettings.load().then((_) => _onPlayer()));
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Providers that can serve the title on screen.
  List<OnlineSubtitleProvider> get available => extras.providersFor(player);

  String? get _mediaPath {
    final media = player.directMedia;
    if (media != null) {
      final segments = media.url.pathSegments.where((part) => part.isNotEmpty);
      return segments.isEmpty ? null : segments.last;
    }
    return player.plan?.source.path ?? player.item.path;
  }

  void _onPlayer() {
    if (_disposed || player.plan == null) return;
    if (player.item.id != _itemId) {
      _itemId = player.item.id;
      _generation++;
      _autoDone = false;
      _reattach?.cancel();
      results = const [];
      errors = const {};
      searched = false;
      message = null;
      saved = const [];
      final next = subtitleSearchInfo(player.item, path: _mediaPath);
      info = next;
      keyword = subtitleKeyword(next);
      // Providers that the settings do not list are searched too.
      providers = {
        for (final provider in available)
          if (settings.providers.contains(provider.id) ||
              !onlineSubtitleProviders.containsKey(provider.id))
            provider.id,
      };
      unawaited(_loadSaved());
      _notify();
    }
    if (!_autoDone &&
        player.firstFrameMilliseconds != null &&
        !player.loading &&
        player.error == null) {
      _autoDone = true;
      final generation = _generation;
      _autoTimer?.cancel();
      _autoTimer = Timer(extras.autoDelay, () => unawaited(_auto(generation)));
    }
  }

  Future<void> _loadSaved() async {
    final generation = _generation;
    try {
      final list = await extras.library.list(_serverKey, player.item.id);
      if (generation != _generation) return;
      saved = list;
      _notify();
    } catch (error) {
      debugPrint('Saved subtitles unavailable: $error');
    }
  }

  /// Attaches the preferred saved subtitle, else downloads a close match
  /// when automatic downloads are on and nothing else is shown. Failures
  /// stay silent.
  Future<void> _auto(int generation) async {
    if (_disposed || generation != _generation) return;
    try {
      final list = await extras.library.list(_serverKey, player.item.id);
      if (_disposed || generation != _generation) return;
      saved = list;
      _notify();
      final preferred = list.where((entry) => entry.preferred).firstOrNull;
      if (preferred != null) {
        await attach(preferred);
        return;
      }
      if (!settings.autoFetch ||
          player.snapshot.subtitleTracks.any((track) => track.selected) ||
          player.attachedSubtitleShown != null ||
          (player.plan?.source.hasChineseSubtitles ?? false) ||
          hasChineseSubtitleMark(info?.fileName) ||
          hasChineseSubtitleMark(player.item.name)) {
        return;
      }
      final found = await _search(silent: true);
      if (_disposed || generation != _generation) return;
      final best = found.firstOrNull;
      if (best != null && best.score >= autoFetchThreshold) {
        await download(best, silent: true);
      }
    } catch (error) {
      debugPrint('Automatic subtitle failed: $error');
    }
  }

  void setKeyword(String value) => keyword = value;

  void toggleProvider(String id) {
    providers = providers.contains(id)
        ? ({...providers}..remove(id))
        : {...providers, id};
    _notify();
  }

  Future<void> search() => _search(silent: false);

  Future<List<OnlineSubtitleResult>> _search({required bool silent}) async {
    final query = keyword.trim();
    final searchInfo = info;
    if (query.isEmpty || searchInfo == null) return const [];
    final chosen = [
      for (final provider in available)
        if (providers.contains(provider.id)) provider,
    ];
    final key =
        '${player.item.id}|${chosen.map((provider) => provider.id).join(',')}|'
        '$query';
    final cached = _searches[key];
    if (cached != null && DateTime.now().difference(cached.at) < _searchLife) {
      results = cached.results;
      errors = cached.errors;
      searched = true;
      _notify();
      return cached.results;
    }
    final generation = _generation;
    if (!silent) {
      searching = true;
      message = null;
      _notify();
    }
    final failures = <String, String>{};
    final lists = await Future.wait([
      for (final provider in chosen)
        provider.search(query).catchError((Object error) {
          failures[provider.id] = describeSubtitleError(error);
          return <OnlineSubtitleResult>[];
        }),
    ]);
    final scored = [
      for (final list in lists)
        for (final result in list)
          result.withScore(scoreSubtitle(result, searchInfo)),
    ]..sort((a, b) => b.score.compareTo(a.score));
    _searches.remove(key);
    _searches[key] = (at: DateTime.now(), results: scored, errors: failures);
    while (_searches.length > _searchLimit) {
      _searches.remove(_searches.keys.first);
    }
    if (_disposed || generation != _generation) return scored;
    results = scored;
    errors = failures;
    searching = false;
    searched = true;
    _notify();
    return scored;
  }

  /// Downloads [result], keeps it in the library and shows it.
  Future<void> download(
    OnlineSubtitleResult result, {
    bool silent = false,
  }) async {
    final provider = available
        .where((provider) => provider.id == result.provider)
        .firstOrNull;
    if (provider == null || downloading != null) return;
    final generation = _generation;
    final itemId = player.item.id;
    downloading = result.id;
    if (!silent) message = '正在下载字幕…';
    _notify();
    try {
      final file = await provider.download(result);
      final origin = result.url;
      final entry = await extras.library.save(
        _serverKey,
        itemId,
        file,
        provider: result.provider,
        origin: origin != null && isPublicHttpsUrl(origin)
            ? origin.toString()
            : null,
      );
      if (_disposed || generation != _generation) return;
      saved = [...saved, entry];
      await attach(entry);
      message = silent ? '已自动加载在线字幕：${entry.name}' : '已加载：${entry.name}';
    } catch (error) {
      if (!silent && generation == _generation) {
        message = '下载失败：${describeSubtitleError(error)}';
      }
    } finally {
      if (generation == _generation) downloading = null;
      _notify();
    }
  }

  int _indexOf(SavedSubtitle entry) => _indices[entry.id] ??=
      PlaybackController.attachedSubtitleBase + _nextIndex++;

  /// Whether [entry] is the attached subtitle on screen.
  bool isShown(SavedSubtitle entry) {
    final index = _indices[entry.id];
    return index != null && player.attachedSubtitleShown == index;
  }

  /// Shows [entry]. Engines that cannot delay subtitles get a copy with
  /// its offset applied.
  Future<void> attach(SavedSubtitle entry) async {
    final adds = player.engine.supportsAddingSubtitles;
    final file = adds
        ? await extras.library.original(_serverKey, player.item.id, entry)
        : await extras.library.shifted(_serverKey, player.item.id, entry);
    final format = adds ? entry.format : 'srt';
    final name = entry.name.length > 40
        ? '${entry.name.substring(0, 40)}…'
        : entry.name;
    if (player.supportsSubtitleDelay) {
      await player.setSubtitleOffset(entry.offset);
    }
    await player.attachSubtitle(
      PlayerSubtitle(
        Uri.file(file.path),
        _indexOf(entry),
        switch (format) {
          'vtt' => 'text/vtt',
          'ass' || 'ssa' => 'text/x-ssa',
          _ => 'application/x-subrip',
        },
        '在线 · $name',
        null,
      ),
    );
    _notify();
  }

  SavedSubtitle _replace(SavedSubtitle entry) {
    saved = [
      for (final saved in saved)
        if (saved.id == entry.id)
          entry
        else if (entry.preferred && saved.preferred)
          saved.copyWith(preferred: false)
        else
          saved,
    ];
    return entry;
  }

  Future<void> setOffset(SavedSubtitle entry, Duration offset) async {
    final next = _replace(entry.copyWith(offset: offset));
    _notify();
    await extras.library.update(_serverKey, player.item.id, next);
    if (!isShown(entry)) return;
    if (player.supportsSubtitleDelay) {
      await player.setSubtitleOffset(offset);
    } else {
      // Reopening applies the new timing; wait for the last of quick steps.
      _reattach?.cancel();
      _reattach = Timer(const Duration(milliseconds: 900), () {
        final latest = saved.where((saved) => saved.id == entry.id).firstOrNull;
        if (latest != null && !_disposed) unawaited(attach(latest));
      });
    }
  }

  Future<void> setPreferred(SavedSubtitle entry, bool preferred) async {
    final next = _replace(entry.copyWith(preferred: preferred));
    _notify();
    await extras.library.update(_serverKey, player.item.id, next);
  }

  Future<void> delete(SavedSubtitle entry) async {
    final index = _indices[entry.id];
    if (index != null) await player.detachSubtitle(index);
    await extras.library.delete(_serverKey, player.item.id, entry);
    saved = [
      for (final saved in saved)
        if (saved.id != entry.id) saved,
    ];
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _reattach?.cancel();
    _autoTimer?.cancel();
    if (_started) player.removeListener(_onPlayer);
    super.dispose();
  }
}

/// A short reason for a failed search or download.
String describeSubtitleError(Object error) => switch (error) {
  SubtitleProviderException(:final message) ||
  SubtitleFileException(:final message) ||
  WebException(:final message) ||
  EmbyException(:final message) => message,
  _ => '请稍后重试。',
};
