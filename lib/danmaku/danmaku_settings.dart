import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../security/credential_store.dart';
import '../ui/client_preferences.dart';
import 'dandanplay_client.dart';

/// How many comments may be on screen at once.
enum DanmakuDensity {
  sparse('稀疏', 15),
  normal('普通', 30),
  dense('密集', 60);

  const DanmakuDensity(this.label, this.maxOnScreen);

  final String label;
  final int maxOnScreen;
}

/// Display areas the settings offer, as a share of the video height.
const danmakuAreas = [0.25, 0.5, 0.75, 1.0];

/// The maximum time offset either way.
const danmakuMaxOffset = Duration(seconds: 5);

class DanmakuSettings {
  const DanmakuSettings({
    this.enabled = false,
    this.server = defaultDanmakuServer,
    this.appId = '',
    this.autoMatch = true,
    this.withRelated = true,
    this.rememberManual = true,
    this.fontScale = 1,
    this.speed = 1,
    this.opacity = 0.9,
    this.area = 0.5,
    this.density = DanmakuDensity.normal,
    this.preventOverlap = true,
    this.blockWords = const [],
    this.offset = Duration.zero,
  });

  factory DanmakuSettings.fromJson(Map<String, Object?> json) {
    double number(String key, double fallback, double min, double max) {
      final value = json[key];
      return value is num ? value.toDouble().clamp(min, max) : fallback;
    }

    final area = number('area', 0.5, 0.25, 1);
    return DanmakuSettings(
      enabled: json['enabled'] == true,
      server: json['server'] is String && (json['server'] as String).isNotEmpty
          ? json['server'] as String
          : defaultDanmakuServer,
      appId: json['appId'] is String ? json['appId'] as String : '',
      autoMatch: json['autoMatch'] != false,
      withRelated: json['withRelated'] != false,
      rememberManual: json['rememberManual'] != false,
      fontScale: number('fontScale', 1, 0.5, 2),
      speed: number('speed', 1, 0.5, 2),
      opacity: number('opacity', 0.9, 0.1, 1),
      area: danmakuAreas.reduce(
        (a, b) => (b - area).abs() < (a - area).abs() ? b : a,
      ),
      density:
          DanmakuDensity.values.asNameMap()[json['density']] ??
          DanmakuDensity.normal,
      preventOverlap: json['preventOverlap'] != false,
      blockWords: json['blockWords'] is List
          ? (json['blockWords'] as List).whereType<String>().toList()
          : const [],
      offset: clampDanmakuOffset(
        Duration(milliseconds: (json['offsetMs'] as num?)?.toInt() ?? 0),
      ),
    );
  }

  /// Whether danmaku show while playing. Off until the user turns it on.
  final bool enabled;

  /// A dandanplay-compatible API, e.g. https://api.dandanplay.net or a
  /// self-hosted danmu_api address.
  final String server;
  final String appId;
  final bool autoMatch;

  /// Whether comments from related sources (e.g. other sites) are included.
  final bool withRelated;

  /// Whether a manual match is remembered for the rest of the series.
  final bool rememberManual;
  final double fontScale;
  final double speed;
  final double opacity;

  /// The share of the video height that scrolling comments use.
  final double area;
  final DanmakuDensity density;
  final bool preventOverlap;
  final List<String> blockWords;

  /// The default time offset; positive shows comments later.
  final Duration offset;

