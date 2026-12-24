import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../audio/online_audio_panel.dart';
import '../cloud/remote.dart';
import '../danmaku/danmaku_overlay.dart';
import '../danmaku/danmaku_panel.dart';
import '../danmaku/danmaku_session.dart';
import '../dlna/dlna_receiver_session.dart';
import '../emby/emby.dart';
import '../emby/uhd_account.dart';
import '../emby/uhd_usage.dart';
import '../ui/uhd_usage_view.dart';
import '../subtitles/online_subtitle_panel.dart';
import '../subtitles/online_subtitle_session.dart';
import '../subtitles/subtitle_style_panel.dart';
import '../ui/app_controller.dart';
import '../ui/connection_routes.dart';
import '../ui/cloud_view.dart' show choosePlaybackDevice;
import '../ui/media_info.dart';
import '../ui/widgets.dart';
import 'anime4k_view.dart';
import 'decoder_recovery.dart';
import 'direct_media.dart';
import 'engine_factory.dart';
import 'external_player.dart';
import 'playback_controller.dart';
import 'playback_controls.dart';
import 'playback_plan.dart';
import 'player_engine.dart';
import 'player_extras.dart';
import 'player_panels.dart';
import 'playback_remote.dart';
import 'screen_brightness.dart';
import 'seek_preview.dart';
import 'seek_thumbnails.dart';
import 'sleep_timer.dart';
import 'subtitle_rendering.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.controller,
    required this.account,
    required this.item,
    this.queue = const [],
    this.autoplay = true,
    this.autoRoute = true,
    this.nextDismissed = false,
    this.openAudio = false,
    this.resume = true,
    this.originalOnly = false,
    this.bitrate,
    this.mediaSourceId,
    this.startPosition,
    this.engine,
    this.direct,
    this.extras,
    this.kernel,
    this.exoMode = ExoMode.automatic,
    this.softwareDecode = false,
    this.automaticDecoding = true,
    this.engines,
    this.television,
    this.dlna,
  });

  final AppController controller;
  final EmbyAccount account;
  final EmbyItem item;
  final List<EmbyItem> queue;
  final bool autoplay;
  final bool autoRoute;

  /// Carries a cancelled countdown through a switch of playback kernel.
  final bool nextDismissed;
  final bool openAudio;
  final bool resume;
  final bool originalOnly;
  final int? bitrate;
  final String? mediaSourceId;

  /// Starts here instead of the saved resume point, e.g. when another device
  /// hands playback over.
  final Duration? startPosition;
  final PlayerEngine? engine;

  /// Plays downloaded or network-storage titles without the Emby server.
  final DirectPlayback? direct;

  /// Danmaku and online subtitle services; the app's shared ones if null.
  final PlayerExtras? extras;

  /// The Android kernel for this title; null uses the saved default.
  final PlayerKernel? kernel;
  final ExoMode exoMode;

  /// Retry this specific title with its original stream and software decoder.
  final bool softwareDecode;
  final bool automaticDecoding;

  /// Creates the engine when [engine] is null; defaults to this platform's.
  final PlayerEngines? engines;

  /// Overrides TV focus/layout mode; defaults to Android TV flavor.
  final bool? television;

  /// Bridges a DLNA receiver session across playback and kernel switches.
  final DlnaReceiverSession? dlna;

  /// Continues the title of [player] with [kernel] from its current position,
  /// keeping the queue and the playback options.
  PlayerPage handOff(
    PlaybackController player,
    PlayerKernel kernel, {
    bool openAudio = false,
    bool softwareDecode = false,
    ExoMode exoMode = ExoMode.automatic,
  }) => PlayerPage(
    controller: controller,
    account: player.account,
    item: player.item,
    queue: player.queue,
    autoplay: player.autoNext,
    autoRoute: player.autoRoute,
    nextDismissed: player.nextDismissed,
    openAudio: openAudio,
    resume: resume,
    originalOnly: originalOnly,
    bitrate: bitrate,
    mediaSourceId:
        player.currentSourceId ??
        (player.item.id == item.id ? mediaSourceId : null),
    startPosition: player.position,
    direct: direct,
    extras: extras,
    kernel: kernel,
    exoMode: exoMode,
    softwareDecode: softwareDecode,
    automaticDecoding: automaticDecoding,
    engines: engines,
    television: television,
    dlna: dlna,
  );

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  late final PlaybackController _player;
  late final DanmakuSession _danmaku;
  late final OnlineSubtitleSession _online;
  late final SeekThumbnails _thumbnails;
  late SubtitleStyleBinding _subtitleStyle;
  late Anime4kSession _anime4k;
  PlaybackRemote? _remote;
  late Widget _surface;
  final _shortcutsFocus = FocusNode();
  final _playFocus = FocusNode();
  final _softwareRetryFocus = FocusNode();
  final _seekFocus = FocusNode();

  /// Seeks once the remote's keys rest while a thumbnail shows the target.
  Timer? _seekCommit;
  final _brightness = ScreenBrightness();
  late final _hideTimer = PlaybackControlsTimer(_hideControls);
  EngineState _lastEngineState = EngineState.idle;
  bool _controls = true;
  double? _lastAudibleVolume;
  bool _fullscreen = false;
  bool _changingFullscreen = false;
  bool _dialogOpen = false;
  final _external = ExternalPlayer();
  bool _launchingExternal = false;
  bool get _canOpenExternal =>
      _engines.android && (_player.externalSourceId?.isNotEmpty ?? false);
  bool _switchingRoute = false;
  bool _enteringPictureInPicture = false;
  bool _handingOff = false;
  bool _closingFromRemote = false;
  bool _softwareRetryOffered = false;
  late final _engines = widget.engines ?? PlayerEngines.platform;
  late final _preferredKernel = _engines.kernelFor(
    widget.kernel,
    widget.controller.playerKernel,
  );
  PlayerKernel? get _kernel => switch (_player.recoveryMode) {
    DecoderRecoveryMode.compatible ||
    DecoderRecoveryMode.software => PlayerKernel.mpv,
    DecoderRecoveryMode.transcode => PlayerKernel.exoplayer,
    null => _preferredKernel,
  };
  bool get _automaticDecoding =>
      _engines.android &&
      widget.automaticDecoding &&
      widget.kernel == null &&
      widget.engine == null &&
      widget.direct == null;

  double? _scrub;
  PlayerPanel? _panel;
  late bool _startAudio = widget.openAudio;

  static const _speeds = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0];

  bool get _desktop => Platform.isMacOS || Platform.isWindows;
  bool get _tv =>
      widget.television ?? (Platform.isAndroid && appFlavor == 'tv');

  bool get _hasEmbySession => _player.account.token.isNotEmpty;

  /// Phone-only features also use the Android brightness and fullscreen APIs.
  bool get _androidPhone => Platform.isAndroid && !_tv;
  bool get _videoGestures => _androidPhone || (Platform.isMacOS && !_tv);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_tv) {
      // Free browsing artwork textures and trim raw poster bytes before
      // ExoPlayer or libmpv allocates video decoder buffers on 32-bit TVs.
      PaintingBinding.instance.imageCache.clear();
      widget.controller.api.trimImageCache(keepFraction: 0.25);
    }
    final softwareDecode =
        _preferredKernel == PlayerKernel.mpv && widget.softwareDecode;
    final engine =
        widget.engine ??
        _engines.create(
          _preferredKernel,
          exoMode: widget.exoMode,
          decoding: softwareDecode
              ? MpvDecoding.software
              : MpvDecoding.automatic,
        );
    _surface = engine.surface();
    _player = PlaybackController(
      api: widget.controller.api,
      store: widget.controller.store,
      account: widget.account,
      engine: engine,
      item: widget.item,
      queue: widget.queue,
      autoplay: widget.autoplay,
      autoRoute: widget.autoRoute,
      uhdRoutes: widget.controller.uhdRoutes,
      checkUhdBudget: _checkBudget,
      nextDismissed: widget.nextDismissed,
      originalOnly: widget.originalOnly,
      bitrate: widget.bitrate,
      direct: widget.direct,
      originalRetryItemId: widget.softwareDecode ? widget.item.id : null,
      originalRetryCode: widget.exoMode == ExoMode.ffmpeg
          ? 'ffmpeg_audio_retry'
          : 'mpv_software_decode',
      decoderMemory: _automaticDecoding
          ? widget.controller.decoderMemory
          : null,
      createDecoder: _automaticDecoding ? _createDecoder : null,
      onDecoderChanged: _automaticDecoding ? _decoderChanged : null,
    )..addListener(_onPlayerChanged);
    final extras = widget.extras ?? PlayerExtras.shared;
    _danmaku = DanmakuSession(
      player: _player,
      store: extras.danmaku,
      web: extras.web,
    )..start();
    _online = OnlineSubtitleSession(player: _player, extras: extras)..start();
    _thumbnails = SeekThumbnails(player: _player)..start();
    _subtitleStyle = SubtitleStyleBinding(engine, extras.subtitleStyle);
    _anime4k = Anime4kSession(engine: engine, store: extras.anime4k);
    unawaited(_anime4k.start());
    if (widget.dlna case final DlnaReceiverSession dlna) {
      dlna.attachPlayer(_player, close: _closeFromRemote);
    } else {
      _remote = PlaybackRemote(
        _player,
        close: _closeFromRemote,
        danmaku: _danmaku,
        onToggleControls: () {
          if (!mounted) return;
          if (_controls) {
            _hideControls();
          } else {
            _reveal(focus: _tv);
          }
        },
        kernelLabel: () => switch (_kernel) {
          PlayerKernel.exoplayer => 'ExoPlayer',
          PlayerKernel.mpv => 'mpv',
          null => null,
        },
        canSwitchKernel: _engines.android,
        onSwitchKernel: (kernel) {
          if (mounted && _kernel != kernel) _switchKernel(kernel);
        },
        qualityLabelOf: () {
          final plan = _player.plan;
          return plan == null ? null : _playbackInfoBadge(plan);
        },
      );
      RemotePlayback.instance.attach(_remote!);
    }
    if (_androidPhone) _brightness.start();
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
    });
  }

  Future<bool> _checkBudget(
    EmbyAccount account,
    UhdEstimate estimate,
    UhdQuota quota,
    bool Function() current,
  ) async {
    if (!mounted || !current()) return false;
    final proceed = await checkUhdUsage(
      context,
      widget.controller,
      account,
      estimate,
      current: current,
      preloaded: quota,
    );
    if (!proceed &&
        mounted &&
        current() &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
    return proceed;
  }

  PlayerEngine _createDecoder(DecoderRecoveryMode? mode) => switch (mode) {
    DecoderRecoveryMode.compatible => _engines.create(
      PlayerKernel.mpv,
      decoding: MpvDecoding.compatible,
    ),
    DecoderRecoveryMode.software => _engines.create(
      PlayerKernel.mpv,
      decoding: MpvDecoding.software,
    ),
    DecoderRecoveryMode.transcode => _engines.create(PlayerKernel.exoplayer),
    null => _engines.create(_preferredKernel),
  };

  void _decoderChanged(PlayerEngine engine) {
    if (!mounted) return;
    final subtitleStore = _subtitleStyle.store;
    final animeStore = _anime4k.store;
    _subtitleStyle.dispose();
    _anime4k.dispose();
    setState(() {
      _surface = KeyedSubtree(key: ObjectKey(engine), child: engine.surface());
      _subtitleStyle = SubtitleStyleBinding(engine, subtitleStore);
      _anime4k = Anime4kSession(engine: engine, store: animeStore);
    });
    unawaited(_anime4k.start());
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

  bool get _canAutoHide =>
      _player.snapshot.state == EngineState.playing &&
      !_player.snapshot.inPictureInPicture &&
      !_player.loading &&
      _player.error == null &&
      _scrub == null &&
      _panel == null &&
      !_dialogOpen;

  void _updateHideTimer({bool restart = false}) =>
      _hideTimer.update(enabled: _controls && _canAutoHide, restart: restart);

  void _recordActivity() => _updateHideTimer(restart: true);

  void _onPlayerChanged() {
    if (_player.volume > 0) _lastAudibleVolume = _player.volume;
    if (_startAudio &&
        !_player.loading &&
        _player.snapshot.firstFrame &&
        _player.error == null) {
      _startAudio = false;
      _openPanel(PlayerPanel.onlineAudio);
    }
    final failure = _player.error;
    final softwareRetryOffered =
        failure != null &&
        (_player.canTrySoftware ||
            _engines.canRetryMpvSoftware(_kernel, failure) ||
            _engines.canRetryMpvSoftware(
              _kernel,
              _player.originalMediaFailure,
            ));
    if (softwareRetryOffered && !_softwareRetryOffered) {
      _softwareRetryFocus.requestFocus();
    }
    _softwareRetryOffered = softwareRetryOffered;
    final state = _player.snapshot.state;
    final paused = state == EngineState.paused && _lastEngineState != state;
    _lastEngineState = state;
    if (paused && !_controls && _panel == null) {
      _reveal(focus: _tv);
    } else {
      _updateHideTimer();
    }
  }

  void _hideControls() {
    setState(() => _controls = false);
    _hideTimer.cancel();
    _shortcutsFocus.requestFocus();
  }

  /// Shows the controls; with [focus], puts the remote on play/pause.
  void _reveal({bool focus = false}) {
    if (_panel != null) return;
    if (!_controls) setState(() => _controls = true);
    if (focus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controls) _playFocus.requestFocus();
      });
    }
    _recordActivity();
  }

  void _skip(int seconds) {
    _reveal();
    unawaited(_player.seek(_player.position + Duration(seconds: seconds)));
  }

  void _openPanel(PlayerPanel panel) {
    _hideTimer.cancel();
    setState(() {
      _panel = panel;
      _controls = false;
    });
  }

  void _closePanel() {
    if (_panel == null) return;
    setState(() => _panel = null);
    _reveal(focus: _tv);
    if (!_tv) _shortcutsFocus.requestFocus();
  }

  void _toggleControls() {
    if (_controls) {
      _hideControls();
    } else {
      _reveal();
    }
  }

  Future<bool> _setAndroidFullscreen(bool enabled) async {
    try {
      await const MethodChannel('maokai/player')
          .invokeMethod<void>('setFullscreen', enabled);
      return true;
    } catch (error, stack) {
      final failure = recordFailure(
        error,
        stack,
        operation: '切换全屏',
        message: '无法切换全屏。',
      );
      if (mounted) showFailure(context, failure);
      return false;
    }
  }

  Future<void> _toggleFullscreen() async {
    if (_androidPhone) {
      if (_changingFullscreen) return;
      _changingFullscreen = true;
      final enabled = !_fullscreen;
      try {
        if (await _setAndroidFullscreen(enabled) && mounted) {
          setState(() => _fullscreen = enabled);
          _reveal();
        }
      } finally {
        _changingFullscreen = false;
      }
      return;
    }
    if (!_desktop) return;
    final fullScreen = await windowManager.isFullScreen();
    if (!mounted) return;
    await windowManager.setFullScreen(!fullScreen);
    _fullscreen = !fullScreen;
    if (mounted) setState(() {});
  }

  /// The next-episode card, while it shows.
  ({EmbyItem item, int? secondsLeft})? get _shownNext =>
      _player.error == null && !_player.loading ? _player.nextPrompt : null;

  /// What Back undoes before it leaves the player, one step per press:
  /// closes a panel, drops a previewed seek, dismisses the next-episode
  /// card on TV, where it cannot be clicked, leaves full screen, then hides
  /// the TV controls. Null when Back leaves.
  VoidCallback? get _backStep {
    if (_panel != null) return _closePanel;
    if (_tv && _scrub != null) {
      return () {
        // The controls stay, so the remote can pick another point.
        _seekCommit?.cancel();
        setState(() => _scrub = null);
        _updateHideTimer();
      };
    }
    if (_tv && _shownNext != null) return _player.dismissNext;
    if (_fullscreen) return () => unawaited(_toggleFullscreen());
    if (_tv &&
        _controls &&
        _player.error == null &&
        _player.snapshot.state == EngineState.playing) {
      return _hideControls;
    }
    return null;
  }

  static const _tvConfirmKeys = [
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.gameButtonA,
  ];

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    // Android hands its Back key to the navigator as well, and the PopScope
    // in build answers it there. Acting on the key too would take two steps
    // at once, such as closing the player and the page below it.
    if (key == LogicalKeyboardKey.goBack) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape) {
      // A computer's Escape takes the same way.
      if (event is KeyDownEvent) unawaited(Navigator.of(context).maybePop());
      return KeyEventResult.handled;
    }
    if (_panel != null || _player.error != null) {
      // The panel and error actions use the arrow keys.
      return KeyEventResult.ignored;
    }
    // After a skip the controls may be visible with focus still on the video.
    final unfocused = _tv && _shortcutsFocus.hasPrimaryFocus;
    if (_tv && _tvConfirmKeys.contains(key)) {
      // A held OK must not activate the play button again after focus moves.
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      if (!_controls && _shownNext != null) {
        unawaited(_player.playNext());
        return KeyEventResult.handled;
      }
      // A preview can start a frame before the seek bar receives focus.
      final scrub = _scrub;
      if (scrub != null && (unfocused || _seekFocus.hasPrimaryFocus)) {
        _commitSeek(scrub);
        return KeyEventResult.handled;
      }
      if (!_controls || unfocused) {
        _reveal(focus: true);
        if (_player.plan != null) unawaited(_player.toggle());
        return KeyEventResult.handled;
      }
      // Let the focused control handle OK.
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
      _reveal();
      unawaited(_toggleFullscreen());
      return KeyEventResult.handled;
    }
    if (_desktop && key == LogicalKeyboardKey.keyD) {
      _reveal();
      unawaited(_danmaku.setEnabled(!_danmaku.enabled));
      return KeyEventResult.handled;
    }
    if ((!_controls || _desktop || unfocused) &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight)) {
      final seconds = key == LogicalKeyboardKey.arrowRight ? 10 : -10;
      if (_tv &&
          _thumbnails.available &&
          _player.duration > Duration.zero &&
          (_player.snapshot.seekable || _player.plan?.hls == true)) {
        _remoteScrub(seconds);
      } else {
        _skip(seconds);
      }
      return KeyEventResult.handled;
    }
    if ((!_controls || unfocused) &&
        const [
          LogicalKeyboardKey.select,
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowDown,
        ].contains(key)) {
      _reveal(focus: true);
      return KeyEventResult.handled;
    }
    if (_controls) _recordActivity();
    return KeyEventResult.ignored;
  }

  Future<String?> _menu(
    String title,
    List<({String id, String label, bool selected})> items,
  ) async {
    _dialogOpen = true;
    _reveal();
    // The remote starts on the current choice, or on the first.
    final current = math.max(0, items.indexWhere((item) => item.selected));
    final result = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          for (final (index, item) in items.indexed)
            DialogOption(
              autofocus: index == current,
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
    if (mounted) _updateHideTimer();
    return result;
  }

  Future<void> _tracks({required bool subtitle}) async {
    final tracks =
        (subtitle
                ? _player.snapshot.subtitleTracks
                : _player.snapshot.audioTracks)
            .where((track) => track.supported)
            .toList();
    const online = '\u0000online';
    const style = '\u0000style';
    final answer = await _menu(subtitle ? '字幕' : '音轨', [
      if (subtitle)
        (id: '', label: '关闭字幕', selected: !tracks.any((t) => t.selected)),
      for (final track in tracks)
        (id: track.id, label: track.label, selected: track.selected),
      if (subtitle)
        (id: online, label: '在线字幕…', selected: false)
      else
        (
          id: online,
          label: '在线音轨…',
          selected: _player.engine.onlineAudio?.active != null,
        ),
      if (subtitle) (id: style, label: '字幕样式…', selected: false),
    ]);
    if (!mounted || answer == null) return;
    if (answer == online) {
      if (subtitle) {
        _openPanel(PlayerPanel.onlineSubtitles);
      } else if (_player.engine.onlineAudio != null &&
          !_player.hasServerOffset) {
        _openPanel(PlayerPanel.onlineAudio);
      } else if (_kernel == PlayerKernel.exoplayer) {
        final switchToMpv = await _menu('在线音轨需要 mpv 内核', [
          (id: 'mpv', label: '从当前进度切换到 mpv（仅本次播放）', selected: true),
          (id: 'cancel', label: '取消', selected: false),
        ]);
        if (mounted && switchToMpv == 'mpv') {
          _switchKernel(PlayerKernel.mpv, openAudio: true);
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('当前播放时间轴不可用，请用 mpv 原画播放后再试。')),
        );
      }
      return;
    }
    if (answer == style) {
      _openPanel(PlayerPanel.subtitleStyle);
      return;
    }
    final track = tracks.where((track) => track.id == answer).firstOrNull;
    if (subtitle) {
      await _player.subtitle(track);
    } else if (track != null) {
      await _player.audio(track);
    }
  }

  Future<void> _speed() async {
    final answer = await _menu('播放速度', [
      for (final rate in _speeds)
        (id: rate.toString(), label: '$rate×', selected: _player.rate == rate),
    ]);
    if (mounted && answer != null) await _player.setSpeed(double.parse(answer));
  }

  Future<void> _sleepMenu() async {
    final sleep = _player.sleep;
    final answer = await _menu(
      sleep.active ? '睡眠定时 · ${sleep.label}' : '睡眠定时',
      [
        (id: 'off', label: '关闭', selected: !sleep.active),
        for (final length in SleepTimer.choices)
          (
            id: '${length.inMinutes}',
            label: '${length.inMinutes} 分钟',
            selected: sleep.mode == SleepMode.timed && sleep.length == length,
          ),
        (id: 'end', label: '播完本集', selected: sleep.mode == SleepMode.endOfItem),
      ],
    );
    if (!mounted || answer == null) return;
    switch (answer) {
      case 'off':
        sleep.cancel();
      case 'end':
        sleep.stopAtEnd();
      default:
        sleep.start(Duration(minutes: int.parse(answer)));
    }
  }

  Future<void> _fitMenu() async {
    final fits = _player.engine.supportedFits;
    final answer = await _menu('画面比例', [
      for (final fit in VideoFit.values)
        if (fits.contains(fit))
          (id: fit.name, label: fit.label, selected: _player.fit == fit),
    ]);
    if (mounted && answer != null) {
      await _player.setFit(VideoFit.values.byName(answer));
    }
  }

  Future<void> _kernelMenu(PlayerKernel current) async {
    final mode = widget.exoMode;
    final exo = current == PlayerKernel.exoplayer;
    final answer = await _menu('播放内核（仅本次播放）', [
      (
        id: 'automatic',
        label: 'ExoPlayer',
        selected: exo && mode == ExoMode.automatic,
      ),
      (
        id: 'ffmpeg',
        label: 'ExoPlayer · FFmpeg 音频软解',
        selected: exo && mode == ExoMode.ffmpeg,
      ),
      if (_tv)
        (
          id: 'tunneling',
          label: 'ExoPlayer · 隧道播放（实验性）',
          selected: exo && mode == ExoMode.tunneling,
        ),
      (id: 'mpv', label: 'mpv', selected: !exo),
      if (_canOpenExternal)
        (id: 'external', label: '外置播放器打开原画…', selected: false),
    ]);
    if (!mounted || answer == null) return;
    if (answer == 'external') {
      await _openExternal();
    } else if (answer == 'mpv') {
      if (exo) _switchKernel(PlayerKernel.mpv);
    } else if (!exo || answer != mode.name) {
      _switchKernel(
        PlayerKernel.exoplayer,
        exoMode: ExoMode.values.byName(answer),
      );
    }
  }

  Future<void> _openExternal() async {
    if (_launchingExternal || !_canOpenExternal) return;
    _launchingExternal = true;
    String? message;
    try {
      final item = _player.item.id;
      final target = await _external.choose(context);
      if (!mounted || target == null || item != _player.item.id) return;
      if (supportsUhdAccount(_player.account.route.baseUri)) {
        final estimate = UhdEstimate.media(
          _player.item,
          source: _player.plan?.source,
          sourceId: _player.externalSourceId,
          startTicks: toTicks(_player.position),
        );
        if (!await checkUhdUsage(
              context,
              widget.controller,
              _player.account,
              estimate,
            ) ||
            !mounted ||
            item != _player.item.id) {
          return;
        }
      }
      if (!await _player.openExternal(_external, target)) {
        message = '无法启动所选播放器。';
      }
    } catch (_) {
      message = '无法启动外置播放，请检查播放器和媒体线路。';
    } finally {
      _launchingExternal = false;
    }
    if (mounted && message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _anime4kMenu() async {
    _dialogOpen = true;
    _reveal();
    final switchToMpv = await showAnime4kMenu(
      context,
      _anime4k,
      canSwitchToMpv: _kernel == PlayerKernel.exoplayer,
    );
    _dialogOpen = false;
    if (!mounted) return;
    _updateHideTimer();
    if (switchToMpv) _switchKernel(PlayerKernel.mpv);
  }

  /// Replaces this page with one playing the title on [kernel] from the same
  /// position. The saved default kernel stays unchanged.
  void _switchKernel(
    PlayerKernel kernel, {
    bool openAudio = false,
    bool softwareDecode = false,
    ExoMode exoMode = ExoMode.automatic,
  }) {
    if (_handingOff) return;
    _handingOff = true;
    final next = widget.handOff(
      _player,
      kernel,
      openAudio: openAudio,
      exoMode: exoMode,
      softwareDecode: softwareDecode,
    );
    unawaited(_player.close());
    unawaited(
      Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => next,
        ),
      ),
    );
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
              child: ListenableBuilder(
                listenable: _player,
                builder: (context, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_player.direct == null)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('自动切换线路'),
                        subtitle: const Text('本次播放卡顿或断线时，尝试更快的线路。手动选线后关闭。'),
                        value: _player.autoRoute,
                        onChanged: _player.setAutoRoute,
                      ),
                    ConnectionRoutes(
                      api: widget.controller.api,
                      store: widget.controller.store,
                      account: _player.account,
                      autofocus: true,
                      onSelect: (route) => Navigator.pop(context, route),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
      if (!mounted || route == null) return;
      setState(() => _switchingRoute = true);
      final wasAutomatic = _player.autoRoute;
      _player.setAutoRoute(false);
      try {
        await widget.controller.selectManualRoute(
          _player.account.withRoute(route),
        );
      } catch (_) {
        if (mounted) _player.setAutoRoute(wasAutomatic);
        rethrow;
      }
      if (mounted) unawaited(_player.changeRoute(route));
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '切换播放线路');
      if (mounted) showFailure(context, failure);
    } finally {
      _dialogOpen = false;
      if (mounted) {
        if (_switchingRoute) setState(() => _switchingRoute = false);
        _updateHideTimer();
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

  ({int? width, int? height}) _playbackVideoSize() {
    final state = _player.snapshot;
    if ((state.videoWidth ?? 0) > 0 && (state.videoHeight ?? 0) > 0) {
      return (width: state.videoWidth, height: state.videoHeight);
    }
    final sourceVideo = _player.plan?.source.video;
    if ((sourceVideo?.width ?? 0) > 0 || (sourceVideo?.height ?? 0) > 0) {
      return (width: sourceVideo?.width, height: sourceVideo?.height);
    }
    return (width: null, height: null);
  }

  String _playbackInfoBadge(PlaybackPlan plan) {
    final size = _playbackVideoSize();
    final resolution = resolutionLabelForSize(size.width, size.height);
    return [?resolution, plan.mode.label].join(' · ');
  }

  List<String> _playbackInfoLines() {
    final state = _player.snapshot;
    final plan = _player.plan;
    final liveResolution = resolutionSummaryForSize(
      state.videoWidth,
      state.videoHeight,
    );
    final sourceVideo = plan?.source.video;
    final sourceResolution = resolutionSummaryForSize(
      sourceVideo?.width,
      sourceVideo?.height,
    );
    final resolution = liveResolution ?? sourceResolution;
    return [
      if (plan != null) '方式  ${plan.mode.label}',
      if (resolution != null) '分辨率  $resolution',
      if (liveResolution != null &&
          sourceResolution != null &&
          liveResolution != sourceResolution)
        '片源分辨率  $sourceResolution',
      if (plan?.source.container case final String format) '容器  $format',
      if (state.videoCodec case final String codec) '视频  $codec',
      if (state.audioCodec case final String codec) '音频  $codec',
      if (state.hardwareDecoder case final String decoder) '视频解码  $decoder',
      if (state.audioDecoder case final String decoder) '音频解码  $decoder',
      if (state.tunneling case final bool enabled when _tv)
        '隧道播放  ${enabled ? "已启用" : "未启用"}',
      if (state.droppedFrames case final int frames) '丢帧  $frames',
      if (_player.firstFrameMilliseconds case final int ms) '首帧  $ms ms',
      if (plan?.reason case final String reason)
        if (RegExp(r'^[a-zA-Z0-9 _,]+$').hasMatch(reason)) '转码原因  $reason',
      if (_hasEmbySession) '线路  ${connectionRouteLabel(_player.account.route)}',
      if (_player.direct == null &&
          supportsUhdAccount(_player.account.route.baseUri))
        'UHDNow  ${_player.account.route.baseUri.host}',
    ];
  }

  void _info() {
    _dialogOpen = true;
    _updateHideTimer();
    unawaited(
      showDialog<void>(
        context: context,
        builder: (context) => ListenableBuilder(
          listenable: _player,
          builder: (context, _) => AlertDialog(
            title: const Text('播放信息'),
            content: Text(_playbackInfoLines().join('\n')),
            scrollable: true,
            actions: [
              TextButton(
                autofocus: _tv,
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          ),
        ),
      ).whenComplete(() {
        _dialogOpen = false;
        if (mounted) _updateHideTimer();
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
    _seekCommit?.cancel();
    setState(() => _scrub = null);
    _recordActivity();
    unawaited(_player.seek(Duration(milliseconds: value.round())));
  }

  void _previewSeek(double value) {
    setState(() => _scrub = value);
    _updateHideTimer();
  }

  /// Seeks to [value] from the remote: at once, or while a thumbnail shows
  /// the target, once the keys rest so the viewer can look at it.
  void _settleSeek(double value) {
    _seekCommit?.cancel();
    if (!_thumbnails.available) {
      _commitSeek(value);
      return;
    }
    _seekCommit = Timer(const Duration(milliseconds: 900), () {
      final target = _scrub;
      if (mounted && target != null) _commitSeek(target);
    });
  }

  /// Left or Right on the TV remote with the controls hidden: shows the seek
  /// bar with the thumbnail of the target and moves the focus to it.
  void _remoteScrub(int seconds) {
    final limit = _player.duration.inMilliseconds.toDouble();
    final from = _scrub ?? _player.position.inMilliseconds.toDouble();
    _reveal();
    _previewSeek((from + seconds * 1000).clamp(0.0, limit));
    _settleSeek(_scrub!);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _controls) _seekFocus.requestFocus();
    });
  }

  Widget _progress(double value, double limit, bool canSeek) {
    final slider = SeekBarPreview(
      thumbnails: _thumbnails,
      target: _scrub == null ? null : Duration(milliseconds: _scrub!.round()),
      duration: Duration(milliseconds: limit.round()),
      television: _tv,
      child: Slider(
        value: value,
        max: limit > 0 ? limit : 1,
        secondaryTrackValue: _player.snapshot.buffered.inMilliseconds
            .toDouble()
            .clamp(0, limit),
        onChangeStart: canSeek ? _previewSeek : null,
        onChanged: canSeek ? _previewSeek : null,
        onChangeEnd: canSeek ? _commitSeek : null,
      ),
    );
    if (!_tv || !canSeek) return slider;
    return Focus(
      focusNode: _seekFocus,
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
          if (position != null) _settleSeek(position);
        } else if (event is KeyDownEvent || event is KeyRepeatEvent) {
          _seekCommit?.cancel();
          final step = key == LogicalKeyboardKey.arrowRight ? 10000 : -10000;
          _previewSeek(((_scrub ?? value) + step).clamp(0, limit));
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
                    if (_videoGestures)
                      IconButton(
                        tooltip: _fullscreen ? '退出全屏' : '进入全屏',
                        onPressed: _toggleFullscreen,
                        icon: Icon(
                          _fullscreen
                              ? Icons.fullscreen_exit
                              : Icons.fullscreen,
                        ),
                      ),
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
                      // On TV the remote starts here while the title loads,
                      // so the button takes focus before it can play.
                      onPressed: _player.plan != null
                          ? _player.toggle
                          : _tv
                          ? () {}
                          : null,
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
                  ],
                ),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: _tv ? 10 : 2,
                  children: [
                    if (_desktop || widget.dlna != null || _player.volume == 0)
                      IconButton(
                        tooltip: _player.volume == 0 ? '取消静音' : '静音',
                        icon: Icon(
                          _player.volume == 0
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                        ),
                        onPressed: () => _player.setVolume(
                          _player.volume == 0
                              ? widget.dlna?.mutedVolume ??
                                    _lastAudibleVolume ??
                                    0.3
                              : 0,
                        ),
                      ),
                    IconButton(
                      tooltip: '音轨',
                      onPressed: _player.plan == null || _player.loading
                          ? null
                          : () => _tracks(subtitle: false),
                      icon: const Icon(Icons.audiotrack_rounded),
                    ),
                    IconButton(
                      tooltip: '字幕',
                      onPressed: _player.plan == null
                          ? null
                          : () => _tracks(subtitle: true),
                      icon: const Icon(Icons.subtitles_outlined),
                    ),
                    IconButton(
                      tooltip: '在线字幕',
                      onPressed: _player.plan == null
                          ? null
                          : () => _openPanel(PlayerPanel.onlineSubtitles),
                      icon: const Icon(Icons.closed_caption_outlined),
                    ),
                    if (_player.hasSubtitleStreams)
                      IconButton(
                        tooltip: '字幕时间线',
                        onPressed: () => _openPanel(PlayerPanel.timeline),
                        icon: const Icon(Icons.format_list_bulleted_rounded),
                      ),
                    if (_player.supportsSubtitleDelay)
                      IconButton(
                        tooltip: '字幕时间偏移',
                        onPressed: _player.plan == null
                            ? null
                            : _subtitleTiming,
                        icon: const Icon(Icons.timelapse_rounded),
                      ),
                    IconButton(
                      tooltip: _danmaku.enabled ? '关闭弹幕' : '开启弹幕',
                      isSelected: _danmaku.enabled,
                      onPressed: () =>
                          unawaited(_danmaku.setEnabled(!_danmaku.enabled)),
                      icon: const Icon(Icons.comments_disabled_outlined),
                      selectedIcon: const Icon(Icons.comment_rounded),
                    ),
                    IconButton(
                      tooltip: '弹幕设置',
                      onPressed: () => _openPanel(PlayerPanel.danmaku),
                      icon: const Icon(Icons.tune_rounded),
                    ),
                    TextButton(
                      onPressed: _player.plan == null ? null : _speed,
                      child: Text('${_player.rate}×'),
                    ),
                    if (_player.item.mediaSegments.length >= 2)
                      IconButton(
                        tooltip: '章节',
                        onPressed: () => _openPanel(PlayerPanel.chapters),
                        icon: const Icon(Icons.bookmarks_outlined),
                      ),
                    if (_player.queue.length > 1)
                      IconButton(
                        tooltip: '选集',
                        onPressed: () => _openPanel(PlayerPanel.episodes),
                        icon: const Icon(Icons.video_library_outlined),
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
                    if (_player.sleep.label case final String remaining)
                      TextButton.icon(
                        onPressed: _sleepMenu,
                        icon: const Icon(Icons.bedtime_rounded, size: 18),
                        label: Text(remaining),
                      )
                    else
                      IconButton(
                        tooltip: '睡眠定时',
                        onPressed: _sleepMenu,
                        icon: const Icon(Icons.bedtime_outlined),
                      ),
                    if (_player.engine.supportedFits.length > 1)
                      IconButton(
                        tooltip: '画面比例',
                        onPressed: _fitMenu,
                        icon: const Icon(Icons.aspect_ratio_rounded),
                      ),
                    IconButton(
                      tooltip: 'Anime4K 超分',
                      isSelected: _anime4k.preset != null,
                      onPressed: _anime4kMenu,
                      icon: const Icon(Icons.auto_awesome_outlined),
                      selectedIcon: const Icon(Icons.auto_awesome),
                    ),
                    if (_desktop && !_videoGestures)
                      IconButton(
                        tooltip: '切换全屏',
                        onPressed: _toggleFullscreen,
                        icon: Icon(
                          _fullscreen
                              ? Icons.fullscreen_exit
                              : Icons.fullscreen,
                        ),
                      ),
                    if (_kernel case final PlayerKernel kernel)
                      IconButton(
                        tooltip: '播放内核',
                        onPressed: () => _kernelMenu(kernel),
                        icon: const Icon(Icons.memory_rounded),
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

  ButtonStyle? get _tvFocusStyle => _tv
      ? ButtonStyle(
          side: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? const BorderSide(color: Colors.white, width: 2)
                : BorderSide.none,
          ),
        )
      : null;

  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData.dark(useMaterial3: true).copyWith(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff4fc7a9),
        brightness: Brightness.dark,
      ),
      iconButtonTheme: IconButtonThemeData(style: _tvFocusStyle),
      textButtonTheme: TextButtonThemeData(style: _tvFocusStyle),
    ),
    child: Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        focusNode: _shortcutsFocus,
        autofocus: true,
        // Holds the focus while the controls are hidden. The remote never
        // moves onto it, nor onto the picture, which cover the whole screen
        // and show no focus.
        skipTraversal: true,
        onKeyEvent: _keys,
        child: Listener(
          onPointerHover: (_) => _reveal(),
          onPointerDown: (_) =>
              _desktop && !_videoGestures ? _reveal() : _recordActivity(),
          onPointerMove: (_) => _recordActivity(),
          onPointerUp: (_) => _recordActivity(),
          onPointerSignal: (_) => _reveal(),
          child: ListenableBuilder(
            listenable: Listenable.merge([
              _player,
              _danmaku,
              _anime4k,
              ?widget.dlna,
            ]),
            builder: (context, child) {
              if (_player.snapshot.inPictureInPicture) {
                return Stack(fit: StackFit.expand, children: [child!]);
              }
              final failure = _player.error;
              final unresponsive = failure?.code == 'engine_unresponsive';
              final retryKernel = failure == null
                  ? null
                  : _engines.retryKernel(_kernel, failure) ??
                        _engines.retryKernel(
                          _kernel,
                          _player.originalMediaFailure,
                        );
              final next = _shownNext;
              final progressMessage = _player.choosingInitial
                  ? '正在选择 UHDNow 线路'
                  : _player.checkingRoutes
                  ? '正在检测备用线路'
                  : _player.switchingAutomatically
                  ? '正在自动切换线路'
                  : !_player.loading || _player.requestedRecovery == null
                  ? null
                  : _player.requestedRecovery == DecoderRecoveryMode.transcode
                  ? '正在请求 Emby 转码'
                  : '正在切换解码方式';
              // Keeps cards above the controls, which wrap on narrow phones.
              final overControls = MediaQuery.sizeOf(context).width < 600
                  ? 270.0
                  : 200.0;
              return PopScope<void>(
                canPop: _backStep == null,
                onPopInvokedWithResult: (popped, _) {
                  if (popped) return;
                  final step = _backStep;
                  if (step != null) {
                    step();
                  } else if (Navigator.of(context).canPop()) {
                    // Nothing is left to undo since the last build.
                    Navigator.of(context).pop();
                  }
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    child!,
                    if (widget.dlna?.media.audioOnly == true)
                      const Center(
                        child: Icon(
                          Icons.music_note_rounded,
                          size: 96,
                          color: Colors.white24,
                        ),
                      ),
                    // Above the picture, below the controls.
                    if (_danmaku.enabled)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DanmakuOverlay(
                            session: _danmaku,
                            player: _player,
                          ),
                        ),
                      ),
                    if (_videoGestures)
                      PlayerGestureLayer(
                        scrubPreview: (target) => SwipeSeekPreview(
                          thumbnails: _thumbnails,
                          position: target,
                        ),
                        onTap: _toggleControls,
                        position: () => _player.position,
                        duration: () => _player.duration,
                        canSeek: () =>
                            _player.duration > Duration.zero &&
                            (_player.snapshot.seekable ||
                                _player.plan?.hls == true),
                        volume: () => _player.volume,
                        onSeek: (target) => unawaited(_player.seek(target)),
                        onTogglePlay: () => unawaited(_player.toggle()),
                        onBoost: (active) =>
                            unawaited(_player.setBoost(active)),
                        onVolume: (value) =>
                            unawaited(_player.setVolume(value)),
                        brightness: _androidPhone
                            ? () => _brightness.value
                            : null,
                        onBrightness: _androidPhone ? _brightness.set : null,
                      )
                    else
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
                                  onPressed: _androidPhone && _fullscreen
                                      ? _toggleFullscreen
                                      : () => Navigator.of(context).pop(),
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
                                if (widget.dlna != null)
                                  const Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 6,
                                    ),
                                    child: Chip(
                                      avatar: Icon(
                                        Icons.cast_connected_rounded,
                                      ),
                                      label: Text('DLNA 投屏'),
                                    ),
                                  ),
                                if (_player.plan case final PlaybackPlan plan)
                                  TextButton(
                                    onPressed: _info,
                                    child: Text(_playbackInfoBadge(plan)),
                                  ),
                                if (_hasEmbySession) ...[
                                  if (!_tv)
                                    IconButton(
                                      tooltip: '投放',
                                      onPressed: _cast,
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
                            child: SingleChildScrollView(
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
                                  if (_player.direct == null &&
                                      supportsUhdAccount(
                                        _player.account.route.baseUri,
                                      ) &&
                                      !const {
                                        'decode',
                                        'unsupported_format',
                                        'engine_unresponsive',
                                      }.contains(failure.code))
                                    UhdFailureHint(
                                      key: ObjectKey(failure),
                                      controller: widget.controller,
                                      account: _player.account,
                                      failure: failure,
                                    ),
                                  const SizedBox(height: 12),
                                  ControlRow(
                                    acrossLines: true,
                                    child: Wrap(
                                      spacing: 8,
                                      alignment: WrapAlignment.center,
                                      children: [
                                        FilledButton(
                                          autofocus:
                                              !unresponsive &&
                                              !_softwareRetryOffered,
                                          onPressed: _player.retry,
                                          child: const Text('重试'),
                                        ),
                                        if (_player.direct == null &&
                                            supportsUhdAccount(
                                              _player.account.route.baseUri,
                                            ))
                                          OutlinedButton(
                                            onPressed: _chooseRoute,
                                            child: const Text('切换线路'),
                                          ),
                                        if (_softwareRetryOffered)
                                          OutlinedButton(
                                            focusNode: _softwareRetryFocus,
                                            onPressed: _automaticDecoding
                                                ? _player.retrySoftware
                                                : () => _switchKernel(
                                                    PlayerKernel.mpv,
                                                    softwareDecode: true,
                                                  ),
                                            child: const Text('用 mpv 软解重试'),
                                          ),
                                        if (retryKernel
                                            case final PlayerKernel kernel)
                                          OutlinedButton(
                                            autofocus: unresponsive,
                                            onPressed: () =>
                                                _switchKernel(kernel),
                                            child: Text('用 ${kernel.label} 重试'),
                                          )
                                        else if (unresponsive)
                                          OutlinedButton(
                                            autofocus: true,
                                            onPressed: () =>
                                                Navigator.of(context).pop(),
                                            child: const Text('退出播放'),
                                          ),
                                        if (_engines.android &&
                                            widget.exoMode != ExoMode.ffmpeg &&
                                            (_player.originalMediaFailure !=
                                                    null ||
                                                PlayerEngines.isMediaFailure(
                                                  failure,
                                                )))
                                          OutlinedButton(
                                            onPressed: () => _switchKernel(
                                              PlayerKernel.exoplayer,
                                              exoMode: ExoMode.ffmpeg,
                                              softwareDecode: true,
                                            ),
                                            child: const Text(
                                              '用 FFmpeg 音频软解重试',
                                            ),
                                          ),
                                        if (_canOpenExternal)
                                          OutlinedButton(
                                            onPressed: _openExternal,
                                            child: const Text('外置播放器打开原画…'),
                                          ),
                                        FailureDetailsButton(failure: failure),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      )
                    else if (_player.loading ||
                        _player.checkingRoutes ||
                        _player.snapshot.state == EngineState.buffering)
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(),
                            if (progressMessage != null) ...[
                              const SizedBox(height: 12),
                              Text(progressMessage),
                            ],
                          ],
                        ),
                      ),
                    if (_controls && failure == null) _playerControls(),
                    if (failure == null && !_player.loading)
                      if (_player.introEnd case final Duration introEnd)
                        Positioned(
                          right: 24,
                          bottom: _controls ? overControls : 32,
                          child: SafeArea(
                            child: FilledButton.tonalIcon(
                              onPressed: () => _player.seek(introEnd),
                              icon: const Icon(Icons.skip_next_rounded),
                              label: const Text('跳过片头'),
                            ),
                          ),
                        ),
                    if (next != null && _panel == null)
                      Positioned(
                        right: 20,
                        left: 20,
                        bottom: _controls ? overControls : 28,
                        child: SafeArea(
                          child: Align(
                            alignment: Alignment.bottomRight,
                            child: NextEpisodeCard(
                              controller: _player,
                              next: next.item,
                              secondsLeft: next.secondsLeft,
                              television: _tv,
                            ),
                          ),
                        ),
                      ),
                    if (_player.sleepPaused && failure == null)
                      SafeArea(
                        child: Align(
                          alignment: const Alignment(0, -0.7),
                          child: Material(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(20),
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 9,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.bedtime_rounded, size: 18),
                                  SizedBox(width: 8),
                                  Text('睡眠定时已暂停播放'),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (_panel case final PlayerPanel panel)
                      switch (panel) {
                        PlayerPanel.chapters => ChaptersPanel(
                          controller: _player,
                          television: _tv,
                          onClose: _closePanel,
                        ),
                        PlayerPanel.episodes => EpisodesPanel(
                          controller: _player,
                          television: _tv,
                          onClose: _closePanel,
                        ),
                        PlayerPanel.timeline => SubtitleTimelinePanel(
                          controller: _player,
                          television: _tv,
                          onClose: _closePanel,
                        ),
                        PlayerPanel.danmaku => DanmakuPanel(
                          session: _danmaku,
                          television: _tv,
                          onClose: _closePanel,
                        ),
                        PlayerPanel.onlineAudio =>
                          switch (_player.engine.onlineAudio) {
                            final audio?
                                when !_player.loading &&
                                    !_player.hasServerOffset =>
                              OnlineAudioPanel(
                                key: ObjectKey(audio),
                                player: _player,
                                audio: audio,
                                web: (widget.extras ?? PlayerExtras.shared).web,
                                television: _tv,
                                onClose: _closePanel,
                              ),
                            _ => PlayerPanelFrame(
                              title: '在线音轨',
                              onClose: _closePanel,
                              child: const Center(
                                child: Text('请等待播放就绪，或使用 mpv 原画播放。'),
                              ),
                            ),
                          },
                        PlayerPanel.onlineSubtitles => OnlineSubtitlePanel(
                          session: _online,
                          television: _tv,
                          onClose: _closePanel,
                        ),
                        PlayerPanel.subtitleStyle => SubtitleStylePanel(
                          store: _subtitleStyle.store,
                          television: _tv,
                          onClose: _closePanel,
                        ),
                      },
                    if (_desktop && !_controls && _canAutoHide)
                      hiddenPlaybackCursor,
                  ],
                ),
              );
            },
            child: ExcludeFocus(child: _surface),
          ),
        ),
      ),
    ),
  );

  Future<void> _cast() async {
    if (_dialogOpen) return;
    _dialogOpen = true;
    _reveal();
    try {
      await choosePlaybackDevice(
        context,
        controller: widget.controller,
        account: _player.account,
        item: _player.item,
        player: _player,
      );
    } finally {
      _dialogOpen = false;
      if (mounted) _updateHideTimer();
    }
  }

  Future<void> _closeFromRemote() async {
    if (_closingFromRemote || !mounted) return;
    _closingFromRemote = true;
    final route = ModalRoute.of(context);
    if (route == null) return;
    final navigator = Navigator.of(context);
    navigator.popUntil((entry) => entry == route);
    if (mounted) navigator.pop();
  }

  @override
  void dispose() {
    if (_remote case final PlaybackRemote remote) {
      RemotePlayback.instance.detach(remote);
    }
    widget.dlna?.detachPlayer(_player, handOff: _handingOff);
    WidgetsBinding.instance.removeObserver(this);
    _player.removeListener(_onPlayerChanged);
    _hideTimer.cancel();
    _seekCommit?.cancel();
    _shortcutsFocus.dispose();
    _playFocus.dispose();
    _softwareRetryFocus.dispose();
    _seekFocus.dispose();
    if (_androidPhone && (_fullscreen || _changingFullscreen)) {
      unawaited(_setAndroidFullscreen(false));
    } else if (_fullscreen) {
      unawaited(windowManager.setFullScreen(false));
    }
    unawaited(_brightness.dispose());
    _danmaku.dispose();
    _online.dispose();
    _thumbnails.dispose();
    _subtitleStyle.dispose();
    _anime4k.dispose();
    unawaited(_external.close());
    _player.dispose();
    super.dispose();
  }
}
