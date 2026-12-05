import 'dart:async';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import '../network/global_proxy.dart';
import '../ui/client_preferences.dart';
import 'bif.dart';
import 'playback_controller.dart';
import 'player_engine.dart';

/// Whether the player shows a thumbnail above the seek position. On unless
/// turned off in the playback settings.
class SeekThumbnailSettings extends ChangeNotifier {
  SeekThumbnailSettings([PreferenceStore? store])
    : _store = store ?? SharedPreferenceStore();

  /// The app's instance, shared by the player and the settings page.
  static final instance = SeekThumbnailSettings();

  static const _key = 'seek_thumbnails';
  final PreferenceStore _store;
  Future<void>? _loading;
  bool enabled = true;

  /// Reads the saved choice once. Until then, or if it cannot be read,
  /// thumbnails stay on.
  Future<void> load() => _loading ??= _read();

  Future<void> _read() async {
    try {
      final saved = await _store.read(_key);
      if (saved != null) enabled = saved != 'false';
    } catch (error) {
      debugPrint('Seek thumbnail settings unavailable: $error');
    }
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    await load();
    if (enabled == value) return;
    enabled = value;
    notifyListeners();
    try {
      await _store.write(_key, '$value');
    } catch (error, stack) {
      recordFailure(error, stack, operation: '保存进度条缩略图设置');
    }
  }
}

/// Thumbnails of the title on screen, read from the BIF file Emby keeps for
/// the playing version. The file is fetched once the title has played for
/// [delay], or as soon as the viewer starts to seek, so that it never
/// competes with the start of playback. Only the current title's file stays
/// in memory. Downloads, network storage and servers without thumbnails
/// simply have none; failures are logged, not shown.
class SeekThumbnails extends ChangeNotifier {
  SeekThumbnails({
    required this.player,
    SeekThumbnailSettings? settings,
    DiagnosticLog? diagnostics,
    this.delay = const Duration(seconds: 3),
  }) : settings = settings ?? SeekThumbnailSettings.instance,
       _diagnostics = diagnostics ?? DiagnosticLog.shared;

  /// The width Emby extracts thumbnails at.
  static const width = 320;

  /// Larger files are skipped. Emby's file for a feature film is a few MB,
  /// and Android's network bridge refuses anything over 24 MiB.
  static const maxBytes = 32 * 1024 * 1024;

  /// Decoded frames kept for scrubbing back and forth.
  static const _cachedImages = 12;

  final PlaybackController player;
  final SeekThumbnailSettings settings;

  /// How long the title plays before its thumbnails are fetched.
  final Duration delay;
  final DiagnosticLog _diagnostics;

  BifFile? _file;
  double _aspectRatio = 16 / 9;
  String? _target;
  Future<void>? _fetching;
  EmbyRoute? _route;
  CancelToken? _request;
  Timer? _wait;
  int _revision = 0;
  final _images = <int, ui.Image>{};
  final _decoding = <int, Future<ui.Image?>>{};
  bool _started = false;
  bool _disposed = false;

  /// Why the current title has no thumbnails, when the server had none or
  /// the request failed.
  AppDiagnostic? failure;

  /// Whether thumbnails of the title on screen are ready. The player does
  /// not announce every switch of title at once, so this checks it.
  bool get available => _file != null && _target == _current;

  /// Width over height of the thumbnails.
  double get aspectRatio => _aspectRatio;

