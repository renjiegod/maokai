import 'package:flutter/foundation.dart';

const remoteControlVersion = 2;

/// Playback status that one device reports to the others of the same account.
enum RemoteStatus { idle, loading, playing, paused, buffering, ended, error }

/// Live summary of what the TV app is currently showing and focusing.
class TvScreenState {
  const TvScreenState({
    this.page = 'home',
    this.title,
    this.section,
    this.focused,
    this.textInput = false,
    this.textHint,
    this.textValue,
    this.canPop = false,
  });

  final String page;
  final String? title;
  final int? section;
  final String? focused;
  final bool textInput;
  final String? textHint;
  final String? textValue;
  final bool canPop;

  Map<String, Object?> toJson() => {
    'page': page,
    'title': ?title,
    'section': ?section,
    'focused': ?focused,
    if (textInput) 'textInput': true,
    'textHint': ?textHint,
    'textValue': ?textValue,
    if (canPop) 'canPop': true,
  };

  static TvScreenState? fromJson(Object? value) {
    if (value is! Map) return null;
    String? text(String key) {
      final v = value[key];
      return v is String && v.isNotEmpty ? v : null;
    }

    final section = value['section'];
    return TvScreenState(
      page: text('page') ?? 'home',
      title: text('title'),
      section: section is int ? section : null,
      focused: text('focused'),
      textInput: value['textInput'] == true,
      textHint: text('textHint'),
      textValue: value['textValue'] is String
          ? value['textValue'] as String
          : null,
      canPop: value['canPop'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TvScreenState &&
      page == other.page &&
      title == other.title &&
      section == other.section &&
      focused == other.focused &&
      textInput == other.textInput &&
      textHint == other.textHint &&
      textValue == other.textValue &&
      canPop == other.canPop;

  @override
  int get hashCode => Object.hash(
    page,
    title,
    section,
    focused,
    textInput,
    textHint,
    textValue,
    canPop,
  );
}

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
    this.speed,
    this.fit,
    this.danmaku,
    this.engine,
    this.audioLabel,
    this.subtitleLabel,
    this.sleepLabel,
    this.qualityLabel,
    this.catalogVersion,
    this.catalogReady = false,
    this.settingsVersion,
    this.controlVersion,
    this.screen,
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
  final double? speed;
  final String? fit;
  final bool? danmaku;
  final String? engine;
  final String? audioLabel;
  final String? subtitleLabel;
  final String? sleepLabel;
  final String? qualityLabel;
  final int? catalogVersion;
  final bool catalogReady;
  final int? settingsVersion;
  final int? controlVersion;
  final TvScreenState? screen;
  final String? proxyConnection;

  /// The public UPnP identifier of the renderer on this device, when enabled.
  final String? rendererUdn;

  /// When the state was received, for extrapolating the position while playing.
  final DateTime? at;

  bool get active =>
      status != RemoteStatus.idle && status != RemoteStatus.ended;

  bool get supportsFullControl =>
      controlVersion != null && controlVersion! >= remoteControlVersion;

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
    'speed': ?speed,
    'fit': ?fit,
    'danmaku': ?danmaku,
    'engine': ?engine,
    'audioLabel': ?audioLabel,
    'subtitleLabel': ?subtitleLabel,
    'sleepLabel': ?sleepLabel,
    'qualityLabel': ?qualityLabel,
    'catalogVersion': ?catalogVersion,
    if (catalogVersion != null) 'catalogReady': catalogReady,
    'settingsVersion': ?settingsVersion,
    'controlVersion': ?controlVersion,
    if (screen != null) 'screen': screen!.toJson(),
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

    final rawSpeed = value['speed'];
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
      speed: rawSpeed is num && rawSpeed.isFinite && rawSpeed > 0
          ? rawSpeed.toDouble()
          : null,
      fit: text('fit'),
      danmaku: value['danmaku'] is bool ? value['danmaku'] as bool : null,
      engine: text('engine'),
      audioLabel: text('audioLabel'),
      subtitleLabel: text('subtitleLabel'),
      sleepLabel: text('sleepLabel'),
      qualityLabel: text('qualityLabel'),
      catalogVersion: value['catalogVersion'] is int
          ? value['catalogVersion'] as int
          : null,
      catalogReady: value['catalogReady'] == true,
      settingsVersion: value['settingsVersion'] is int
          ? value['settingsVersion'] as int
          : null,
      controlVersion: value['controlVersion'] is int
          ? value['controlVersion'] as int
          : null,
      screen: TvScreenState.fromJson(value['screen']),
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
      speed != other.speed ||
      fit != other.fit ||
      danmaku != other.danmaku ||
      engine != other.engine ||
      audioLabel != other.audioLabel ||
      subtitleLabel != other.subtitleLabel ||
      sleepLabel != other.sleepLabel ||
      qualityLabel != other.qualityLabel ||
      screen != other.screen ||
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

/// Extended remote controls supported by the full Maokai player.
abstract interface class RemoteAdvancedPlayable implements RemotePlayable {
  Future<void> setSpeed(double speed);
  Future<void> setFit(String fit);
  Future<void> setDanmaku(bool enabled);
  Future<void> toggleControls();
  Future<void> setSleep(String mode, {int? minutes});
  Future<Map<String, Object?>> getPlayerOptions();
  Future<void> selectAudio(String id);
  Future<void> selectSubtitle(String id);
  Future<void> playQueueIndex(int index);
  Future<void> switchKernel(String kernel);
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
  Future<Map<String, Object?>?> execute(
    String command,
    Map<String, Object?> args,
  ) async {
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
      return null;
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
      case 'setSpeed':
        final advanced = _requireAdvanced(player);
        final speed = args['speed'];
        if (speed is! num || speed < 0.25 || speed > 3.0) {
          throw const RemoteFailure('播放速度无效。');
        }
        await advanced.setSpeed(speed.toDouble());
      case 'setFit':
        final advanced = _requireAdvanced(player);
        final fit = args['fit'];
        if (fit is! String || fit.isEmpty) {
          throw const RemoteFailure('画面比例无效。');
        }
        await advanced.setFit(fit);
      case 'setDanmaku':
        final advanced = _requireAdvanced(player);
        final enabled = args['enabled'];
        if (enabled is! bool) {
          throw const RemoteFailure('弹幕参数无效。');
        }
        await advanced.setDanmaku(enabled);
      case 'toggleControls':
        final advanced = _requireAdvanced(player);
        await advanced.toggleControls();
      case 'setSleep':
        final advanced = _requireAdvanced(player);
        final mode = args['mode'];
        final minutes = args['minutes'];
        if (mode is! String || mode.isEmpty) {
          throw const RemoteFailure('睡眠定时参数无效。');
        }
        await advanced.setSleep(mode, minutes: minutes is int ? minutes : null);
      case 'getPlayerOptions':
        final advanced = _requireAdvanced(player);
        return await advanced.getPlayerOptions();
      case 'selectAudio':
        final advanced = _requireAdvanced(player);
        final id = args['id'];
        if (id is! String || id.isEmpty) {
          throw const RemoteFailure('音轨参数无效。');
        }
        await advanced.selectAudio(id);
      case 'selectSubtitle':
        final advanced = _requireAdvanced(player);
        final id = args['id'];
        if (id is! String) {
          throw const RemoteFailure('字幕参数无效。');
        }
        await advanced.selectSubtitle(id);
      case 'playQueueItem':
        final advanced = _requireAdvanced(player);
        final index = args['index'];
        if (index is! int || index < 0) {
          throw const RemoteFailure('选集编号无效。');
        }
        await advanced.playQueueIndex(index);
      case 'switchKernel':
        final advanced = _requireAdvanced(player);
        final kernel = args['kernel'];
        if (kernel is! String || kernel.isEmpty) {
          throw const RemoteFailure('播放内核参数无效。');
        }
        await advanced.switchKernel(kernel);
      default:
        throw const RemoteFailure('这台设备不支持该遥控指令，请更新 Maokai。');
    }
    return null;
  }

  static RemoteAdvancedPlayable _requireAdvanced(RemotePlayable player) {
    if (player is RemoteAdvancedPlayable) return player;
    throw const RemoteFailure('当前播放器不支持此操作。');
  }
}
