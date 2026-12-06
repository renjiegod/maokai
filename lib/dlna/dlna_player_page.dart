import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import '../playback/android_player.dart';
import '../playback/desktop_player.dart';
import '../playback/playback_controls.dart';
import '../playback/player_engine.dart';
import '../playback/player_extras.dart';
import '../playback/subtitle_rendering.dart';
import '../subtitles/subtitle_style.dart';
import 'renderer_service.dart';

/// Plays what a DLNA controller (a phone app, another player) cast here.
class DlnaPlayerPage extends StatefulWidget {
  const DlnaPlayerPage({
    super.key,
    required this.media,
    this.television = false,
    this.engine,
    this.subtitleStyle,
  });

  final DlnaMedia media;
  final bool television;
  final PlayerEngine? engine;

  /// How subtitles in the cast video look; the app's style if null.
  final SubtitleStyleStore? subtitleStyle;

  @override
  State<DlnaPlayerPage> createState() => _DlnaPlayerPageState();
}

class _DlnaPlayerPageState extends State<DlnaPlayerPage>
    implements DlnaPlaybackTarget {
  late final PlayerEngine _engine;
  late final SubtitleStyleBinding _subtitleStyle;
  late final Widget _surface;
  late final StreamSubscription<PlayerSnapshot> _subscription;
  final _focus = FocusNode();
  final _playFocus = FocusNode();
  late DlnaMedia _media;
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  int _generation = 0;
  String? _error;
  bool _controls = true;
  bool _closing = false;
  double? _scrub;
  late final _hideTimer = PlaybackControlsTimer(_hideControls);
  Timer? _startup;

  DlnaRendererService get _service => DlnaRendererService.instance;
  bool get _desktop => Platform.isMacOS || Platform.isWindows;

  @override
  void initState() {
    super.initState();
    _media = widget.media;
    _engine =
        widget.engine ??
        (Platform.isAndroid ? AndroidPlayer() : DesktopPlayer());
    _surface = _engine.surface();
    _subtitleStyle = SubtitleStyleBinding(
      _engine,
      widget.subtitleStyle ?? PlayerExtras.shared.subtitleStyle,
    );
    _subscription = _engine.snapshots.listen(_onSnapshot);
    _service.attach(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(load(_media));
      if (widget.television) _playFocus.requestFocus();
    });
  }

  Duration get _duration {
    final reported = _snapshot.duration;
    if (reported > Duration.zero) return reported;
    return _media.item?.duration ?? Duration.zero;
  }

  void _onSnapshot(PlayerSnapshot next) {
    if (next.generation != _generation || !mounted) return;
    final before = _snapshot.state;
    setState(() => _snapshot = next);
    if (next.firstFrame || next.state == EngineState.playing) {
      _startup?.cancel();
    }
    switch (next.state) {
      case EngineState.error:
        _startup?.cancel();
        _fail(_message(next.errorCode));
      case EngineState.ended:
        _service.report(DlnaTransport.stopped, next.position, _duration);
        if (before != EngineState.ended) {
          // Leave the finished title like a TV does; controllers may send more.
          Timer(const Duration(seconds: 2), () {
            if (mounted && _snapshot.state == EngineState.ended) {
              unawaited(_close());
            }
          });
        }
      case EngineState.playing:
        _service.report(DlnaTransport.playing, next.position, _duration);
      case EngineState.paused:
        _service.report(DlnaTransport.paused, next.position, _duration);
        if (before != EngineState.paused) _reveal();
      case EngineState.buffering || EngineState.idle:
        _service.report(DlnaTransport.transitioning, next.position, _duration);
    }
    _updateHideTimer();
  }

  String _message(String? code) => switch (code) {
    'http_401' || 'http_403' || 'external_resource_auth' => '视频地址需要授权，无法播放。',
    'http_404' => '视频地址已失效。',
    'network' || 'network_timeout' => '无法读取视频。请确认投屏设备和本机在同一网络。',
    'unsupported_format' || 'decode' => '这台设备无法解码该视频。',
    'tls' => '视频地址的 HTTPS 证书无效。',
    _ => '播放失败。',
  };

  void _fail(String message) {
    if (!mounted) return;
    DiagnosticLog.shared.record(
      operation: 'DLNA 接收播放',
      code: _snapshot.errorCode ?? 'playback',
      message: message,
      statusCode: _snapshot.errorStatus,
      context: {'host': _media.uri.host, 'hls': _media.hls},
    );
    setState(() {
      _error = message;
      _controls = true;
    });
    _updateHideTimer();
    _service.report(DlnaTransport.stopped, Duration.zero, _duration);
  }

  @override
  Future<void> load(DlnaMedia media) async {
    if (!mounted) return;
    final generation = ++_generation;
    setState(() {
      _media = media;
      _error = null;
      _snapshot = PlayerSnapshot(
        generation: generation,
        state: EngineState.buffering,
      );
      _controls = true;
      _scrub = null;
    });
    _updateHideTimer();
    _startup?.cancel();
    _startup = Timer(const Duration(seconds: 45), () {
      if (mounted &&
          generation == _generation &&
          !_snapshot.firstFrame &&
          _snapshot.state != EngineState.playing) {
        _fail('等待视频开始播放超时。');
      }
    });
    final origin = Uri(
      scheme: media.uri.scheme,
      host: media.uri.host,
      port: media.uri.hasPort ? media.uri.port : null,
    );
    try {
      await _engine.open(
        PlayerOpen(
          generation: generation,
          diagnosticId: DiagnosticLog.newId(),
          url: media.uri,
          route: EmbyRoute(baseUri: origin),
          headers: const {},
          position: Duration.zero,
          subtitles: const [],
          hls: media.hls,
          relay: false,
        ),
      );
      await _engine.volume(_service.muted ? 0 : _service.volume / 100);
    } catch (error) {
      if (generation == _generation) _fail('无法打开视频：$error');
    }
  }

  @override
  Future<void> play() async {
    if (_error != null || _snapshot.state == EngineState.ended) {
      await load(_media);
      return;
    }
    await _engine.play();
  }

  @override
  Future<void> pause() => _engine.pause();

  @override
  Future<void> seek(Duration position) async {
    await _engine.seek(position);
  }

  @override
  Future<void> setVolume(double value) => _engine.volume(value);

  @override
  Future<void> stop() => _close();

  Future<void> _close() async {
    if (_closing || !mounted) return;
    _closing = true;
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    if (route != null) {
      navigator.popUntil((entry) => entry == route);
      if (mounted) navigator.pop();
    }
  }

  bool get _canAutoHide =>
      _snapshot.state == EngineState.playing &&
      _scrub == null &&
      _error == null;

  void _updateHideTimer({bool restart = false}) =>
      _hideTimer.update(enabled: _controls && _canAutoHide, restart: restart);

  void _recordActivity() => _updateHideTimer(restart: true);

  void _hideControls() {
    setState(() => _controls = false);
    _focus.requestFocus();
  }

  void _reveal() {
    if (!_controls) {
      setState(() => _controls = true);
      if (widget.television) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _controls) _playFocus.requestFocus();
        });
      }
    }
    _recordActivity();
  }

  Future<void> _toggle() async {
    _reveal();
    if (_snapshot.state == EngineState.playing) {
      await _engine.pause();
    } else {
      await play();
    }
  }

  void _skip(int seconds) {
    _reveal();
    final target = _snapshot.position + Duration(seconds: seconds);
    unawaited(_engine.seek(target < Duration.zero ? Duration.zero : target));
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        (key == LogicalKeyboardKey.space && !widget.television)) {
      unawaited(_toggle());
      return KeyEventResult.handled;
    }
    if (!_controls || _desktop) {
      if (key == LogicalKeyboardKey.arrowLeft) {
        _skip(-10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        _skip(10);
        return KeyEventResult.handled;
      }
    }
    if (!_controls &&
        const [
          LogicalKeyboardKey.select,
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowDown,
        ].contains(key)) {
      _reveal();
      return KeyEventResult.handled;
    }
    if (_controls) _recordActivity();
    return KeyEventResult.ignored;
  }

  String _time(Duration value) {
    final hour = value.inHours;
    final minute = value.inMinutes.remainder(60).toString().padLeft(2, '0');
    final second = value.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hour > 0 ? '$hour:$minute:$second' : '$minute:$second';
  }

  void _previewSeek(double value) {
    setState(() => _scrub = value);
    _updateHideTimer();
  }

  Widget _controlsBar() {
    final max = _duration.inMilliseconds.toDouble();
    final value = (_scrub ?? _snapshot.position.inMilliseconds.toDouble())
        .clamp(0.0, max > 0 ? max : 0.0);
    final playing = _snapshot.state == EngineState.playing;
    final canSeek = max > 0 && _snapshot.seekable;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(
          widget.television ? 28 : 12,
          48,
          widget.television ? 28 : 12,
          14,
        ),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Colors.black87],
          ),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(_time(Duration(milliseconds: value.round()))),
                  Expanded(
                    child: ExcludeFocus(
                      excluding: widget.television,
                      child: Slider(
                        value: value,
                        max: max > 0 ? max : 1,
                        onChangeStart: canSeek ? _previewSeek : null,
                        onChanged: canSeek ? _previewSeek : null,
                        onChangeEnd: canSeek
                            ? (next) {
                                setState(() => _scrub = null);
                                _recordActivity();
                                unawaited(
                                  _engine.seek(
                                    Duration(milliseconds: next.round()),
                                  ),
                                );
                              }
                            : null,
                      ),
                    ),
                  ),
                  Text(_time(_duration)),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: '后退 10 秒',
                    onPressed: canSeek ? () => _skip(-10) : null,
                    icon: const Icon(Icons.replay_10_rounded),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    focusNode: _playFocus,
                    autofocus: widget.television,
                    tooltip: playing ? '暂停' : '播放',
                    onPressed: () => unawaited(_toggle()),
                    icon: Icon(
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: '快进 10 秒',
                    onPressed: canSeek ? () => _skip(10) : null,
                    icon: const Icon(Icons.forward_10_rounded),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    final loading =
        error == null &&
        (_snapshot.state == EngineState.buffering ||
            _snapshot.state == EngineState.idle);
    return Theme(
      data: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xff4fc7a9),
          brightness: Brightness.dark,
        ),
      ),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _keys,
          child: Listener(
            onPointerHover: (_) => _reveal(),
            onPointerDown: (_) => _reveal(),
            onPointerMove: (_) => _recordActivity(),
            onPointerUp: (_) => _recordActivity(),
            onPointerSignal: (_) => _reveal(),
            child: Stack(
              fit: StackFit.expand,
              children: [
                _surface,
                if (_media.audioOnly)
                  const Center(
                    child: Icon(
                      Icons.music_note_rounded,
                      size: 96,
                      color: Colors.white24,
                    ),
                  ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _reveal,
                ),
                if (_controls || error != null)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Container(
                        color: Colors.black54,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              tooltip: '返回',
                              onPressed: () => Navigator.of(context).pop(),
                              icon: const Icon(Icons.arrow_back_rounded),
                            ),
                            Expanded(
                              child: Text(
                                _media.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 8),
                              child: Chip(
                                avatar: Icon(Icons.cast_connected_rounded),
                                label: Text('DLNA 投屏'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (error != null)
                  Center(
                    child: Card(
                      margin: const EdgeInsets.all(24),
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.error_outline_rounded, size: 36),
                            const SizedBox(height: 16),
                            Text(error, textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              children: [
                                FilledButton(
                                  autofocus: true,
                                  onPressed: () => unawaited(load(_media)),
                                  child: const Text('重试'),
                                ),
                                OutlinedButton(
                                  onPressed: () => Navigator.of(context).pop(),
                                  child: const Text('关闭'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else if (loading)
                  const Center(child: CircularProgressIndicator()),
                if (_controls && error == null) _controlsBar(),
                if (_desktop && !_controls && _canAutoHide)
                  hiddenPlaybackCursor,
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _hideTimer.cancel();
    _startup?.cancel();
    _service.detach(this);
    _subtitleStyle.dispose();
    unawaited(_subscription.cancel());
    unawaited(_engine.dispose());
    _focus.dispose();
    _playFocus.dispose();
    super.dispose();
  }
}
