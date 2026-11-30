import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../cloud/remote.dart';
import '../emby/emby.dart';
import '../ui/app_controller.dart';
import '../ui/connection_routes.dart';
import '../ui/dlna_view.dart';
import '../ui/widgets.dart';
import 'android_player.dart';
import 'desktop_player.dart';
import 'playback_controller.dart';
import 'playback_plan.dart';
import 'player_engine.dart';
import 'playback_remote.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.controller,
    required this.account,
    required this.item,
    this.queue = const [],
    this.autoplay = true,
    this.resume = true,
    this.originalOnly = false,
    this.bitrate,
    this.mediaSourceId,
    this.startPosition,
    this.engine,
  });

  final AppController controller;
  final EmbyAccount account;
  final EmbyItem item;
  final List<EmbyItem> queue;
  final bool autoplay;
  final bool resume;
  final bool originalOnly;
  final int? bitrate;
  final String? mediaSourceId;

  /// Starts here instead of the saved resume point, e.g. when another device
  /// hands playback over.
  final Duration? startPosition;
  final PlayerEngine? engine;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  late final PlaybackController _player;
  late final PlaybackRemote _remote;
  late final Widget _surface;
  final _shortcutsFocus = FocusNode();
  final _playFocus = FocusNode();
  Timer? _hideTimer;
  bool _controls = true;
  bool _expandedWindow = false;
  bool _dialogOpen = false;
  bool _switchingRoute = false;
  bool _enteringPictureInPicture = false;
  double? _scrub;

  bool get _desktop => Platform.isMacOS || Platform.isWindows;
  bool get _tv => Platform.isAndroid && appFlavor == 'tv';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final engine =
        widget.engine ??
        (Platform.isAndroid ? AndroidPlayer() : DesktopPlayer());
    _surface = engine.surface();
    _player = PlaybackController(
      api: widget.controller.api,
      store: widget.controller.store,
      account: widget.account,
      engine: engine,
      item: widget.item,
      queue: widget.queue,
      autoplay: widget.autoplay,
      originalOnly: widget.originalOnly,
      bitrate: widget.bitrate,
    );
    _remote = PlaybackRemote(_player, close: _closeFromRemote);
    RemotePlayback.instance.attach(_remote);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        _player.begin(
          resume: widget.resume,
          sourceId: widget.mediaSourceId,
          start: widget.startPosition,
        ),
      );
      if (_tv) _playFocus.requestFocus();
      _armHide();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        !_enteringPictureInPicture &&
        !_player.snapshot.inPictureInPicture &&
        _player.snapshot.state == EngineState.playing) {
      unawaited(_player.toggle());
    }
  }

  Future<void> _pictureInPicture() async {
    _enteringPictureInPicture = true;
    try {
      final entered = await _player.pictureInPicture();
      if (!entered && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('当前设备无法进入画中画。')));
      }
    } catch (error, stack) {
      final failure = recordFailure(
        error,
        stack,
        operation: '开启画中画',
        message: '无法开启画中画。',
      );
      if (mounted) showFailure(context, failure);
    } finally {
      _enteringPictureInPicture = false;
    }
  }

  void _armHide() {
    _hideTimer?.cancel();
    if (_dialogOpen) return;
    _hideTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted) return;
      if (_player.snapshot.state == EngineState.playing &&
          _scrub == null &&
          !_dialogOpen) {
        setState(() => _controls = false);
        _shortcutsFocus.requestFocus();
      } else {
        _armHide();
      }
    });
  }

  void _reveal({bool focus = false}) {
    if (!_controls) {
      setState(() => _controls = true);
      if (focus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _controls) _playFocus.requestFocus();
        });
      }
    }
    _armHide();
  }

  void _skip(int seconds) {
    _reveal();
    unawaited(_player.seek(_player.position + Duration(seconds: seconds)));
  }

  Future<void> _toggleWindow() async {
    if (!_desktop) return;
    final fullScreen = await windowManager.isFullScreen();
    if (!mounted) return;
    await windowManager.setFullScreen(!fullScreen);
    _expandedWindow = !fullScreen;
    if (mounted) setState(() {});
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (_expandedWindow) {
        unawaited(_toggleWindow());
      } else if (_controls &&
          _tv &&
          _player.snapshot.state == EngineState.playing) {
        setState(() => _controls = false);
        _shortcutsFocus.requestFocus();
      } else {
        unawaited(Navigator.of(context).maybePop());
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        (!_tv &&
            key == LogicalKeyboardKey.space &&
            identical(FocusManager.instance.primaryFocus, _shortcutsFocus))) {
      _reveal();
      unawaited(_player.toggle());
      return KeyEventResult.handled;
    }
    if (_desktop && key == LogicalKeyboardKey.keyF) {
      unawaited(_toggleWindow());
      return KeyEventResult.handled;
    }
    if ((!_controls || _desktop) &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight)) {
      _skip(key == LogicalKeyboardKey.arrowRight ? 10 : -10);
      return KeyEventResult.handled;
    }
    if (!_controls &&
        const [
          LogicalKeyboardKey.select,
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowDown,
        ].contains(key)) {
      _reveal(focus: true);
      return KeyEventResult.handled;
    }
    if (_controls) _armHide();
    return KeyEventResult.ignored;
  }

  Future<String?> _menu(
    String title,
    List<({String id, String label, bool selected})> items,
  ) async {
    _dialogOpen = true;
    _reveal();
    final result = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          for (final item in items)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, item.id),
              child: Row(
                children: [
                  Icon(
                    item.selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 18,
                  ),
                  const SizedBox(width: 12),
                  Flexible(child: Text(item.label)),
                ],
              ),
            ),
        ],
      ),
    );
    _dialogOpen = false;
    if (mounted) _armHide();
    return result;
  }

  Future<void> _tracks({required bool subtitle}) async {
    final tracks =
        (subtitle
                ? _player.snapshot.subtitleTracks
                : _player.snapshot.audioTracks)
            .where((track) => track.supported)
            .toList();
    final answer = await _menu(subtitle ? '字幕' : '音轨', [
      if (subtitle)
        (id: '', label: '关闭字幕', selected: !tracks.any((t) => t.selected)),
      for (final track in tracks)
        (id: track.id, label: track.label, selected: track.selected),
    ]);
    if (!mounted || answer == null) return;
    final track = tracks.where((track) => track.id == answer).firstOrNull;
    if (subtitle) {
      await _player.subtitle(track);
    } else if (track != null) {
      await _player.audio(track);
    }
  }

  Future<void> _speed() async {
    final answer = await _menu('播放速度', [
      for (final rate in [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
        (id: rate.toString(), label: '$rate×', selected: _player.rate == rate),
    ]);
    if (mounted && answer != null) await _player.setSpeed(double.parse(answer));
  }

  Future<void> _versions() async {
    final answer = await _menu('媒体版本', [
      for (final source in _player.sources)
        (
          id: source.id,
          label: source.name ?? source.container ?? source.id,
          selected: _player.plan?.source.id == source.id,
        ),
    ]);
    if (mounted && answer != null) await _player.changeVersion(answer);
  }

  Future<void> _chooseRoute() async {
    if (_dialogOpen || _switchingRoute) return;
    _dialogOpen = true;
    _reveal();
    try {
      final route = await showDialog<EmbyRoute>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('切换线路'),
          contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          children: [
            SizedBox(
              width: 420,
              child: ConnectionRoutes(
                api: widget.controller.api,
                store: widget.controller.store,
                account: _player.account,
                autofocus: true,
                onSelect: (route) => Navigator.pop(context, route),
              ),
            ),
          ],
        ),
      );
      if (!mounted || route == null) return;
      setState(() => _switchingRoute = true);
      await widget.controller.select(_player.account.withRoute(route));
      if (mounted) unawaited(_player.changeRoute(route));
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '切换播放线路');
      if (mounted) showFailure(context, failure);
    } finally {
      _dialogOpen = false;
      if (mounted) {
        if (_switchingRoute) setState(() => _switchingRoute = false);
        _armHide();
      }
    }
  }

  Future<void> _subtitleTiming() async {
    final answer = await _menu('字幕时间偏移', [
      for (final ms in [
        -3000,
        -2000,
        -1000,
        -500,
        -250,
        0,
        250,
        500,
        1000,
        2000,
        3000,
      ])
        (
          id: ms.toString(),
          label: ms == 0 ? '原始时间' : '${ms > 0 ? '延后' : '提前'} ${ms.abs()} 毫秒',
          selected: _player.subtitleOffset.inMilliseconds == ms,
        ),
    ]);
    if (mounted && answer != null) {
      await _player.setSubtitleOffset(
        Duration(milliseconds: int.parse(answer)),
      );
    }
  }

  void _info() {
    final state = _player.snapshot;
    final plan = _player.plan;
    _dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('播放信息'),
          content: Text(
            [
              if (plan != null) '方式  ${plan.mode.label}',
              if (plan?.source.container case final String format)
                '容器  $format',
              if (state.videoCodec case final String codec) '视频  $codec',
              if (state.audioCodec case final String codec) '音频  $codec',
              if (state.droppedFrames case final int frames) '丢帧  $frames',
              if (_player.firstFrameMilliseconds case final int ms)
                '首帧  $ms ms',
              if (plan?.reason case final String reason)
                if (RegExp(r'^[a-zA-Z0-9 _,]+$').hasMatch(reason))
                  '转码原因  $reason',
              '线路  ${connectionRouteLabel(_player.account.route)}',
            ].join('\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      ).whenComplete(() {
        _dialogOpen = false;
        if (mounted) _armHide();
      }),
    );
  }

  String _time(Duration value) {
    final hour = value.inHours;
    final minute = value.inMinutes.remainder(60).toString().padLeft(2, '0');
    final second = value.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hour > 0 ? '$hour:$minute:$second' : '$minute:$second';
  }

  void _commitSeek(double value) {
    setState(() => _scrub = null);
    unawaited(_player.seek(Duration(milliseconds: value.round())));
  }

  Widget _progress(double value, double limit, bool canSeek) {
    final slider = Slider(
      value: value,
      max: limit > 0 ? limit : 1,
      secondaryTrackValue: _player.snapshot.buffered.inMilliseconds
          .toDouble()
          .clamp(0, limit),
      onChanged: canSeek
          ? (position) {
              _armHide();
              setState(() => _scrub = position);
            }
          : null,
      onChangeEnd: canSeek ? _commitSeek : null,
    );
    if (!_tv || !canSeek) return slider;
    return Focus(
      onFocusChange: (focused) {
        if (mounted && !focused && _scrub != null) _commitSeek(_scrub!);
      },
      onKeyEvent: (_, event) {
        final key = event.logicalKey;
        if (key != LogicalKeyboardKey.arrowLeft &&
            key != LogicalKeyboardKey.arrowRight) {
          return KeyEventResult.ignored;
        }
        if (event is KeyUpEvent) {
          final position = _scrub;
          if (position != null) _commitSeek(position);
        } else if (event is KeyDownEvent || event is KeyRepeatEvent) {
          _armHide();
          final step = key == LogicalKeyboardKey.arrowRight ? 10000 : -10000;
          setState(() => _scrub = ((_scrub ?? value) + step).clamp(0, limit));
        }
        return KeyEventResult.handled;
      },
      child: Builder(
        builder: (context) => DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: Focus.of(context).hasFocus
                  ? Theme.of(context).colorScheme.primary
                  : Colors.transparent,
              width: 2,
            ),
          ),
          child: ExcludeFocus(child: slider),
        ),
      ),
    );
  }

  Widget _playerControls() {
    final playing = _player.snapshot.state == EngineState.playing;
    final max = _player.duration.inMilliseconds.toDouble();
    final current = (_scrub ?? _player.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final canSeek =
        max > 0 && (_player.snapshot.seekable || _player.plan?.hls == true);
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.fromLTRB(_tv ? 28 : 12, 56, _tv ? 28 : 12, 14),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Colors.black87],
            ),
          ),
          child: FocusTraversalGroup(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(_time(Duration(milliseconds: current.round()))),
                    Expanded(child: _progress(current, max, canSeek)),
                    Text(_time(_player.duration)),
                  ],
                ),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: _tv ? 12 : 4,
                  children: [
                    if (_player.hasPrevious)
                      IconButton(
                        tooltip: '上一集',
                        onPressed: () => _player.moveEpisode(-1),
                        icon: const Icon(Icons.skip_previous_rounded),
                      ),
                    IconButton(
                      tooltip: '后退 10 秒',
                      onPressed: canSeek ? () => _skip(-10) : null,
                      icon: const Icon(Icons.replay_10_rounded),
                    ),
                    IconButton.filled(
                      focusNode: _playFocus,
                      tooltip: playing ? '暂停' : '播放',
                      onPressed: _player.plan == null ? null : _player.toggle,
                      icon: Icon(
                        playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                    ),
                    IconButton(
                      tooltip: '快进 10 秒',
                      onPressed: canSeek ? () => _skip(10) : null,
                      icon: const Icon(Icons.forward_10_rounded),
                    ),
                    if (_player.hasNext)
                      IconButton(
                        tooltip: '下一集',
                        onPressed: () => _player.moveEpisode(1),
                        icon: const Icon(Icons.skip_next_rounded),
                      ),
                    IconButton(
                      tooltip: '音轨',
                      onPressed: _player.snapshot.audioTracks.isEmpty
                          ? null
                          : () => _tracks(subtitle: false),
                      icon: const Icon(Icons.audiotrack_rounded),
                    ),
                    IconButton(
                      tooltip: '字幕',
                      onPressed: _player.snapshot.subtitleTracks.isEmpty
                          ? null
                          : () => _tracks(subtitle: true),
                      icon: const Icon(Icons.subtitles_outlined),
                    ),
                    if (_player.supportsSubtitleDelay)
                      IconButton(
                        tooltip: '字幕时间偏移',
                        onPressed: _player.plan == null
                            ? null
                            : _subtitleTiming,
                        icon: const Icon(Icons.timelapse_rounded),
                      ),
                    TextButton(
                      onPressed: _player.plan == null ? null : _speed,
                      child: Text('${_player.rate}×'),
                    ),
                    if (_player.sources.length > 1)
                      IconButton(
                        tooltip: '媒体版本',
                        onPressed: _versions,
                        icon: const Icon(Icons.video_settings_outlined),
                      ),
                    if (_player.queue.length > 1)
                      IconButton(
                        tooltip: _player.autoNext ? '关闭自动连播' : '开启自动连播',
                        onPressed: _player.toggleAutoNext,
                        icon: Icon(
                          _player.autoNext
                              ? Icons.playlist_play
                              : Icons.playlist_remove,
                        ),
                      ),
                    if (_desktop)
                      IconButton(
                        tooltip: '切换全屏',
                        onPressed: _toggleWindow,
                        icon: Icon(
                          _expandedWindow
                              ? Icons.fullscreen_exit
                              : Icons.fullscreen,
                        ),
                      ),
                    if (_player.supportsPictureInPicture)
                      IconButton(
                        tooltip: '画中画',
                        onPressed: _player.plan == null
                            ? null
                            : _pictureInPicture,
                        icon: const Icon(Icons.picture_in_picture_alt_rounded),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData.dark(useMaterial3: true).copyWith(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff4fc7a9),
        brightness: Brightness.dark,
      ),
    ),
    child: Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        focusNode: _shortcutsFocus,
        autofocus: true,
        onKeyEvent: _keys,
        child: MouseRegion(
          onHover: (_) => _reveal(),
          child: ListenableBuilder(
            listenable: _player,
            builder: (context, child) {
              if (_player.snapshot.inPictureInPicture) {
                return Stack(fit: StackFit.expand, children: [child!]);
              }
              final failure = _player.error;
              final hideOnBack =
                  _tv &&
                  _controls &&
                  failure == null &&
                  _player.snapshot.state == EngineState.playing;
              return PopScope<void>(
                canPop: !hideOnBack && !_expandedWindow,
                onPopInvokedWithResult: (popped, _) {
                  if (popped) return;
                  if (_expandedWindow) {
                    unawaited(_toggleWindow());
                  } else if (hideOnBack) {
                    setState(() => _controls = false);
                    _shortcutsFocus.requestFocus();
                  }
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    child!,
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _reveal,
                    ),
                    if (_controls || failure != null)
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
                                    _player.item.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium,
                                  ),
                                ),
                                if (_player.plan case final PlaybackPlan plan)
                                  TextButton(
                                    onPressed: _info,
                                    child: Text(plan.mode.label),
                                  ),
                                if (!_tv)
                                  IconButton(
                                    tooltip: '投屏到 DLNA 设备',
                                    onPressed: _castToDlna,
                                    icon: const Icon(Icons.cast_rounded),
                                  ),
                                TextButton.icon(
                                  onPressed: _switchingRoute
                                      ? null
                                      : _chooseRoute,
                                  icon: const Icon(
                                    Icons.route_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('线路'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (failure != null)
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 480),
                          child: Card(
                            margin: const EdgeInsets.all(24),
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.error_outline_rounded,
                                    size: 36,
                                  ),
                                  const SizedBox(height: 16),
                                  Text(
                                    failure.message,
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 12),
                                  Wrap(
                                    spacing: 8,
                                    alignment: WrapAlignment.center,
                                    children: [
                                      FilledButton(
                                        autofocus: true,
                                        onPressed: _player.retry,
                                        child: const Text('重试'),
                                      ),
                                      FailureDetailsButton(failure: failure),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      )
                    else if (_player.loading ||
                        _player.snapshot.state == EngineState.buffering)
                      const Center(child: CircularProgressIndicator()),
                    if (_controls && failure == null) _playerControls(),
                    if (failure == null && !_player.loading)
                      if (_player.introEnd case final Duration introEnd)
                        Positioned(
                          right: 24,
                          bottom: _controls ? 150 : 32,
                          child: SafeArea(
                            child: FilledButton.tonalIcon(
                              onPressed: () => _player.seek(introEnd),
                              icon: const Icon(Icons.skip_next_rounded),
                              label: const Text('跳过片头'),
                            ),
                          ),
                        ),
                  ],
                ),
              );
            },
            child: _surface,
          ),
        ),
      ),
    ),
  );

  /// Hands the current title over to a DLNA renderer at the same position.
  Future<void> _castToDlna() async {
    _dialogOpen = true;
    _reveal();
    final device = await pickDlnaRenderer(context).whenComplete(() {
      _dialogOpen = false;
      if (mounted) _armHide();
    });
    if (device == null || !mounted) return;
    final navigator = Navigator.of(context);
    final item = _player.item;
    final queue = _player.queue;
    final account = _player.account;
    final position = _player.position;
    navigator.pop();
    await castToDlna(
      navigator.context,
      controller: widget.controller,
      account: account,
      item: item,
      queue: queue,
      device: device,
      start: position,
    );
  }

  Future<void> _closeFromRemote() async {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    final navigator = Navigator.of(context);
    navigator.popUntil((entry) => entry == route);
    if (mounted) navigator.pop();
  }

  @override
  void dispose() {
    RemotePlayback.instance.detach(_remote);
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _shortcutsFocus.dispose();
    _playFocus.dispose();
    if (_expandedWindow) unawaited(windowManager.setFullScreen(false));
    _player.dispose();
    super.dispose();
  }
}
