import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../emby/models.dart' show recordFailure;
import 'anime4k.dart';
import 'player_engine.dart';

/// The libmpv calls Anime4K makes.
abstract interface class Anime4kMpv {
  Future<void> command(List<String> arguments);
  Future<void> setProperty(String name, String value);
  Future<String> getProperty(String name);
}

class _NativeMpv implements Anime4kMpv {
  const _NativeMpv(this.player);

  final NativePlayer player;

  @override
  Future<void> command(List<String> arguments) => player.command(arguments);

  @override
  Future<void> setProperty(String name, String value) =>
      player.setProperty(name, value);

  @override
  Future<String> getProperty(String name) => player.getProperty(name);
}

/// The bundled Anime4K shaders as files libmpv can read. Each is copied out
/// of the app's assets once per app run, into a folder of its release.
class Anime4kShaderFiles {
  Anime4kShaderFiles({this.bundle, Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  /// The app's instance, shared by all players.
  static final shared = Anime4kShaderFiles();

  /// Where the shaders are read from; the app's assets if null.
  final AssetBundle? bundle;
  final Future<Directory> Function() _directory;
  final _files = <String, Future<String>>{};

  /// The paths of the shader files [names], in the same order.
  Future<List<String>> paths(List<String> names) =>
      Future.wait([for (final name in names) _path(name)]);

  Future<String> _path(String name) async {
    final copy = _files[name] ??= _copy(name);
    try {
      return await copy;
    } catch (_) {
      // A copy that failed is tried again next time.
      if (identical(_files[name], copy)) _files.remove(name);
      rethrow;
    }
  }

  Future<String> _copy(String name) async {
    final data = await (bundle ?? rootBundle).load('assets/anime4k/$name');
    final folder = Directory(
      p.join((await _directory()).path, 'anime4k-$anime4kVersion'),
    );
    await folder.create(recursive: true);
    final file = File(p.join(folder.path, name));
    if (!await file.exists() || await file.length() != data.lengthInBytes) {
      final part = File('${file.path}.part');
      await part.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      await part.rename(file.path);
    }
    return file.path;
  }
}

/// Keeps libmpv's user shaders, and on Android its decoder, in step with
/// the Anime4K preset a player wants.
class Anime4kShaderState {
  Anime4kShaderState({this.shaderHwdec, Anime4kShaderFiles? files})
    : _files = files ?? Anime4kShaderFiles.shared;

  /// The `hwdec` while shaders run, where the usual one may not run them;
  /// see [anime4kHwdec].
  final String? shaderHwdec;
  final Anime4kShaderFiles _files;

  /// The preset to run, or null for none.
  Anime4kPreset? wanted;
  Anime4kPreset? _applied;
  String? _normalHwdec;
  String? _hwdec;

  Future<void> _last = Future.value();

  /// The preset libmpv runs.
  Anime4kPreset? get applied => _applied;

  /// Brings [mpv] in line with [wanted], one call after another. When the
  /// shader files cannot be prepared, mpv keeps what it ran before and this
  /// throws.
  Future<void> sync(Anime4kMpv mpv) {
    final run = _last.then((_) => _sync(mpv));
    _last = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _sync(Anime4kMpv mpv) async {
    final preset = wanted;
    if (preset == _applied) return;
    final paths = preset == null
        ? const <String>[]
        : await _files.paths(preset.shaders);
    for (final command in glslShaderCommands(paths)) {
      await mpv.command(command);
    }
    if (shaderHwdec case final String shaderHwdec) {
      final normal = _normalHwdec ??= await mpv.getProperty('hwdec');
      final hwdec = anime4kHwdec(
        normal,
        on: preset != null,
        shaderHwdec: shaderHwdec,
      );
      if (hwdec != (_hwdec ?? normal)) {
        await mpv.setProperty('hwdec', hwdec);
      }
      _hwdec = hwdec;
    }
    _applied = preset;
  }
}

/// Anime4K in one media_kit player: the shaders, and the size libmpv draws
/// the video at. media_kit draws at the video's own size and lets Flutter
/// scale the picture, which would keep Anime4K's upscaling passes from
/// running; while a preset runs, libmpv draws at the size the video is
/// shown at instead.
class Anime4kRenderer {
  Anime4kRenderer(
    this._player,
    this._controller,
    this._fit, {
    String? shaderHwdec,
    Anime4kShaderFiles? files,
  }) : shaders = Anime4kShaderState(shaderHwdec: shaderHwdec, files: files) {
    _controller.rect.addListener(_schedule);
    _fit.addListener(_schedule);
    _params = _player.stream.videoParams.listen((_) => _schedule());
  }

  final Player _player;
  final VideoController _controller;
  final ValueListenable<VideoFit> _fit;
  final Anime4kShaderState shaders;
  late final StreamSubscription<VideoParams> _params;
  Size? _viewport;
  Size? _enlarged;
  Timer? _resize;
  bool _failed = false;
  bool _disposed = false;

  set wanted(Anime4kPreset? preset) {
    shaders.wanted = preset;
    _schedule();
  }

  /// Brings libmpv in line with the wanted preset. Throws when the shaders
  /// cannot be prepared, unless [quiet], which only records the failure.
  Future<void> apply({bool quiet = false}) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await shaders.sync(_NativeMpv(platform));
    } catch (error, stack) {
      shaders.wanted = shaders.applied;
      _schedule();
      if (!quiet) rethrow;
      recordFailure(error, stack, operation: '开启 Anime4K 超分');
    }
  }

  /// [child], reporting the size it is shown at.
  Widget viewport(Widget child) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.hasBoundedWidth && constraints.hasBoundedHeight) {
        final size =
            constraints.biggest * MediaQuery.devicePixelRatioOf(context);
        if (size != _viewport) {
          _viewport = size;
          _schedule();
        }
      }
      return child;
    },
  );

  void _schedule() {
    if (_disposed || (shaders.wanted == null && _enlarged == null)) return;
    // Waits for window resizes and rotations to settle: on Android, each
    // new size recreates the video surface.
    _resize?.cancel();
    _resize = Timer(
      const Duration(milliseconds: 400),
      () => unawaited(_applySize()),
    );
  }

  Future<void> _applySize() async {
    final video = _videoSize(_player.state.videoParams);
    final viewport = _viewport;
    if (_disposed || video == null) return;
    final wanted = shaders.wanted == null || viewport == null
        ? null
        : anime4kOutputSize(video: video, viewport: viewport, fit: _fit.value);
    // Once shaders stop, the video's own size, as media_kit sets it.
    final size = wanted ?? (_enlarged == null ? null : video);
    _enlarged = wanted;
    final rect = _controller.rect.value;
    if (size == null ||
        (rect != null &&
            rect.width == size.width &&
            rect.height == size.height)) {
      return;
    }
    try {
      await _resizeOutput(await _player.handle, size);
    } catch (error, stack) {
      if (_failed) return;
      _failed = true;
      recordFailure(error, stack, operation: '调整 Anime4K 画面尺寸');
    }
  }

  void dispose() {
    _disposed = true;
    _resize?.cancel();
    _controller.rect.removeListener(_schedule);
    _fit.removeListener(_schedule);
    unawaited(_params.cancel());
  }
}

