import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../cloud/cloud_api.dart';
import '../cloud/cloud_controller.dart';
import '../cloud/remote.dart';
import '../cloud/remote_catalog.dart';
import '../cloud/remote_settings.dart' show remoteSettingsVersion;
import '../emby/emby.dart';
import '../playback/sleep_timer.dart';
import 'cast_controls.dart';
import 'remote_catalog_view.dart';
import 'remote_settings_view.dart';
import 'theme.dart';
import 'tv_controls.dart';
import 'widgets.dart';

/// Full-featured mobile-to-TV remote control center with three tabs:
/// 1) 遥控器 (live TV mirror, D-pad & touchpad, TV tabs, phone keyboard)
/// 2) 播控 (transport, seek, volume, tracks, subtitles, queue, speed, danmaku)
/// 3) 选片 (TV home shelves, libraries, quick TV feature launchers & settings)
class RemoteControlHub extends StatefulWidget {
  const RemoteControlHub({
    super.key,
    required this.cloud,
    required this.device,
    this.initialTab = 0,
  });

  final CloudController cloud;
  final CloudDevice device;
  final int initialTab;

  @override
  State<RemoteControlHub> createState() => _RemoteControlHubState();
}

class _RemoteControlHubState extends State<RemoteControlHub> {
  late int _tab = widget.initialTab;
  bool _touchpadMode = false;
  final _keyboard = TextEditingController();
  Timer? _tick;
  Timer? _repeatTimer;
  bool _busyOptions = false;
  _TvHomeSnapshot? _tvHome;
  bool _loadingHome = false;
  String? _homeError;
  Offset _touchAccum = Offset.zero;

  static const _tvSections = [
    (id: 'home', label: '首页', icon: Icons.home_rounded),
    (id: 'libraries', label: '媒体库', icon: Icons.video_library_rounded),
    (id: 'search', label: '搜索', icon: Icons.search_rounded),
    (id: 'favorites', label: '收藏', icon: Icons.bookmark_rounded),
    (id: 'settings', label: '设置', icon: Icons.settings_rounded),
  ];

