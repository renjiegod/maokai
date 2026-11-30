import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../ui/client_preferences.dart';

/// The online subtitle providers, by ID, with their names.
const onlineSubtitleProviders = {
  'emby': 'Emby 服务器',
  'xunlei': '迅雷',
  'subtitlecat': 'SubtitleCat',
};

/// The lowest score an automatic download accepts.
const autoFetchThreshold = 85;

class OnlineSubtitleSettings {
  const OnlineSubtitleSettings({
    this.providers = const {'emby', 'xunlei', 'subtitlecat'},
    this.autoFetch = false,
    this.embyLanguage = 'chi',
  });

  factory OnlineSubtitleSettings.fromJson(Map<String, Object?> json) =>
      OnlineSubtitleSettings(
        providers: json['providers'] is List
            ? {
                for (final id
                    in (json['providers'] as List).whereType<String>())
                  if (onlineSubtitleProviders.containsKey(id)) id,
              }
            : const {'emby', 'xunlei', 'subtitlecat'},
        autoFetch: json['autoFetch'] == true,
        embyLanguage:
            json['embyLanguage'] is String &&
                RegExp(r'^[a-z]{3}$').hasMatch(json['embyLanguage'] as String)
            ? json['embyLanguage'] as String
            : 'chi',
      );

  /// Providers searched by default.
  final Set<String> providers;

  /// Downloads a close match by itself when nothing else is shown. Off by
  /// default.
  final bool autoFetch;

  /// The language asked of the Emby server, as a three-letter code.
  final String embyLanguage;

  OnlineSubtitleSettings copyWith({
    Set<String>? providers,
    bool? autoFetch,
    String? embyLanguage,
  }) => OnlineSubtitleSettings(
    providers: providers ?? this.providers,
    autoFetch: autoFetch ?? this.autoFetch,
    embyLanguage: embyLanguage ?? this.embyLanguage,
  );

  Map<String, Object?> toJson() => {
    'providers': providers.toList(),
    'autoFetch': autoFetch,
    'embyLanguage': embyLanguage,
  };
}

class OnlineSubtitleSettingsStore extends ChangeNotifier {
  OnlineSubtitleSettingsStore([PreferenceStore? preferences])
    : _preferences = preferences ?? SharedPreferenceStore();

  static const _key = 'online_subtitles.settings';

  final PreferenceStore _preferences;
  OnlineSubtitleSettings settings = const OnlineSubtitleSettings();
  Future<void>? _loading;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final raw = await _preferences.read(_key);
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        settings = OnlineSubtitleSettings.fromJson(decoded);
      }
    } catch (error) {
      debugPrint('Online subtitle settings unavailable: $error');
    }
    notifyListeners();
  }

  Future<void> update(OnlineSubtitleSettings next) async {
    settings = next;
    notifyListeners();
    await _preferences.write(_key, jsonEncode(next.toJson()));
  }
}
