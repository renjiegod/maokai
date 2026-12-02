import '../danmaku/danmaku_settings.dart';
import '../subtitles/online_subtitles.dart';
import '../subtitles/subtitle_library.dart';
import '../subtitles/subtitle_providers.dart';
import '../subtitles/subtitle_settings.dart';
import '../subtitles/subtitle_style.dart';
import '../subtitles/web_client.dart';
import 'anime4k.dart';
import 'playback_controller.dart';

/// What the danmaku, online subtitle and Anime4K features of the player use:
/// settings, the subtitle library, the network and the subtitle providers.
/// Tests pass their own to the player page.
class PlayerExtras {
  PlayerExtras({
    DanmakuStore? danmaku,
    OnlineSubtitleSettingsStore? subtitleSettings,
    SubtitleStyleStore? subtitleStyle,
    OnlineSubtitleLibrary? library,
    WebClient? web,
    this.subtitleProviders,
    this.autoDelay = const Duration(milliseconds: 1500),
    Anime4kStore? anime4k,
  }) : danmaku = danmaku ?? DanmakuStore(),
       subtitleSettings = subtitleSettings ?? OnlineSubtitleSettingsStore(),
       subtitleStyle = subtitleStyle ?? SubtitleStyleStore(),
       library = library ?? OnlineSubtitleLibrary(),
       web = web ?? IoWebClient(),
       anime4k = anime4k ?? Anime4kStore();

  /// The app's instance, shared by the player and the settings pages.
  static PlayerExtras shared = PlayerExtras();

  final DanmakuStore danmaku;
  final OnlineSubtitleSettingsStore subtitleSettings;

  /// How subtitles look on this device, in every player.
  final SubtitleStyleStore subtitleStyle;
  final OnlineSubtitleLibrary library;
  final WebClient web;

  /// The Anime4K settings of mpv players.
  final Anime4kStore anime4k;

  /// Replaces the subtitle providers, e.g. in tests.
  final List<OnlineSubtitleProvider> Function(PlaybackController player)?
  subtitleProviders;

  /// How long after the first frame a preferred or automatic subtitle is
  /// attached, so that the player has applied its own track choices.
  final Duration autoDelay;

  List<OnlineSubtitleProvider> providersFor(PlaybackController player) {
    final custom = subtitleProviders;
    if (custom != null) return custom(player);
    final source = player.plan?.source.id;
    return [
      if (player.directMedia == null && source != null)
        EmbySubtitleProvider(
          api: player.api,
          account: player.account,
          itemId: player.item.id,
          mediaSourceId: source,
          language: subtitleSettings.settings.embyLanguage,
        ),
      XunleiSubtitleProvider(web),
      SubtitleCatProvider(web),
    ];
  }
}
