import 'dart:io';

import '../diagnostics.dart';
import 'android_player.dart';
import 'desktop_player.dart';
import 'mpv_player.dart';
import 'player_engine.dart';

export 'android_player.dart' show ExoMode;
export 'mpv_player.dart' show MpvDecoding;

/// The playback kernels Android offers. Desktop always plays with libmpv.
enum PlayerKernel {
  exoplayer('ExoPlayer'),
  mpv('mpv');

  const PlayerKernel(this.label);

  final String label;

  /// A saved kernel name; ExoPlayer when none or an unknown one is saved.
  static PlayerKernel parse(String? name) =>
      values.asNameMap()[name] ?? exoplayer;
}

/// Creates the engine of a player page and decides which kernel a title can
/// switch to.
class PlayerEngines {
  const PlayerEngines({required this.android, this.build});

  /// The engines of the running platform.
  static final platform = PlayerEngines(android: Platform.isAndroid);

  /// Whether this device chooses between ExoPlayer and mpv.
  final bool android;

  /// Replaces engine creation, e.g. with an engine under test.
  final PlayerEngine Function(PlayerKernel? kernel)? build;

  /// The kernel a new player uses: the one handed over from another player,
  /// else the saved default. Null where there is no choice.
  PlayerKernel? kernelFor(PlayerKernel? requested, PlayerKernel saved) =>
      android ? requested ?? saved : null;

  PlayerEngine create(
    PlayerKernel? kernel, {
    ExoMode exoMode = ExoMode.automatic,
    MpvDecoding decoding = MpvDecoding.automatic,
  }) =>
      build?.call(kernel) ??
      switch (kernel) {
        null => DesktopPlayer(),
        PlayerKernel.exoplayer => AndroidPlayer(mode: exoMode),
        PlayerKernel.mpv => MpvPlayer(decoding: decoding),
      };

  /// Offers mpv for media failures in ExoPlayer and ExoPlayer when mpv stops
  /// responding.
  PlayerKernel? retryKernel(PlayerKernel? kernel, AppDiagnostic? failure) {
    if (!android || failure == null) return null;
    if (kernel == PlayerKernel.mpv &&
        const {
          'engine_unresponsive',
          'playback_stalled',
        }.contains(failure.code)) {
      return PlayerKernel.exoplayer;
    }
    return kernel == PlayerKernel.exoplayer && isMediaFailure(failure)
        ? PlayerKernel.mpv
        : null;
  }

  /// Offers a separate software retry for decoding and format errors.
  bool canRetryMpvSoftware(PlayerKernel? kernel, AppDiagnostic? failure) =>
      android &&
      kernel == PlayerKernel.exoplayer &&
      (const {'decode', 'unsupported_format'}.contains(failure?.code) ||
          isPlayingStuckFailure(failure));

  /// Whether the engine failed on the media itself rather than on reaching
  /// it: an unsupported or broken format, or a decoder or audio output error.
  static bool isMediaFailure(AppDiagnostic failure) {
    if (const {'unsupported_format', 'decode'}.contains(failure.code) ||
        isPlayingStuckFailure(failure)) {
      return true;
    }
    return switch (failure.context) {
      {'stage': 'open_engine'} => true,
      {'stage': 'engine_event', 'engineCode': final String code} =>
        _mediaErrors.hasMatch(code),
      _ => false,
    };
  }

  /// Whether a stall happened while actively playing rather than buffering.
  static bool isPlayingStuckReason(Object? reason) => const {
    'stuck_playing_no_progress',
    'stuck_playing_not_ending',
  }.contains(reason);

  static bool isPlayingStuckFailure(AppDiagnostic? failure) =>
      failure?.code == 'playback_stalled' &&
      isPlayingStuckReason(failure?.context['reason']);

  static final _mediaErrors = RegExp(
    r'^ERROR_CODE_(DECOD|AUDIO_TRACK_|PARSING_|VIDEO_FRAME_PROCESS)',
  );
}