  DanmakuSettings copyWith({
    bool? enabled,
    String? server,
    String? appId,
    bool? autoMatch,
    bool? withRelated,
    bool? rememberManual,
    double? fontScale,
    double? speed,
    double? opacity,
    double? area,
    DanmakuDensity? density,
    bool? preventOverlap,
    List<String>? blockWords,
    Duration? offset,
  }) => DanmakuSettings(
    enabled: enabled ?? this.enabled,
    server: server ?? this.server,
    appId: appId ?? this.appId,
    autoMatch: autoMatch ?? this.autoMatch,
    withRelated: withRelated ?? this.withRelated,
    rememberManual: rememberManual ?? this.rememberManual,
    fontScale: (fontScale ?? this.fontScale).clamp(0.5, 2),
    speed: (speed ?? this.speed).clamp(0.5, 2),
    opacity: (opacity ?? this.opacity).clamp(0.1, 1),
    area: area ?? this.area,
    density: density ?? this.density,
    preventOverlap: preventOverlap ?? this.preventOverlap,
    blockWords: blockWords ?? this.blockWords,
    offset: clampDanmakuOffset(offset ?? this.offset),
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'server': isUhdDanmakuServer(server) ? uhdDanmakuRoot : server,
    'appId': appId,
    'autoMatch': autoMatch,
    'withRelated': withRelated,
    'rememberManual': rememberManual,
    'fontScale': fontScale,
    'speed': speed,
    'opacity': opacity,
    'area': area,
    'density': density.name,
    'preventOverlap': preventOverlap,
    'blockWords': blockWords,
    'offsetMs': offset.inMilliseconds,
  };
}

Duration clampDanmakuOffset(Duration value) => Duration(
  milliseconds: value.inMilliseconds.clamp(
    -danmakuMaxOffset.inMilliseconds,
    danmakuMaxOffset.inMilliseconds,
  ),
);

/// A manual match kept for a series: its dandanplay title and how its
/// episode numbers differ from Emby's.
class DanmakuPick {
  const DanmakuPick({
    required this.animeId,
    required this.animeTitle,
    this.episodeDelta = 0,
  });

  final int animeId;
  final String animeTitle;
  final int episodeDelta;
}