  static const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0];

  CloudController get _cloud => widget.cloud;
  CloudDevice get _device => widget.device;
  RemoteState get _state => _device.state ?? const RemoteState();
  bool get _tv => _cloud.kind == 'tv' || TvDisplayScope.isTelevision(context);
  bool get _canBrowse =>
      _cloud.kind != 'tv' &&
      _device.kind == 'tv' &&
      _state.catalogVersion == remoteCatalogVersion;
  bool get _supportsFull => _state.supportsFullControl;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _state.active) setState(() {});
    });
    if (!_supportsFull && _tab == 0) _tab = 1;
  }

  @override
  void didUpdateWidget(covariant RemoteControlHub oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id) {
      _tvHome = null;
      _homeError = null;
      if (_tab == 2 && _canBrowse) unawaited(_loadTvHome());
    }
  }

  @override
  void dispose() {
    _repeatTimer?.cancel();
    _tick?.cancel();
    _keyboard.dispose();
    super.dispose();
  }

  Future<void> _guard(
    String operation,
    Future<void> Function() task, {
    bool silent = false,
  }) async {
    try {
      await task();
    } on CloudException catch (error) {
      if (mounted && !silent) showMessage(context, error.message);
    } on RemoteFailure catch (error) {
      if (mounted && !silent) showMessage(context, error.message);
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: operation);
      if (mounted && !silent) showFailure(context, failure);
    }
  }

  Future<void> _send(String command, [Map<String, Object?> args = const {}]) =>
      _guard(
        '发送遥控指令',
        () => _cloud.sendCommand(_device.id, command, args),
      );

  Future<void> _sendKey(String key) {
    unawaited(HapticFeedback.lightImpact());
    return _guard('发送遥控按键', () => _cloud.sendTvKey(_device.id, key));
  }

  void _startRepeat(String key) {
    unawaited(_sendKey(key));
    _repeatTimer?.cancel();
    _repeatTimer = Timer(const Duration(milliseconds: 360), () {
      _repeatTimer = Timer.periodic(const Duration(milliseconds: 140), (_) {
        if (!mounted) {
          _repeatTimer?.cancel();
          return;
        }
        unawaited(_sendKey(key));
      });
    });
  }

  void _stopRepeat() {
    _repeatTimer?.cancel();
    _repeatTimer = null;
  }

  Future<void> _sendNavigate(String target, {String? query}) async {
    unawaited(HapticFeedback.selectionClick());
    await _guard(
      '切换电视页面',
      () => _cloud.sendTvNavigate(_device.id, target, query: query),
    );
  }

  Future<void> _sendKeyboard({
    bool submit = false,
    bool searchIfIdle = true,
  }) async {
    final text = _keyboard.text;
    if (text.isEmpty) return;
    await _guard('发送到电视输入', () async {
      final result = await _cloud.sendTvText(
        _device.id,
        text,
        replace: true,
        submit: submit,
        searchIfIdle: searchIfIdle,
      );
      if (!mounted) return;
      final applied = result?['applied'];
      if (applied == 'search') {
        showMessage(context, '已在电视搜索「${text.trim()}」');
      } else if (submit) {
        showMessage(context, '已发送并提交到电视');
      } else {
        showMessage(context, '已发送到电视输入框');
      }
      if (submit || applied == 'search') _keyboard.clear();
    });
  }

  Future<void> _loadTvHome() async {
    if (_loadingHome || !_canBrowse || _state.catalogReady != true) return;
    setState(() {
      _loadingHome = true;
      _homeError = null;
    });
    try {
      final data = await _cloud.requestCatalog(
        _device.id,
        RemoteCatalogCommand.catalogHome,
        const {},
      );
      if (!mounted) return;
      setState(() {
        _tvHome = _TvHomeSnapshot.fromJson(data);
        _loadingHome = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _homeError = error is RemoteFailure
            ? error.message
            : '暂时无法读取电视媒体库首页。';
        _loadingHome = false;
      });
    }
  }

  void _openCatalog({String? libraryId, String? libraryName}) {
    final navigator = Navigator.of(context);
    final controls = ModalRoute.of(context);
    navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => RemoteCatalogView(
          cloud: _cloud,
          deviceId: _device.id,
          libraryId: libraryId,
          libraryName: libraryName,
          showControls: () {
            navigator.popUntil((route) => route == controls || route.isFirst);
            if (mounted) setState(() => _tab = 1);
          },
        ),
      ),
    );
  }

  void _openSettings() {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => RemoteSettingsPage(
          cloud: _cloud,
          deviceId: _device.id,
          deviceName: _device.name,
        ),
      ),
    );
  }

  Future<void> _playCatalogItem(EmbyItem item) async {
    final scope = _tvHome?.scope;
    if (scope == null) return;
    await _guard('在电视播放', () async {
      await _cloud.sendCommand(_device.id, RemoteCatalogCommand.catalogPlay.name, {
        'scope': scope,
        'itemId': item.id,
      });
      if (!mounted) return;
      showMessage(context, '正在电视播放「${item.name}」');
      setState(() => _tab = 1);
    });
  }

  Future<void> _openCatalogDetail(EmbyItem item) async {
    final scope = _tvHome?.scope;
    if (scope == null) return;
    await _guard('在电视打开详情', () async {
      await _cloud.sendCommand(_device.id, RemoteCatalogCommand.catalogOpen.name, {
        'scope': scope,
        'itemId': item.id,
      });
      if (mounted) showMessage(context, '已在电视打开「${item.name}」');
    });
  }

  Future<Map<String, Object?>?> _fetchPlayerOptions() async {
    if (_busyOptions) return null;
    setState(() => _busyOptions = true);
    try {
      return await _cloud.requestPlayerOptions(_device.id);
    } on RemoteFailure catch (error) {
      if (mounted) showMessage(context, error.message);
      return null;
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '读取电视播放选项');
      if (mounted) showFailure(context, failure);
      return null;
    } finally {
      if (mounted) setState(() => _busyOptions = false);
    }
  }

  Future<void> _pickAudioTrack() async {
    final options = await _fetchPlayerOptions();
    if (!mounted || options == null) return;
    final raw = options['audioTracks'];
    final tracks = [
      if (raw is List)
        for (final entry in raw)
          if (entry is Map && entry['id'] is String && entry['label'] is String)
            (
              id: entry['id'] as String,
              label: entry['label'] as String,
              selected: entry['selected'] == true,
            ),
    ];
    if (tracks.isEmpty) {
      showMessage(context, '当前影片没有可切换的音轨');
      return;
    }
    final picked = await _showOptionSheet(
      title: '切换音轨',
      items: tracks,
    );
    if (picked != null && mounted) {
      await _send('selectAudio', {'id': picked});
    }
  }

  Future<void> _pickSubtitleTrack() async {
    final options = await _fetchPlayerOptions();
    if (!mounted || options == null) return;
    final raw = options['subtitleTracks'];
    final tracks = [
      if (raw is List)
        for (final entry in raw)
          if (entry is Map && entry['id'] is String && entry['label'] is String)
            (
              id: entry['id'] as String,
              label: entry['label'] as String,
              selected: entry['selected'] == true,
            ),
    ];
    final picked = await _showOptionSheet(
      title: '切换字幕',
      items: [
        (
          id: '',
          label: '关闭字幕',
          selected: !tracks.any((track) => track.selected),
        ),
        ...tracks,
      ],
    );
    if (picked != null && mounted) {
      await _send('selectSubtitle', {'id': picked});
    }
  }

  Future<void> _pickQueueEpisode() async {
    final options = await _fetchPlayerOptions();
    if (!mounted || options == null) return;
    final raw = options['queue'];
    final items = [
      if (raw is List)
        for (final entry in raw)
          if (entry is Map &&
              entry['index'] is int &&
              entry['label'] is String)
            (
              id: '${entry['index']}',
              label:
                  '${entry['label']}${entry['played'] == true ? ' · 已看' : ''}',
              selected: entry['current'] == true,
            ),
    ];
    if (items.isEmpty) {
      showMessage(context, '当前播放没有多集列表');
      return;
    }
    final picked = await _showOptionSheet(title: '选集播放', items: items);
    if (picked != null && mounted) {
      final index = int.tryParse(picked);
      if (index != null) await _send('playQueueItem', {'index': index});
    }
  }

  Future<void> _pickSpeed() async {
    final current = _state.speed ?? 1.0;
    final picked = await _showOptionSheet(
      title: '播放速度',
      items: [
        for (final speed in _speeds)
          (
            id: '$speed',
            label: '$speed×',
            selected: (current - speed).abs() < 0.01,
          ),
      ],
    );
    if (picked != null && mounted) {
      final speed = double.tryParse(picked);
      if (speed != null) await _send('setSpeed', {'speed': speed});
    }
  }

  Future<void> _pickFit() async {
    final options = await _fetchPlayerOptions();
    if (!mounted || options == null) return;
    final raw = options['fits'];
    final items = [
      if (raw is List)
        for (final entry in raw)
          if (entry is Map && entry['id'] is String && entry['label'] is String)
            (
              id: entry['id'] as String,
              label: entry['label'] as String,
              selected: entry['selected'] == true,
            ),
    ];
    if (items.isEmpty) return;
    final picked = await _showOptionSheet(title: '画面比例', items: items);
    if (picked != null && mounted) {
      await _send('setFit', {'fit': picked});
    }
  }

  Future<void> _pickSleep() async {
    final picked = await _showOptionSheet(
      title: '睡眠定时',
      items: [
        (id: 'off', label: '关闭', selected: _state.sleepLabel == null),
        for (final d in SleepTimer.choices)
          (
            id: 'm:${d.inMinutes}',
            label: '${d.inMinutes} 分钟',
            selected: false,
          ),
        (id: 'end', label: '播完本集', selected: _state.sleepLabel == '播完本集'),
      ],
    );
    if (picked == null || !mounted) return;
    if (picked == 'off' || picked == 'end') {
      await _send('setSleep', {'mode': picked});
    } else if (picked.startsWith('m:')) {
      final minutes = int.tryParse(picked.substring(2));
      if (minutes != null) {
        await _send('setSleep', {'mode': 'minutes', 'minutes': minutes});
      }
    }
  }

  Future<void> _pickKernel() async {
    final engine = _state.engine?.toLowerCase() ?? '';
    final picked = await _showOptionSheet(
      title: '切换电视播放内核',
      items: [
        (id: 'exoplayer', label: 'ExoPlayer', selected: engine == 'exoplayer'),
        (id: 'mpv', label: 'mpv', selected: engine == 'mpv'),
      ],
    );
    if (picked != null && mounted) {
      await _send('switchKernel', {'kernel': picked});
    }
  }

  Future<String?> _showOptionSheet({
    required String title,
    required List<({String id, String label, bool selected})> items,
  }) => showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    backgroundColor: MaokaiColors.panel,
    builder: (context) => SafeArea(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  return ListTile(
                    leading: Icon(
                      item.selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      color: item.selected
                          ? MaokaiColors.accent
                          : MaokaiColors.muted,
                    ),
                    title: Text(
                      item.label,
                      style: TextStyle(
                        color: item.selected
                            ? MaokaiColors.accent
                            : MaokaiColors.foreground,
                        fontWeight: item.selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                    onTap: () => Navigator.of(context).pop(item.id),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final showRemoteTab = _supportsFull;
    final showBrowseTab =
        _canBrowse ||
        _supportsFull ||
        _state.settingsVersion == remoteSettingsVersion;
    final currentTab = !showRemoteTab && _tab == 0 ? 1 : _tab;
    return Column(
      children: [
        if (showRemoteTab || showBrowseTab)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                if (showRemoteTab)
                  const ButtonSegment(
                    value: 0,
                    icon: Icon(Icons.gamepad_outlined, size: 18),
                    label: Text('遥控器'),
                  ),
                const ButtonSegment(
                  value: 1,
                  icon: Icon(Icons.play_circle_outline_rounded, size: 18),
                  label: Text('播控'),
                ),
                if (showBrowseTab)
                  const ButtonSegment(
                    value: 2,
                    icon: Icon(Icons.explore_outlined, size: 18),
                    label: Text('选片'),
                  ),
              ],
              selected: {currentTab},
              onSelectionChanged: (selected) {
                final next = selected.first;
                setState(() => _tab = next);
                if (next == 2 && _canBrowse && _tvHome == null) {
                  unawaited(_loadTvHome());
                }
              },
            ),
          ),
        Expanded(
          child: switch (currentTab) {
            0 =>
              _tv
                  ? FocusTraversalGroup(
                      policy: LineTraversalPolicy(
                        requestFocusCallback: requestTvFocus,
                      ),
                      child: _remotePadTab(),
                    )
                  : _remotePadTab(),
            2 => _browseAndToolsTab(),
            _ => _playbackTab(),
          },
        ),
      ],
    );
  }

  Widget _remotePadTab() {
    final screen = _state.screen ?? const TvScreenState();
    final activeSection = screen.canPop ? null : screen.section;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            _tvMirrorCard(screen),
            if (_state.active) ...[
              const SizedBox(height: 10),
              _miniPlaybackCard(),
            ],
            const SizedBox(height: 12),
            _keyboardCard(screen),
            const SizedBox(height: 14),
            Row(
              children: [
                const Text(
                  '导航操控',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: MaokaiColors.muted,
                  ),
                ),
                const Spacer(),
                if (!_tv)
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: const [
                      ButtonSegment(value: false, label: Text('方向键')),
                      ButtonSegment(value: true, label: Text('触控板')),
                    ],
                    selected: {_touchpadMode},
                    onSelectionChanged: (value) =>
                        setState(() => _touchpadMode = value.first),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (_tv)
              ControlRow(child: _dpadCluster())
            else if (_touchpadMode)
              _touchpadSurface()
            else
              _dpadCluster(),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _RemoteActionButton(
                    icon: Icons.arrow_back_rounded,
                    label: '返回',
                    onTap: () => _sendKey('back'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _RemoteActionButton(
                    icon: Icons.home_rounded,
                    label: '首页',
                    onTap: () => _sendKey('home'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _RemoteActionButton(
                    icon: Icons.menu_rounded,
                    label: '菜单',
                    onTap: () => _sendKey('menu'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _RemoteActionButton(
                    icon: _state.status == RemoteStatus.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    label: _state.status == RemoteStatus.playing ? '暂停' : '播放',
                    onTap: () => _sendKey('playPause'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _RemoteActionButton(
                    icon: Icons.volume_down_rounded,
                    label: '音量-',
                    compact: true,
                    onTap: () => _sendKey('volumeDown'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _RemoteActionButton(
                    icon: Icons.volume_off_rounded,
                    label: '静音',
                    compact: true,
                    onTap: () => _sendKey('mute'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _RemoteActionButton(
                    icon: Icons.volume_up_rounded,
                    label: '音量+',
                    compact: true,
                    onTap: () => _sendKey('volumeUp'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _RemoteActionButton(
                    icon: Icons.keyboard_double_arrow_up_rounded,
                    label: '上翻',
                    compact: true,
                    onTap: () => _sendKey('pageUp'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _RemoteActionButton(
                    icon: Icons.keyboard_double_arrow_down_rounded,
                    label: '下翻',
                    compact: true,
                    onTap: () => _sendKey('pageDown'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Text(
              '一键直达电视页面',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: MaokaiColors.muted,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (index, section) in _tvSections.indexed)
                  FilterChip(
                    showCheckmark: false,
                    selected: activeSection == index,
                    avatar: Icon(
                      section.icon,
                      size: 17,
                      color: activeSection == index
                          ? MaokaiColors.accent
                          : MaokaiColors.muted,
                    ),
                    label: Text(section.label),
                    onSelected: (_) => _sendNavigate(section.id),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _tvMirrorCard(TvScreenState screen) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    decoration: BoxDecoration(
      color: MaokaiColors.panel,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(
        color: screen.textInput
            ? MaokaiColors.accent
            : MaokaiColors.border.withValues(alpha: 0.7),
      ),
    ),
    child: Row(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: MaokaiColors.accent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(
            Icons.tv_rounded,
            color: MaokaiColors.accent,
            size: 20,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      color: MaokaiColors.accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      screen.title ?? '电视已连接',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14.5,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                screen.textInput
                    ? '电视等待输入 · ${screen.textHint ?? '文本框'}'
                    : screen.focused != null
                    ? '当前焦点 · ${screen.focused}'
                    : '手机可直接操控电视界面',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  color: screen.textInput
                      ? MaokaiColors.accent
                      : MaokaiColors.muted,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: '刷新电视首页',
          icon: const Icon(Icons.refresh_rounded, size: 20),
          onPressed: () => _sendNavigate('refresh'),
        ),
      ],
    ),
  );

  Widget _miniPlaybackCard() {
    final playing = _state.status == RemoteStatus.playing;
    return Material(
      color: MaokaiColors.raised,
      borderRadius: BorderRadius.circular(13),
      child: InkWell(
        borderRadius: BorderRadius.circular(13),
        onTap: () => setState(() => _tab = 1),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
          child: Row(
            children: [
              const Icon(
                Icons.movie_filter_rounded,
                color: MaokaiColors.accent,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _state.title ?? '正在播放',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                    ),
                    Text(
                      [
                        castStatusLabel(_state.status),
                        ?_state.subtitle,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: MaokaiColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: playing ? '暂停' : '播放',
                icon: Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: MaokaiColors.accent,
                ),
                onPressed: () => _send('toggle'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _keyboardCard(TvScreenState screen) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: MaokaiColors.panel,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(
        color: screen.textInput
            ? MaokaiColors.accent.withValues(alpha: 0.7)
            : MaokaiColors.border.withValues(alpha: 0.6),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DpadTextField.tv(
          enabled: _tv,
          child: TextField(
            controller: _keyboard,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _sendKeyboard(submit: true),
            decoration: InputDecoration(
              isDense: true,
              hintText: screen.textInput
                  ? '输入文字直接填入电视「${screen.textHint ?? '输入框'}」'
                  : '输入片名在电视搜索，或向电视输入框打字…',
              prefixIcon: const Icon(Icons.keyboard_rounded, size: 20),
              suffixIcon: IconButton(
                tooltip: '发送到电视',
                icon: const Icon(
                  Icons.send_rounded,
                  color: MaokaiColors.accent,
                  size: 20,
                ),
                onPressed: () => _sendKeyboard(submit: true),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ActionChip(
              avatar: const Icon(Icons.search_rounded, size: 16),
              label: const Text('电视搜片'),
              onPressed: () {
                final term = _keyboard.text.trim();
                if (term.isEmpty) {
                  unawaited(_sendNavigate('search'));
                } else {
                  unawaited(_sendNavigate('search', query: term));
                  _keyboard.clear();
                }
              },
            ),
            if (screen.textInput) ...[
              ActionChip(
                avatar: const Icon(Icons.input_rounded, size: 16),
                label: const Text('仅填入'),
                onPressed: () =>
                    _sendKeyboard(submit: false, searchIfIdle: false),
              ),
              ActionChip(
                avatar: const Icon(Icons.backspace_outlined, size: 16),
                label: const Text('退格'),
                onPressed: () => _guard(
                  '退格',
                  () => _cloud.sendTvTextAction(_device.id, 'backspace'),
                ),
              ),
              ActionChip(
                avatar: const Icon(Icons.clear_all_rounded, size: 16),
                label: const Text('清空'),
                onPressed: () => _guard(
                  '清空输入',
                  () => _cloud.sendTvTextAction(_device.id, 'clear'),
                ),
              ),
            ],
          ],
        ),
      ],
    ),
  );

  Widget _dpadCluster() => Center(
    child: SizedBox(
      width: 248,
      height: 248,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: 244,
            height: 244,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: MaokaiColors.panel,
              border: Border.all(
                color: MaokaiColors.border.withValues(alpha: 0.8),
                width: 1.5,
              ),
            ),
          ),
          Positioned(
            top: 8,
            child: _DpadDirectionButton(
              icon: Icons.keyboard_arrow_up_rounded,
              tooltip: '上',
              onPressed: _tv ? () => _sendKey('up') : null,
              onDown: () => _startRepeat('up'),
              onUp: _stopRepeat,
            ),
          ),
          Positioned(
            bottom: 8,
            child: _DpadDirectionButton(
              icon: Icons.keyboard_arrow_down_rounded,
              tooltip: '下',
              onPressed: _tv ? () => _sendKey('down') : null,
              onDown: () => _startRepeat('down'),
              onUp: _stopRepeat,
            ),
          ),
          Positioned(
            left: 8,
            child: _DpadDirectionButton(
              icon: Icons.keyboard_arrow_left_rounded,
              tooltip: '左',
              onPressed: _tv ? () => _sendKey('left') : null,
              onDown: () => _startRepeat('left'),
              onUp: _stopRepeat,
            ),
          ),
          Positioned(
            right: 8,
            child: _DpadDirectionButton(
              icon: Icons.keyboard_arrow_right_rounded,
              tooltip: '右',
              onPressed: _tv ? () => _sendKey('right') : null,
              onDown: () => _startRepeat('right'),
              onUp: _stopRepeat,
            ),
          ),
          Material(
            color: MaokaiColors.accent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => _sendKey('select'),
              onLongPress: () => _sendKey('menu'),
              child: const SizedBox(
                width: 84,
                height: 84,
                child: Center(
                  child: Text(
                    'OK',
                    style: TextStyle(
                      color: MaokaiColors.ink,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _touchpadSurface() {
    const threshold = 42.0;
    return GestureDetector(
      onTap: () => _sendKey('select'),
      onLongPress: () => _sendKey('menu'),
      onPanStart: (_) => _touchAccum = Offset.zero,
      onPanUpdate: (details) {
        _touchAccum += details.delta;
        if (_touchAccum.dx.abs() >= threshold &&
            _touchAccum.dx.abs() >= _touchAccum.dy.abs()) {
          final key = _touchAccum.dx > 0 ? 'right' : 'left';
          _touchAccum = Offset.zero;
          unawaited(_sendKey(key));
        } else if (_touchAccum.dy.abs() >= threshold &&
            _touchAccum.dy.abs() > _touchAccum.dx.abs()) {
          final key = _touchAccum.dy > 0 ? 'down' : 'up';
          _touchAccum = Offset.zero;
          unawaited(_sendKey(key));
        }
      },
      child: Container(
        height: 236,
        decoration: BoxDecoration(
          color: MaokaiColors.panel,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: MaokaiColors.accent.withValues(alpha: 0.35),
            width: 1.5,
          ),
        ),
        child: const Stack(
          children: [
            Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: EdgeInsets.only(top: 10),
                child: Icon(
                  Icons.keyboard_arrow_up_rounded,
                  color: MaokaiColors.muted,
                ),
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.only(bottom: 10),
                child: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  color: MaokaiColors.muted,
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: EdgeInsets.only(left: 10),
                child: Icon(
                  Icons.keyboard_arrow_left_rounded,
                  color: MaokaiColors.muted,
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: EdgeInsets.only(right: 10),
                child: Icon(
                  Icons.keyboard_arrow_right_rounded,
                  color: MaokaiColors.muted,
                ),
              ),
            ),
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.touch_app_rounded,
                    size: 34,
                    color: MaokaiColors.accent,
                  ),
                  SizedBox(height: 8),
                  Text(
                    '滑动移动焦点 · 轻点确认 · 长按菜单',
                    style: TextStyle(color: MaokaiColors.muted, fontSize: 13),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _playbackTab() {
    final state = _state;
    final active = state.active;
    return CastControls(
      key: ValueKey('${_device.id}-playback'),
      state: state,
      detail: [?state.qualityLabel, ?state.engine].join(' · '),
      onSeek: (target) => _send('seek', {'positionMs': target.inMilliseconds}),
      onSkip: (seconds) => _send('seekBy', {'deltaMs': seconds * 1000}),
      onToggle: active ? () => _send('toggle') : null,
      onPrevious: () => _send('previous'),
      onNext: () => _send('next'),
      onVolume: (level) => _send('setVolume', {'volume': level}),
      onStop: active ? () => _send('stop') : null,
      actions: [
        if (active && _supportsFull) ...[
          if (_busyOptions)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: LinearProgressIndicator(),
            ),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              _PlayerControlChip(
                icon: Icons.audiotrack_rounded,
                label: state.audioLabel != null
                    ? '音轨 · ${state.audioLabel}'
                    : '音轨',
                onTap: _pickAudioTrack,
              ),
              _PlayerControlChip(
                icon: Icons.subtitles_outlined,
                label: state.subtitleLabel != null
                    ? '字幕 · ${state.subtitleLabel}'
                    : '字幕',
                onTap: _pickSubtitleTrack,
              ),
              _PlayerControlChip(
                icon: Icons.playlist_play_rounded,
                label: '选集',
                onTap: _pickQueueEpisode,
              ),
              _PlayerControlChip(
                icon: Icons.speed_rounded,
                label: '${state.speed ?? 1.0}× 倍速',
                onTap: _pickSpeed,
              ),
              _PlayerControlChip(
                icon: Icons.aspect_ratio_rounded,
                label: '画面比例',
                onTap: _pickFit,
              ),
              _PlayerControlChip(
                icon: Icons.comment_outlined,
                label: state.danmaku == true ? '弹幕 · 开' : '弹幕 · 关',
                highlighted: state.danmaku == true,
                onTap: () => _send('setDanmaku', {
                  'enabled': !(state.danmaku ?? false),
                }),
              ),
              _PlayerControlChip(
                icon: Icons.bedtime_outlined,
                label: state.sleepLabel != null
                    ? '定时 · ${state.sleepLabel}'
                    : '睡眠定时',
                highlighted: state.sleepLabel != null,
                onTap: _pickSleep,
              ),
              _PlayerControlChip(
                icon: Icons.memory_rounded,
                label: state.engine != null ? '内核 · ${state.engine}' : '切换内核',
                onTap: _pickKernel,
              ),
              _PlayerControlChip(
                icon: Icons.subtitles_off_outlined,
                label: '显隐控制栏',
                onTap: () => _send('toggleControls'),
              ),
            ],
          ),
          const SizedBox(height: 20),
        ],
        if (_canBrowse) ...[
          Center(
            child: FilledButton.tonalIcon(
              onPressed: _openCatalog,
              icon: const Icon(Icons.video_library_outlined),
              label: const Text('浏览电视媒体库'),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (state.settingsVersion == remoteSettingsVersion) ...[
          Center(
            child: OutlinedButton.icon(
              onPressed: _openSettings,
              icon: const Icon(Icons.settings_outlined),
              label: const Text('远程设置（代理与线路）'),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (!active && !_canBrowse) ...[
          const SizedBox(height: 16),
          const Text(
            '在影片详情页点击「投放」，即可在这台设备上播放。',
            textAlign: TextAlign.center,
            style: TextStyle(color: MaokaiColors.muted),
          ),
        ],
      ],
    );
  }

  Widget _browseAndToolsTab() {
    final home = _tvHome;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: RefreshIndicator(
          onRefresh: _loadTvHome,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              if (_canBrowse) ...[
                FilledButton.icon(
                  onPressed: _openCatalog,
                  icon: const Icon(Icons.search_rounded),
                  label: const Text('搜索并浏览电视全部影片'),
                ),
                const SizedBox(height: 16),
              ],
              if (_supportsFull) ...[
                const Text(
                  '电视快捷功能',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: MaokaiColors.muted,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _QuickLaunchChip(
                      icon: Icons.history_rounded,
                      label: '观看历史',
                      onTap: () => _sendNavigate('history'),
                    ),
                    _QuickLaunchChip(
                      icon: Icons.playlist_play_rounded,
                      label: '播放列表',
                      onTap: () => _sendNavigate('playlists'),
                    ),
                    _QuickLaunchChip(
                      icon: Icons.download_done_rounded,
                      label: '离线下载',
                      onTap: () => _sendNavigate('downloads'),
                    ),
                    _QuickLaunchChip(
                      icon: Icons.lan_outlined,
                      label: '网络存储',
                      onTap: () => _sendNavigate('storage'),
                    ),
                    _QuickLaunchChip(
                      icon: Icons.devices_rounded,
                      label: '附近视频',
                      onTap: () => _sendNavigate('nearby'),
                    ),
                    _QuickLaunchChip(
                      icon: Icons.system_update_alt_rounded,
                      label: '检查更新',
                      onTap: () => _sendNavigate('updates'),
                    ),
                    if (_state.settingsVersion == remoteSettingsVersion)
                      _QuickLaunchChip(
                        icon: Icons.tune_rounded,
                        label: '代理与线路',
                        onTap: _openSettings,
                      ),
                  ],
                ),
                const SizedBox(height: 20),
              ],
              if (_canBrowse) ...[
                Row(
                  children: [
                    Text(
                      home?.serverName != null
                          ? '电视媒体库 · ${home!.serverName}'
                          : '电视媒体库推荐',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '刷新电视列表',
                      onPressed: _loadingHome ? null : _loadTvHome,
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                    ),
                  ],
                ),
                if (_loadingHome)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_homeError != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _homeError!,
                            style: const TextStyle(color: MaokaiColors.muted),
                          ),
                        ),
                        TextButton(
                          onPressed: _loadTvHome,
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  )
                else if (home != null) ...[
                  if (home.libraries.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final lib in home.libraries)
                          ActionChip(
                            avatar: const Icon(
                              Icons.video_library_outlined,
                              size: 16,
                              color: MaokaiColors.accent,
                            ),
                            label: Text(lib.name),
                            onPressed: () => _openCatalog(
                              libraryId: lib.id,
                              libraryName: lib.name,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (home.resume.isNotEmpty)
                    _remoteItemSection('继续观看', home.resume),
                  if (home.nextUp.isNotEmpty)
                    _remoteItemSection('接着看', home.nextUp),
                  if (home.latest.isNotEmpty)
                    _remoteItemSection('最近添加', home.latest),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _remoteItemSection(String title, List<EmbyItem> items) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            color: MaokaiColors.muted,
          ),
        ),
      ),
      for (final item in items)
        Card(
          color: MaokaiColors.panel,
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            dense: true,
            title: Text(
              item.seriesName != null && item.type == 'Episode'
                  ? '${item.seriesName} · ${item.name}'
                  : item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: mediaCaption(item).isEmpty
                ? null
                : Text(
                    mediaCaption(item),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: MaokaiColors.muted),
                  ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '在电视打开详情',
                  icon: const Icon(Icons.tv_rounded, size: 20),
                  onPressed: () => _openCatalogDetail(item),
                ),
                if (item.isPlayable && !item.isVirtual)
                  IconButton(
                    tooltip: '在电视播放',
                    icon: const Icon(
                      Icons.play_circle_fill_rounded,
                      color: MaokaiColors.accent,
                      size: 24,
                    ),
                    onPressed: () => _playCatalogItem(item),
                  ),
              ],
            ),
            onTap: () => item.isPlayable && !item.isVirtual
                ? _playCatalogItem(item)
                : _openCatalogDetail(item),
          ),
        ),
      const SizedBox(height: 12),
    ],
  );
}

class _DpadDirectionButton extends StatelessWidget {
  const _DpadDirectionButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    required this.onDown,
    required this.onUp,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final VoidCallback onDown;
  final VoidCallback onUp;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: onPressed != null
        ? IconButton(
            iconSize: 36,
            constraints: const BoxConstraints.tightFor(width: 68, height: 68),
            icon: Icon(icon),
            onPressed: onPressed,
          )
        : GestureDetector(
            onTapDown: (_) => onDown(),
            onTapUp: (_) => onUp(),
            onTapCancel: onUp,
            child: Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              child: SizedBox(
                width: 68,
                height: 68,
                child: Icon(icon, size: 36, color: MaokaiColors.foreground),
              ),
            ),
          ),
  );
}

class _RemoteActionButton extends StatelessWidget {
  const _RemoteActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) => Material(
    color: MaokaiColors.panel,
    borderRadius: BorderRadius.circular(13),
    child: InkWell(
      borderRadius: BorderRadius.circular(13),
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          vertical: compact ? 10 : 12,
          horizontal: 4,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: MaokaiColors.border.withValues(alpha: 0.65),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: compact ? 20 : 22, color: MaokaiColors.foreground),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 11 : 12,
                color: MaokaiColors.muted,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _PlayerControlChip extends StatelessWidget {
  const _PlayerControlChip({
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) => ActionChip(
    backgroundColor: highlighted
        ? MaokaiColors.accent.withValues(alpha: 0.18)
        : MaokaiColors.panel,
    side: BorderSide(
      color: highlighted ? MaokaiColors.accent : MaokaiColors.border,
    ),
    avatar: Icon(
      icon,
      size: 17,
      color: highlighted ? MaokaiColors.accent : MaokaiColors.muted,
    ),
    label: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: highlighted ? MaokaiColors.accent : MaokaiColors.foreground,
        ),
      ),
    ),
    onPressed: onTap,
  );
}

class _QuickLaunchChip extends StatelessWidget {
  const _QuickLaunchChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ActionChip(
    backgroundColor: MaokaiColors.panel,
    avatar: Icon(icon, size: 17, color: MaokaiColors.accent),
    label: Text(label),
    onPressed: onTap,
  );
}

class _TvHomeSnapshot {
  const _TvHomeSnapshot({
    required this.scope,
    this.serverName,
    this.libraries = const [],
    this.resume = const [],
    this.nextUp = const [],
    this.latest = const [],
  });

  final String scope;
  final String? serverName;
  final List<EmbyItem> libraries;
  final List<EmbyItem> resume;
  final List<EmbyItem> nextUp;
  final List<EmbyItem> latest;

  factory _TvHomeSnapshot.fromJson(Map<String, Object?> json) {
    final scope = json['scope'];
    if (scope is! String || scope.isEmpty) {
      throw const RemoteFailure('电视返回了无法识别的首页资料。');
    }
    List<EmbyItem> items(String key) {
      final raw = json[key];
      if (raw is! List) return const [];
      return [
        for (final entry in raw)
          if (entry is Map<String, Object?>) readRemoteCatalogItem(entry),
      ];
    }

    return _TvHomeSnapshot(
      scope: scope,
      serverName: json['serverName'] is String
          ? json['serverName'] as String
          : null,
      libraries: items('libraries'),
      resume: items('resume'),
      nextUp: items('nextUp'),
      latest: items('latest'),
    );
  }
}
