import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../ui/client_preferences.dart';

/// The Anime4K release whose shaders are bundled in `assets/anime4k`.
const anime4kVersion = '4.0.1';

/// Anime4K's main modes. Each suits a different kind of source; upstream
/// suggests trying A, then B, then C.
enum Anime4kMode {
  a('模式 A', '适合多数 1080p 动画，以及模糊、压缩痕迹多的老片'),
  b('模式 B', '适合 720p 动画和缩小过的片源，锯齿和毛边更少'),
  c('模式 C', '适合本来就清晰的片源，只放大和降噪');

  const Anime4kMode(this.label, this.description);

  final String label;
  final String description;
}

/// The shader sizes upstream offers for weaker and stronger GPUs.
enum Anime4kQuality {
  fast('快速', '适合手机、电视和集成显卡'),
  high('高质量', '画面更细，需要较强的独立显卡');

  const Anime4kQuality(this.label, this.description);

  final String label;
  final String description;
}

/// One Anime4K setup: a mode at a quality.
@immutable
class Anime4kPreset {
  const Anime4kPreset(this.mode, [this.quality = Anime4kQuality.fast]);

  final Anime4kMode mode;
  final Anime4kQuality quality;

  String get label => '${mode.label} · ${quality.label}';

  /// The shader files mpv runs, in order, as upstream's GLSL instructions
  /// list them for this mode and quality.
  List<String> get shaders {
    final fast = quality == Anime4kQuality.fast;
    final size = fast ? 'M' : 'VL';
    return [
      'Anime4K_Clamp_Highlights.glsl',
      ...switch (mode) {
        Anime4kMode.a => [
          'Anime4K_Restore_CNN_$size.glsl',
          'Anime4K_Upscale_CNN_x2_$size.glsl',
        ],
        Anime4kMode.b => [
          'Anime4K_Restore_CNN_Soft_$size.glsl',
          'Anime4K_Upscale_CNN_x2_$size.glsl',
        ],
        Anime4kMode.c => ['Anime4K_Upscale_Denoise_CNN_x2_$size.glsl'],
      },
      'Anime4K_AutoDownscalePre_x2.glsl',
      'Anime4K_AutoDownscalePre_x4.glsl',
      'Anime4K_Upscale_CNN_x2_${fast ? 'S' : 'M'}.glsl',
    ];
  }

  @override
  bool operator ==(Object other) =>
      other is Anime4kPreset && other.mode == mode && other.quality == quality;

  @override
  int get hashCode => Object.hash(mode, quality);

  @override
  String toString() => 'Anime4kPreset(${mode.name}, ${quality.name})';
}

class Anime4kSettings {
  const Anime4kSettings({
    this.enabled = false,
    this.mode = Anime4kMode.a,
    this.quality = Anime4kQuality.fast,
  });

  factory Anime4kSettings.fromJson(Map<String, Object?> json) =>
      Anime4kSettings(
        enabled: json['enabled'] == true,
        mode: Anime4kMode.values.asNameMap()[json['mode']] ?? Anime4kMode.a,
        quality:
            Anime4kQuality.values.asNameMap()[json['quality']] ??
            Anime4kQuality.fast,
      );

  /// Whether mpv players start with Anime4K on. Off by default.
  final bool enabled;
  final Anime4kMode mode;
  final Anime4kQuality quality;

  Anime4kPreset get preset => Anime4kPreset(mode, quality);

  Anime4kSettings copyWith({
    bool? enabled,
    Anime4kMode? mode,
    Anime4kQuality? quality,
  }) => Anime4kSettings(
    enabled: enabled ?? this.enabled,
    mode: mode ?? this.mode,
    quality: quality ?? this.quality,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'mode': mode.name,
    'quality': quality.name,
  };
}

class Anime4kStore extends ChangeNotifier {
  Anime4kStore([PreferenceStore? preferences])
    : _preferences = preferences ?? SharedPreferenceStore();

  static const _key = 'anime4k.settings';

  final PreferenceStore _preferences;
  Anime4kSettings settings = const Anime4kSettings();
  Future<void>? _loading;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final raw = await _preferences.read(_key);
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        settings = Anime4kSettings.fromJson(decoded);
      }
    } catch (error) {
      debugPrint('Anime4K settings unavailable: $error');
    }
    notifyListeners();
  }

  Future<void> update(Anime4kSettings next) async {
    settings = next;
    notifyListeners();
    await _preferences.write(_key, jsonEncode(next.toJson()));
  }
}

/// The mpv commands that make [shaders], given as file paths, the user
/// shaders in that order; with none, they clear them. Each path is
/// appended on its own, so no list separator needs escaping on any system.
List<List<String>> glslShaderCommands(List<String> shaders) => [
  ['change-list', 'glsl-shaders', 'clr', ''],
  for (final path in shaders) ['change-list', 'glsl-shaders', 'append', path],
];

/// The mpv `hwdec` while Anime4K is [on]. On Android, copy-back MediaCodec
/// decoding ([shaderHwdec]) hands every frame to mpv's renderer as an
/// ordinary texture that the shaders can read; zero-copy frames depend on
/// each device's AImageReader and EGL support. Software decoding (`no`)
/// already gives ordinary textures and stays.
String anime4kHwdec(
  String normal, {
  required bool on,
  required String shaderHwdec,
}) => on && normal != 'no' ? shaderHwdec : normal;