  /// Changes whenever the thumbnails are replaced or dropped.
  int get revision => _revision;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    player.addListener(_sync);
    settings.addListener(_sync);
    unawaited(settings.load());
    _sync();
  }

  /// The account, title and version on screen, when they can have
  /// thumbnails from Emby. Checked on every player update, so kept cheap.
  String? get _current {
    final source = player.plan?.source;
    if (!settings.enabled || source == null || player.directMedia != null) {
      return null;
    }
    final account = player.account;
    return [
      account.serverId,
      account.userId,
      player.item.id,
      source.id,
    ].join('\n');
  }

  void _sync() {
    if (_disposed) return;
    final target = _current;
    if (target != _target) {
      final had = _file != null;
      _clear();
      _target = target;
      if (had) _notify();
    }
    if (_file == null &&
        _fetching != null &&
        !identical(_route, player.account.route)) {
      // Tried on a route the viewer has since left: try the new one.
      _request?.cancel();
      _request = null;
      _fetching = null;
      failure = null;
      _revision++;
    }
    if (target == null || _fetching != null || _wait != null) return;
    if (!player.loading &&
        player.error == null &&
        player.snapshot.state == EngineState.playing) {
      _wait = Timer(delay, () {
        _wait = null;
        unawaited(_fetch());
      });
    }
  }

  /// Fetches the thumbnails now unless they are on their way, e.g. when the
  /// viewer seeks before the title has played for [delay].
  Future<void> prepare() {
    _sync();
    if (_disposed || _target == null) return Future.value();
    _wait?.cancel();
    _wait = null;
    return _fetch();
  }

  /// Starts the fetch unless the title is still opening; the next update
  /// that finds it playing tries again.
  Future<void> _fetch() {
    if (_fetching case final Future<void> fetching) return fetching;
    if (player.loading || player.plan == null) return Future.value();
    return _fetching = _load();
  }

  Future<void> _load() async {
    final plan = player.plan!;
    final revision = _revision;
    final account = player.account;
    _route = account.route;
    final context = globalProxy.routeFor(account.route).diagnosticContext;
    final token = CancelToken();
    _request = token;
    try {
      final bytes = await player.api.thumbnailBif(
        account,
        player.item.id,
        mediaSourceId: plan.source.id,
        width: width,
        cancelToken: token,
      );
      if (!_isCurrent(revision)) return;
      if (bytes.length > maxBytes) {
        _record(
          'bif_too_large',
          '进度条缩略图文件过大，已跳过。',
          context: {...context, 'responseBytes': bytes.length},
        );
        return;
      }
      final file = bytes.isEmpty ? null : BifFile.parse(bytes);
      if (file == null || file.isEmpty) {
        _recordNone({...context, 'responseBytes': bytes.length});
        return;
      }
      // The first frame gives the shape and shows that the frames decode.
      final first = await _decodeFrame(file, 0);
      if (!_isCurrent(revision)) {
        first?.dispose();
        return;
      }
      if (first == null) {
        _record(
          'bif_invalid',
          'Emby 返回的进度条缩略图无法读取。',
          context: {...context, 'reason': 'frame_decode'},
        );
        return;
      }
      _aspectRatio = first.width / first.height;
      _file = file;
      _revision++;
      _keep(0, first);
      _notify();
    } on FormatException catch (error) {
      if (_isCurrent(revision)) {
        _record(
          'bif_invalid',
          'Emby 返回的进度条缩略图无法读取。',
          context: {...context, 'reason': error.message},
        );
      }
    } catch (error, stack) {
      if (error is EmbyException && error.kind == EmbyErrorKind.cancelled) {
        return;
      }
      if (error is EmbyException && error.kind == EmbyErrorKind.notFound) {
        // Emby's other way of saying the version has no thumbnails.
        if (_isCurrent(revision)) {
          _recordNone({...context, 'reason': 'not_found'});
        }
        return;
      }
      if (_isCurrent(revision)) {
        // Emby request failures are already in the log with their route.
        failure = recordFailure(
          error,
          stack,
          operation: '读取进度条缩略图',
          context: context,
          log: _diagnostics,
        );
      }
    } finally {
      if (identical(_request, token)) _request = null;
    }
  }

  bool _isCurrent(int revision) => !_disposed && revision == _revision;

  /// Notes that Emby has no thumbnails for the version, which is no failure.
  void _recordNone(Map<String, Object?> context) =>
      _record('bif_empty', 'Emby 还没有为这个版本生成进度条缩略图。', context: context);

  void _record(
    String code,
    String message, {
    Map<String, Object?> context = const {},
  }) {
    failure = _diagnostics.record(
      operation: '读取进度条缩略图',
      code: code,
      message: message,
      context: context,
    );
  }

  /// The frame nearest to [position], or -1 without thumbnails.
  int frameAt(Duration position) => available ? _file!.nearest(position) : -1;

  /// A decoded copy of frame [index] for the caller to dispose, or null when
  /// the thumbnails changed meanwhile or the frame does not decode.
  Future<ui.Image?> image(int index) async {
    final file = _file;
    if (file == null || index < 0 || index >= file.length) return null;
    final revision = _revision;
    var image = _images.remove(index);
    if (image == null) {
      await (_decoding[index] ??= _decode(file, index, revision));
      if (!_isCurrent(revision)) return null;
      image = _images.remove(index);
      if (image == null) return null;
    }
    _images[index] = image;
    return image.clone();
  }

  Future<ui.Image?> _decode(BifFile file, int index, int revision) async {
    final image = await _decodeFrame(file, index);
    if (!_isCurrent(revision)) {
      image?.dispose();
      return null;
    }
    _decoding.remove(index);
    if (image != null) _keep(index, image);
    return image;
  }

  void _keep(int index, ui.Image image) {
    _images.remove(index)?.dispose();
    _images[index] = image;
    while (_images.length > _cachedImages) {
      _images.remove(_images.keys.first)!.dispose();
    }
  }

  static Future<ui.Image?> _decodeFrame(BifFile file, int index) async {
    try {
      final codec = await ui.instantiateImageCodec(file.frame(index));
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  void _clear() {
    _wait?.cancel();
    _wait = null;
    _request?.cancel();
    _request = null;
    _fetching = null;
    _file = null;
    _aspectRatio = 16 / 9;
    failure = null;
    _revision++;
    _decoding.clear();
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_started) {
      player.removeListener(_sync);
      settings.removeListener(_sync);
    }
    _clear();
    _disposed = true;
    super.dispose();
  }
}
