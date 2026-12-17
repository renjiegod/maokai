import 'package:flutter/foundation.dart';

/// Playback status that one device reports to the others of the same account.
enum RemoteStatus { idle, loading, playing, paused, buffering, ended, error }

class RemoteState {
  const RemoteState({
    this.status = RemoteStatus.idle,
    this.serverId,
    this.itemId,
    this.title,
    this.subtitle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.hasPrevious = false,
    this.hasNext = false,
    this.volume,
    this.catalogVersion,
    this.catalogReady = false,
    this.settingsVersion,
    this.proxyConnection,
    this.rendererUdn,
    this.at,
  });

  final RemoteStatus status;
  final String? serverId;
  final String? itemId;
  final String? title;
  final String? subtitle;
  final Duration position;
  final Duration duration;
  final bool hasPrevious;
  final bool hasNext;

  /// Effective player volume (0–100). Older peers omit this capability.
  final int? volume;
  final int? catalogVersion;
  final bool catalogReady;
  final int? settingsVersion;
  final String? proxyConnection;

  /// The public UPnP identifier of the renderer on this device, when enabled.
  final String? rendererUdn;

  /// When the state was received, for extrapolating the position while playing.
  final DateTime? at;

  bool get active =>
      status != RemoteStatus.idle && status != RemoteStatus.ended;

  Duration positionAt(DateTime now) {
    final received = at;
    if (status != RemoteStatus.playing || received == null) return position;
    final moved = position + now.difference(received);
    if (duration > Duration.zero && moved > duration) return duration;
    return moved;
  }

  Map<String, Object?> toJson() => {
    'status': status.name,
    'serverId': ?serverId,
    'itemId': ?itemId,
    'title': ?title,
    'subtitle': ?subtitle,
    'positionMs': position.inMilliseconds,
    'durationMs': duration.inMilliseconds,
    'hasPrevious': hasPrevious,
    'hasNext': hasNext,
    'volume': ?volume,
    'catalogVersion': ?catalogVersion,
    if (catalogVersion != null) 'catalogReady': catalogReady,
    'settingsVersion': ?settingsVersion,
    'proxyConnection': ?proxyConnection,
    'rendererUdn': ?rendererUdn,
  };

  static RemoteState? fromJson(Object? value, {DateTime? at}) {
    if (value is! Map) return null;
    String? text(String key) {
      final v = value[key];
      return v is String && v.isNotEmpty ? v : null;
    }

    Duration ms(String key) {
      final v = value[key];
      return v is num && v >= 0
          ? Duration(milliseconds: v.round())
          : Duration.zero;
    }

    return RemoteState(
      status:
          RemoteStatus.values.asNameMap()[value['status']] ?? RemoteStatus.idle,
      serverId: text('serverId'),
      itemId: text('itemId'),
      title: text('title'),
      subtitle: text('subtitle'),
      position: ms('positionMs'),
      duration: ms('durationMs'),
      hasPrevious: value['hasPrevious'] == true,
      hasNext: value['hasNext'] == true,
      volume: switch (value['volume']) {
        final int level when level >= 0 && level <= 100 => level,
        _ => null,
      },
      catalogVersion: value['catalogVersion'] is int
          ? value['catalogVersion'] as int
          : null,
      catalogReady: value['catalogReady'] == true,
      settingsVersion: value['settingsVersion'] is int
          ? value['settingsVersion'] as int
          : null,
      proxyConnection: text('proxyConnection'),
      rendererUdn: text('rendererUdn'),
      at: at,
    );
  }

  /// Whether a new state should be sent right away rather than on the next tick.
  bool differsMaterially(RemoteState other) =>
      status != other.status ||
      itemId != other.itemId ||
      title != other.title ||
      hasNext != other.hasNext ||
      volume != other.volume ||
      hasPrevious != other.hasPrevious ||
      (position - other.position).abs() > const Duration(seconds: 3);
}

class RemoteFailure implements Exception {
  const RemoteFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A player that other devices can control.
abstract interface class RemotePlayable {
  Listenable get changes;
  RemoteState get remoteState;
  Future<void> toggle();
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> next();
  Future<void> previous();
  Future<void> setVolume(int value);
  Future<void> stop();
}

typedef RemoteLauncher = Future<void> Function({
  required String serverId,
  required String itemId,
  Duration? position,
});

/// The current device's remote-controllable playback.
///
/// The player page attaches while it is open; the library shell provides the
/// launcher that opens a title another device asked for.
class RemotePlayback extends ChangeNotifier {
  RemotePlayback();

  static final instance = RemotePlayback();

  RemotePlayable? _active;
  RemoteLauncher? launcher;

  RemotePlayable? get active => _active;

  RemoteState get state => _active?.remoteState ?? const RemoteState();

  void attach(RemotePlayable playable) {
    _active?.changes.removeListener(notifyListeners);
    _active = playable;
    playable.changes.addListener(notifyListeners);
    notifyListeners();
  }

  void detach(RemotePlayable playable) {
    if (!identical(_active, playable)) return;
    playable.changes.removeListener(notifyListeners);
    _active = null;
    notifyListeners();
  }

  /// Runs a command sent by another device. Throws [RemoteFailure] when it cannot.
  Future<void> execute(String command, Map<String, Object?> args) async {
    if (command == 'playItem') {
      final serverId = args['serverId'];
      final itemId = args['itemId'];
      final position = args['positionMs'];
      if (serverId is! String ||
          serverId.isEmpty ||
          itemId is! String ||
          itemId.isEmpty) {
        throw const RemoteFailure('播放请求缺少媒体信息。');
      }
      final launch = launcher;
      if (launch == null) {
        throw const RemoteFailure('这台设备还没有登录 Emby，无法播放。');
      }
      await launch(
        serverId: serverId,
        itemId: itemId,
        // Without a position the target resumes where the account left off.
        position: position is num && position >= 0
            ? Duration(milliseconds: position.round())
            : null,
      );
      return;
    }
    final player = _active;
    if (player == null) {
      throw const RemoteFailure('这台设备当前没有在播放。');
    }
    switch (command) {
      case 'toggle':
        await player.toggle();
      case 'play':
        await player.play();
      case 'pause':
        await player.pause();
      case 'seek':
        final position = args['positionMs'];
        if (position is! num || position < 0) {
          throw const RemoteFailure('跳转位置无效。');
        }
        await player.seek(Duration(milliseconds: position.round()));
      case 'seekBy':
        final delta = args['deltaMs'];
        if (delta is! num) throw const RemoteFailure('跳转时长无效。');
        final target =
            player.remoteState.position + Duration(milliseconds: delta.round());
        await player.seek(target < Duration.zero ? Duration.zero : target);
      case 'next':
        await player.next();
      case 'previous':
        await player.previous();
      case 'setVolume':
        final value = args['volume'];
        if (value is! int || value < 0 || value > 100) {
          throw const RemoteFailure('音量无效。');
        }
        if (player.remoteState.volume == null) {
          throw const RemoteFailure('当前设备不支持调整音量。');
        }
        await player.setVolume(value);
      case 'stop':
        await player.stop();
      default:
        throw const RemoteFailure('这台设备不支持该遥控指令，请更新 Maokai。');
    }
  }
}