/// The video's display size, turned like media_kit turns it.
Size? _videoSize(VideoParams params) {
  final width = params.dw ?? 0, height = params.dh ?? 0;
  if (width <= 0 || height <= 0) return null;
  final turned = params.rotate == 90 || params.rotate == 270;
  return turned
      ? Size(height.toDouble(), width.toDouble())
      : Size(width.toDouble(), height.toDouble());
}

/// media_kit_video's own channel. Its public `setSize` is not available on
/// Android and skips sizes it has set before, even after media_kit reset
/// them for a new video, so the output is sized the way media_kit does it
/// itself.
const _mediaKitVideo = MethodChannel('com.alexmercerind/media_kit_video');

Future<void> _resizeOutput(int handle, Size size) =>
    _mediaKitVideo.invokeMethod<void>(
      Platform.isAndroid
          ? 'VideoOutputManager.SetSurfaceSize'
          : 'VideoOutputManager.SetSize',
      {
        'handle': '$handle',
        'width': '${size.width.round()}',
        'height': '${size.height.round()}',
      },
    );

/// The most pixels libmpv draws Anime4K at: 4K.
const _maxPixels = 3840 * 2160;
const _maxSide = 4096;

/// The size, in physical pixels, for libmpv to draw a [video] at while
/// Anime4K runs, so that its upscaling passes run: about the size the video
/// is shown at in [viewport] with [fit], keeping the video's shape, and at
/// most 4K. Null when the video is shown at less than 1.2 times its own
/// size, where Anime4K does not upscale and libmpv keeps the video's size.
Size? anime4kOutputSize({
  required Size video,
  required Size viewport,
  required VideoFit fit,
}) {
  if (video.isEmpty || viewport.isEmpty) return null;
  final Size shown;
  if (fit == VideoFit.fill) {
    shown = viewport;
  } else if (fit == VideoFit.cover) {
    shown =
        video *
        math.max(viewport.width / video.width, viewport.height / video.height);
  } else {
    // The whole picture fits the viewport, in the forced shape if any.
    final shape = fit.aspectRatio ?? video.aspectRatio;
    shown = viewport.aspectRatio > shape
        ? Size(viewport.height * shape, viewport.height)
        : Size(viewport.width, viewport.width / shape);
  }
  final scale = [
    math.max(shown.width / video.width, shown.height / video.height),
    math.sqrt(_maxPixels / (video.width * video.height)),
    _maxSide / math.max(video.width, video.height),
  ].reduce(math.min);
  if (scale < 1.2) return null;
  return Size(
    (video.width * scale).roundToDouble(),
    (video.height * scale).roundToDouble(),
  );
}
