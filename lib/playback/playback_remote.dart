import 'package:flutter/foundation.dart';

import '../cloud/remote.dart';
import 'playback_controller.dart';
import 'player_engine.dart';

/// Lets other devices of the Maokai account control an open player.
class PlaybackRemote implements RemotePlayable {
  PlaybackRemote(this.player, {required this.close});

  final PlaybackController player;

  /// Closes the player page.
  final Future<void> Function() close;

  @override
  Listenable get changes => player;

  bool get _playing => player.snapshot.state == EngineState.playing;

  @override
  RemoteState get remoteState {
    final item = player.item;
    final season = item.seasonNumber;
    final episode = item.episodeNumber;
    final subtitle = [
      ?item.seriesName,
      if (season != null && episode != null)
        'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}',
    ].join(' · ');
    final status = player.error != null
        ? RemoteStatus.error
        : player.loading
        ? RemoteStatus.loading
        : switch (player.snapshot.state) {
            EngineState.idle => RemoteStatus.loading,
            EngineState.buffering => RemoteStatus.buffering,
            EngineState.playing => RemoteStatus.playing,
            EngineState.paused => RemoteStatus.paused,
            EngineState.ended => RemoteStatus.ended,
            EngineState.error => RemoteStatus.error,
          };
    return RemoteState(
      status: status,
      serverId: player.account.serverId,
      itemId: item.id,
      title: item.name,
      subtitle: subtitle.isEmpty ? null : subtitle,
      position: player.position,
      duration: player.duration,
      hasPrevious: player.hasPrevious,
      hasNext: player.hasNext,
      volume: (player.volume * 100).round(),
    );
  }

  @override
  Future<void> toggle() => player.toggle();

  @override
  Future<void> play() async {
    if (!_playing) await player.toggle();
  }

  @override
  Future<void> pause() async {
    if (_playing) await player.toggle();
  }

  @override
  Future<void> seek(Duration position) => player.seek(position);

  @override
  Future<void> next() async {
    if (!player.hasNext) throw const RemoteFailure('已经是最后一集。');
    await player.moveEpisode(1);
  }

  @override
  Future<void> previous() async {
    if (!player.hasPrevious) throw const RemoteFailure('已经是第一集。');
    await player.moveEpisode(-1);
  }

  @override
  Future<void> setVolume(int value) => player.setVolume(value / 100);

  @override
  Future<void> stop() => close();
}