/// Secrets such as the danmaku AppSecret, kept out of plain preferences.
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureSecretStore implements SecretStore {
  const SecureSecretStore();

  static const _storage = CredentialStore();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class MemorySecretStore implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// Danmaku settings on this device, plus offsets and manual picks saved per
/// series.
class DanmakuStore extends ChangeNotifier {
  DanmakuStore({PreferenceStore? preferences, SecretStore? secrets})
    : _preferences = preferences ?? SharedPreferenceStore(),
      _secrets = secrets ?? const SecureSecretStore();

  static const _settingsKey = 'danmaku.settings';
  static const _seriesKey = 'danmaku.series';
  static const _secretKey = 'maokai_danmaku_app_secret';
  static const _uhdKey = 'maokai_danmaku_uhd_url';

  /// Series entries kept; the oldest go first.
  static const seriesLimit = 300;

  final PreferenceStore _preferences;
  final SecretStore _secrets;
  DanmakuSettings settings = const DanmakuSettings();
  String appSecret = '';
  Map<String, Map<String, Object?>> _series = {};
  Future<void>? _loading;
  Future<void> _savingServer = Future.value();
  bool serverSaveFailed = false;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final raw = await _preferences.read(_settingsKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) {
          settings = DanmakuSettings.fromJson(decoded);
        }
      }
      final series = await _preferences.read(_seriesKey);
      if (series != null) {
        final decoded = jsonDecode(series);
        if (decoded is Map) {
          _series = {
            for (final entry in decoded.entries)
              if (entry.key is String && entry.value is Map)
                entry.key as String: Map<String, Object?>.from(
                  entry.value as Map,
                ),
          };
        }
      }
    } on FormatException {
      // Broken preferences fall back to the defaults.
    } catch (error) {
      debugPrint('Danmaku preferences unavailable: $error');
    }
    if (settings.server == uhdDanmakuRoot) {
      try {
        final address = await _secrets.read(_uhdKey);
        if (address != null && isUhdDanmakuServer(address)) {
          settings = settings.copyWith(server: address);
        }
      } catch (_) {
        // Keep the incomplete UHD address. Never fall back to a different
        // server and send the user's searches there.
      }
    } else if (isUhdDanmakuServer(settings.server)) {
      // Previous versions stored a manually pasted address in preferences.
      await _saveServer(settings.server);
      if (!serverSaveFailed) {
        await _preferences.write(_settingsKey, jsonEncode(settings.toJson()));
      }
    }
    try {
      appSecret = await _secrets.read(_secretKey) ?? '';
    } catch (error) {
      debugPrint('Danmaku secret unavailable: $error');
    }
    notifyListeners();
  }

  Future<void> update(DanmakuSettings next) async {
    final changed =
        settings.server != next.server &&
        (isUhdDanmakuServer(settings.server) ||
            isUhdDanmakuServer(next.server));
    settings = next;
    if (changed || serverSaveFailed) {
      _savingServer = _savingServer.then((_) => _saveServer(next.server));
    }
    notifyListeners();
    await _savingServer;
    await _preferences.write(_settingsKey, jsonEncode(settings.toJson()));
  }

  Future<void> _saveServer(String address) async {
    final previousFailure = serverSaveFailed;
    try {
      if (isUhdDanmakuServer(address)) {
        await _secrets.write(_uhdKey, address);
      } else {
        await _secrets.delete(_uhdKey);
      }
      serverSaveFailed = false;
    } catch (_) {
      serverSaveFailed = true;
    }
    if (serverSaveFailed != previousFailure) notifyListeners();
  }

  Future<void> setAppSecret(String value) async {
    appSecret = value.trim();
    notifyListeners();
    if (appSecret.isEmpty) {
      await _secrets.delete(_secretKey);
    } else {
      await _secrets.write(_secretKey, appSecret);
    }
  }

  /// The offset saved for [seriesKey], or null to use the default.
  Duration? seriesOffset(String seriesKey) {
    final value = _series[seriesKey]?['offsetMs'];
    return value is num
        ? clampDanmakuOffset(Duration(milliseconds: value.toInt()))
        : null;
  }

  // UHD and the official catalogue do not share title or episode IDs.
  String _pickKey(String seriesKey) =>
      isUhdDanmakuServer(settings.server) ? 'uhd:$seriesKey' : seriesKey;

  DanmakuPick? pick(String seriesKey) {
    final entry = _series[_pickKey(seriesKey)];
    final id = entry?['animeId'];
    if (entry == null || id is! num) return null;
    return DanmakuPick(
      animeId: id.toInt(),
      animeTitle: entry['animeTitle'] is String
          ? entry['animeTitle'] as String
          : '',
      episodeDelta: (entry['episodeDelta'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> saveSeriesOffset(String seriesKey, Duration? offset) =>
      _editSeries(seriesKey, (entry) {
        if (offset == null) {
          entry.remove('offsetMs');
        } else {
          entry['offsetMs'] = clampDanmakuOffset(offset).inMilliseconds;
        }
      });

  Future<void> savePick(String seriesKey, DanmakuPick? pick) =>
      _editSeries(_pickKey(seriesKey), (entry) {
        if (pick == null) {
          entry
            ..remove('animeId')
            ..remove('animeTitle')
            ..remove('episodeDelta');
        } else {
          entry
            ..['animeId'] = pick.animeId
            ..['animeTitle'] = pick.animeTitle
            ..['episodeDelta'] = pick.episodeDelta;
        }
      });

  Future<void> _editSeries(
    String seriesKey,
    void Function(Map<String, Object?> entry) edit,
  ) async {
    final entry = {...?_series.remove(seriesKey)};
    edit(entry);
    entry.remove('at');
    if (entry.isNotEmpty) {
      // Re-inserting keeps the map in least recently used order.
      _series[seriesKey] = {...entry, 'at': DateTime.now().toIso8601String()};
    }
    while (_series.length > seriesLimit) {
      _series.remove(_series.keys.first);
    }
    notifyListeners();
    await _preferences.write(_seriesKey, jsonEncode(_series));
  }
}
