import 'package:flutter/foundation.dart';

import '../cloud/remote.dart';
import '../danmaku/danmaku_session.dart';
import '../ui/media_widgets.dart' show episodeLabel;
import 'engine_factory.dart';
import 'playback_controller.dart';
import 'player_engine.dart';
import 'sleep_timer.dart';

/// Lets other devices of the Maokai account control an open player.
class PlaybackRemote implements RemoteAdvancedPlayable {
  PlaybackRemote(
    this.player, {
    required this.close,
    this.danmaku,
    this.onToggleControls,
    this.kernelLabel,
    this.canSwitchKernel = false,
    this.onSwitchKernel,
    this.qualityLabelOf,
  }) : _changes = Listenable.merge([player, ?danmaku, player.sleep]);

  final PlaybackController player;

  /// Closes the player page.
  final Future<void> Function() close;
  final DanmakuSession? danmaku;
  final VoidCallback? onToggleControls;
  final String? Function()? kernelLabel;
  final bool canSwitchKernel;
  final void Function(PlayerKernel kernel)? onSwitchKernel;
  final String? Function()? qualityLabelOf;
  final Listenable _changes;

  @override
  Listenable get changes => _changes;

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
    final selectedAudio = player.snapshot.audioTracks
        .where((track) => track.selected)
        .firstOrNull;
    final selectedSubtitle = player.snapshot.subtitleTracks
        .where((track) => track.selected)
        .firstOrNull;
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
      speed: player.rate,
      fit: player.fit.name,
      danmaku: danmaku?.enabled,
      engine: kernelLabel?.call(),
      audioLabel: selectedAudio?.label,
      subtitleLabel: selectedSubtitle?.label ?? '关闭',
      sleepLabel: player.sleep.active ? player.sleep.label : null,
      qualityLabel: qualityLabelOf?.call(),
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

  @override
  Future<void> setSpeed(double speed) => player.setSpeed(speed);

  @override
  Future<void> setFit(String fit) async {
    final target = VideoFit.values.asNameMap()[fit];
    if (target == null || !player.engine.supportedFits.contains(target)) {
      throw const RemoteFailure('当前内核不支持该画面比例。');
    }
    await player.setFit(target);
  }

  @override
  Future<void> setDanmaku(bool enabled) async {
    final session = danmaku;
    if (session == null) throw const RemoteFailure('当前播放不支持弹幕开关。');
    await session.setEnabled(enabled);
  }

  @override
  Future<void> toggleControls() async {
    onToggleControls?.call();
  }

  @override
  Future<void> setSleep(String mode, {int? minutes}) async {
    final sleep = player.sleep;
    switch (mode) {
      case 'off':
        sleep.cancel();
      case 'end':
        sleep.stopAtEnd();
      case 'minutes':
        if (minutes == null || minutes < 1 || minutes > 360) {
          throw const RemoteFailure('定时时长无效。');
        }
        sleep.start(Duration(minutes: minutes));
      default:
        throw const RemoteFailure('睡眠定时模式无效。');
    }
  }

  @override
  Future<Map<String, Object?>> getPlayerOptions() async {
    final audio = player.snapshot.audioTracks
        .where((track) => track.supported)
        .take(24)
        .map(
          (track) => {
            'id': track.id,
            'label': track.label,
            'selected': track.selected,
          },
        )
        .toList();
    final subtitle = player.snapshot.subtitleTracks
        .where((track) => track.supported)
        .take(32)
        .map(
          (track) => {
            'id': track.id,
            'label': track.label,
            'selected': track.selected,
          },
        )
        .toList();
    final queue = player.queue;
    final currentIndex = queue.indexWhere((entry) => entry.id == player.item.id);
    // Keep queue payload well within maokai-server's 32 KiB result limit.
    final windowStart = queue.length <= 60
        ? 0
        : (currentIndex - 20).clamp(0, queue.length - 60);
    final windowEnd = (windowStart + 60).clamp(0, queue.length);
    final queueItems = [
      for (var i = windowStart; i < windowEnd; i++)
        {
          'index': i,
          'id': queue[i].id,
          'label': queue[i].type == 'Episode'
              ? episodeLabel(queue[i], withName: true)
              : queue[i].name,
          'current': i == currentIndex,
          'played': queue[i].userData.played,
        },
    ];
    return {
      'audioTracks': audio,
      'subtitleTracks': subtitle,
      'queue': queueItems,
      'currentQueueIndex': currentIndex,
      'queueTotal': queue.length,
      'fits': [
        for (final fit in VideoFit.values)
          if (player.engine.supportedFits.contains(fit))
            {
              'id': fit.name,
              'label': fit.label,
              'selected': player.fit == fit,
            },
      ],
      'speed': player.rate,
      'danmaku': danmaku?.enabled ?? false,
      'sleepMode': switch (player.sleep.mode) {
        SleepMode.off => 'off',
        SleepMode.endOfItem => 'end',
        SleepMode.timed => 'minutes',
      },
      'sleepLabel': player.sleep.active ? player.sleep.label : null,
      'engine': kernelLabel?.call(),
      'canSwitchKernel': canSwitchKernel,
    };
  }

  @override
  Future<void> selectAudio(String id) async {
    final track = player.snapshot.audioTracks
        .where((entry) => entry.supported && entry.id == id)
        .firstOrNull;
    if (track == null) throw const RemoteFailure('找不到选中的音轨。');
    await player.audio(track);
  }

  @override
  Future<void> selectSubtitle(String id) async {
    if (id.isEmpty) {
      await player.subtitle(null);
      return;
    }
    final track = player.snapshot.subtitleTracks
        .where((entry) => entry.supported && entry.id == id)
        .firstOrNull;
    if (track == null) throw const RemoteFailure('找不到选中的字幕。');
    await player.subtitle(track);
  }

  @override
  Future<void> playQueueIndex(int index) async {
    if (index < 0 || index >= player.queue.length) {
      throw const RemoteFailure('选集编号超出范围。');
    }
    await player.jumpTo(player.queue[index]);
  }

  @override
  Future<void> switchKernel(String kernel) async {
    final switcher = onSwitchKernel;
    if (!canSwitchKernel || switcher == null) {
      throw const RemoteFailure('当前设备不支持切换播放内核。');
    }
    final target = switch (kernel) {
      'exoplayer' => PlayerKernel.exoplayer,
      'mpv' => PlayerKernel.mpv,
      _ => throw const RemoteFailure('未知的播放内核。'),
    };
    switcher(target);
  }
}
