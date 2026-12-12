import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../cloud/remote.dart';
import '../dlna/cast_session.dart';
import '../dlna/receiver_settings.dart';
import '../dlna/renderer_client.dart';
import '../dlna/renderer_service.dart';
import '../dlna/upnp.dart';
import '../emby/emby.dart';
import 'app_controller.dart';
import 'theme.dart';
import 'storage_prompts.dart' show DpadTextField;
import 'widgets.dart';

String _clock(Duration value) {
  final hours = value.inHours;
  final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
}

String _modeTitle(DlnaCastMode mode) => switch (mode) {
  DlnaCastMode.automatic => '自动',
  DlnaCastMode.relay => '本机转发',
  DlnaCastMode.localTranscode => '本机转码',
  DlnaCastMode.serverCompatible => 'Emby 兼容模式',
};

typedef DlnaCastTarget = ({UpnpDevice device, DlnaCastMode mode});

class _CastModeTile extends StatelessWidget {
  const _CastModeTile({required this.mode, required this.onChanged});

  final DlnaCastMode mode;
  final ValueChanged<DlnaCastMode?>? onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
    title: const Text('投屏方式'),
    subtitle: Text(switch (mode) {
      DlnaCastMode.automatic => '根据线路选择直连或转发',
      DlnaCastMode.relay => '由本机拉流，通过局域网转发给电视',
      DlnaCastMode.localTranscode => '本机实时转为 H.264/AAC，最高 720p',
      DlnaCastMode.serverCompatible => '由 Emby 提供电视兼容的视频流',
    }),
    trailing: DropdownButton<DlnaCastMode>(
      value: mode,
      items: [
        for (final option in DlnaCastMode.values)
          DropdownMenuItem(value: option, child: Text(_modeTitle(option))),
      ],
      onChanged: onChanged,
    ),
  );
}

/// Live list of DLNA renderers; scans when shown.
class DlnaDeviceList extends StatefulWidget {
  const DlnaDeviceList({super.key, required this.onPick});

  final ValueChanged<DlnaCastTarget> onPick;

  @override
  State<DlnaDeviceList> createState() => _DlnaDeviceListState();
}

class _DlnaDeviceListState extends State<DlnaDeviceList> {
  DlnaDiscovery get _discovery => DlnaDiscovery.instance;
  var _mode = DlnaCastMode.automatic;

  @override
  void initState() {
    super.initState();
    _discovery.ignoreUdn = () {
      final service = DlnaRendererService.instance;
      return service.running ? service.udn : null;
    };
    unawaited(_discovery.scan());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _discovery,
    builder: (context, _) {
      final devices = _discovery.renderers;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            title: const Text('DLNA 设备'),
            subtitle: const Text('同一局域网内的电视、盒子和播放器'),
            trailing: _discovery.scanning
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : IconButton(
                    tooltip: '重新搜索',
                    onPressed: () => unawaited(_discovery.scan()),
                    icon: const Icon(Icons.refresh_rounded),
                  ),
          ),
          if (devices.isNotEmpty)
            _CastModeTile(
              mode: _mode,
              onChanged: (mode) {
                if (mode != null) setState(() => _mode = mode);
              },
            ),
          for (final device in devices)
            ListTile(
              leading: const Icon(Icons.tv_rounded),
              title: Text(device.friendlyName),
              subtitle: Text(
                [
                  ?device.manufacturer,
                  ?device.modelName,
                  device.location.host,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => widget.onPick((device: device, mode: _mode)),
            ),
          if (devices.isEmpty && !_discovery.scanning)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                _discovery.error ??
                    '没有找到 DLNA 设备。请确认电视已开机、开启了投屏（DLNA/DMR），并与本机连接同一个 Wi-Fi。',
                style: const TextStyle(color: MaokaiColors.muted),
              ),
            ),
        ],
      );
    },
  );
}

Future<DlnaCastTarget?> pickDlnaRenderer(BuildContext context) =>
    showModalBottomSheet<DlnaCastTarget>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: DlnaDeviceList(
            onPick: (target) => Navigator.of(context).pop(target),
          ),
        ),
      ),
    );

/// Starts casting [item] to [device] and opens the cast controls.
Future<void> castToDlna(
  BuildContext context, {
  required AppController controller,
  required EmbyAccount account,
  required EmbyItem item,
  required UpnpDevice device,
  DlnaCastMode mode = DlnaCastMode.automatic,
  List<EmbyItem> queue = const [],
  Duration? start,
}) async {
  final navigator = Navigator.of(context);
  var episodes = queue;
  final seriesId = item.seriesId;
  if (episodes.isEmpty && seriesId != null) {
    try {
      episodes = await controller.api.episodes(account, seriesId);
    } on EmbyException {
      // The title can still be cast without its episode list.
    }
  }
  final settings = controller.playback;
  final session = DlnaCastSession(
    api: controller.api,
    store: controller.store,
    account: account,
    device: device,
    item: item,
    queue: episodes,
    autoNext: settings.autoplay,
    bitrate: settings.bitrate,
    mode: mode,
  );
  await DlnaCasting.instance.start(session, start: start);
  await navigator.push<void>(
    MaterialPageRoute(builder: (_) => const DlnaCastPage()),
  );
}

/// Controls the running DLNA cast.
class DlnaCastPage extends StatefulWidget {
  const DlnaCastPage({super.key});

  @override
  State<DlnaCastPage> createState() => _DlnaCastPageState();
}

class _DlnaCastPageState extends State<DlnaCastPage> {
  double? _drag;
  double? _volume;

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on RemoteFailure catch (failure) {
      if (mounted) showMessage(context, failure.message);
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: 'DLNA 投屏控制');
      if (mounted) showFailure(context, failure);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: DlnaCasting.instance,
    builder: (context, _) {
      final session = DlnaCasting.instance.session;
      return Scaffold(
        appBar: AppBar(title: Text(session?.device.friendlyName ?? 'DLNA 投屏')),
        body: SafeArea(
          child: session == null
              ? const PageMessage(
                  icon: Icons.cast_rounded,
                  title: '没有在投屏',
                  description: '在影片详情页点击「投放」，选择 DLNA 设备。',
                )
              : _panel(context, session),
        ),
      );
    },
  );

  Widget _panel(BuildContext context, DlnaCastSession session) {
    final phase = session.phase;
    final duration = session.duration;
    final max = duration.inMilliseconds.toDouble();
    final value = (_drag ?? session.position.inMilliseconds.toDouble()).clamp(
      0.0,
      max > 0 ? max : 0.0,
    );
    final playing = phase == CastPhase.playing;
    final ready =
        phase == CastPhase.playing ||
        phase == CastPhase.paused ||
        phase == CastPhase.buffering;
    final item = session.item;
    final season = item.seasonNumber;
    final episode = item.episodeNumber;
    final error = session.error;
    final status = switch (phase) {
      CastPhase.connecting => '正在连接',
      CastPhase.loading => '正在加载',
      CastPhase.buffering => '缓冲中',
      CastPhase.playing => '正在播放',
      CastPhase.paused => '已暂停',
      CastPhase.ended => '已播完',
      CastPhase.stopped => '已停止',
      CastPhase.error => '出错了',
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 24, 22, 28),
      children: [
        Text(
          item.name,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 6),
        Text(
          [
            ?item.seriesName,
            if (season != null && episode != null)
              'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}',
            status,
            if (session.plan != null &&
                session.mode == DlnaCastMode.localTranscode)
              '本机转码'
            else if (session.plan != null)
              session.transcoding ? 'Emby 转码' : '原画',
            if (session.viaRelay && session.mode != DlnaCastMode.localTranscode)
              '经本机转发',
          ].join(' · '),
          textAlign: TextAlign.center,
          style: const TextStyle(color: MaokaiColors.muted),
        ),
        if (phase == CastPhase.loading || phase == CastPhase.connecting) ...[
          const SizedBox(height: 24),
          const Center(child: CircularProgressIndicator()),
        ],
        if (error != null) ...[
          const SizedBox(height: 20),
          Text(error.message, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              FilledButton(
                onPressed: () => _run(session.retry),
                child: const Text('重试'),
              ),
              FailureDetailsButton(failure: error),
            ],
          ),
        ],
        const SizedBox(height: 24),
        if (max > 0) ...[
          Slider(
            value: value,
            max: max,
            onChanged: ready ? (next) => setState(() => _drag = next) : null,
            onChangeEnd: ready
                ? (next) {
                    setState(() => _drag = null);
                    unawaited(
                      _run(
                        () =>
                            session.seek(Duration(milliseconds: next.round())),
                      ),
                    );
                  }
                : null,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_clock(Duration(milliseconds: value.round()))),
                Text(_clock(duration)),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              tooltip: '上一集',
              iconSize: 30,
              onPressed: session.hasPrevious
                  ? () => _run(session.previous)
                  : null,
              icon: const Icon(Icons.skip_previous_rounded),
            ),
            IconButton(
              tooltip: '后退 10 秒',
              iconSize: 30,
              onPressed: ready
                  ? () => _run(
                      () => session.seek(
                        session.position - const Duration(seconds: 10),
                      ),
                    )
                  : null,
              icon: const Icon(Icons.replay_10_rounded),
            ),
            IconButton.filled(
              tooltip: playing ? '暂停' : '播放',
              iconSize: 44,
              onPressed: phase == CastPhase.stopped
                  ? null
                  : () => _run(session.toggle),
              icon: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              ),
            ),
            IconButton(
              tooltip: '前进 30 秒',
              iconSize: 30,
              onPressed: ready
                  ? () => _run(
                      () => session.seek(
                        session.position + const Duration(seconds: 30),
                      ),
                    )
                  : null,
              icon: const Icon(Icons.forward_30_rounded),
            ),
            IconButton(
              tooltip: '下一集',
              iconSize: 30,
              onPressed: session.hasNext ? () => _run(session.next) : null,
              icon: const Icon(Icons.skip_next_rounded),
            ),
          ],
        ),
        if (session.volume != null) ...[
          const SizedBox(height: 18),
          Row(
            children: [
              const Icon(Icons.volume_down_rounded),
              Expanded(
                child: Slider(
                  value: (_volume ?? session.volume!.toDouble()).clamp(0, 100),
                  max: 100,
                  divisions: 50,
                  onChanged: (next) => setState(() => _volume = next),
                  onChangeEnd: (next) {
                    setState(() => _volume = null);
                    unawaited(_run(() => session.setVolume(next.round())));
                  },
                ),
              ),
              const Icon(Icons.volume_up_rounded),
            ],
          ),
        ],
        const SizedBox(height: 12),
        _CastModeTile(
          mode: session.mode,
          onChanged: phase == CastPhase.loading || phase == CastPhase.connecting
              ? null
              : (value) {
                  if (value != null) {
                    unawaited(_run(() => session.setMode(value)));
                  }
                },
        ),
        const SizedBox(height: 12),
        Center(
          child: OutlinedButton.icon(
            onPressed: () async {
              await _run(DlnaCasting.instance.end);
              if (context.mounted) Navigator.of(context).maybePop();
            },
            icon: const Icon(Icons.stop_rounded),
            label: const Text('停止投屏'),
          ),
        ),
        if (session.viaRelay) ...[
          const SizedBox(height: 16),
          const Text(
            '电视通过局域网向本机取流。投屏期间请保持 Maokai 在前台运行。',
            textAlign: TextAlign.center,
            style: TextStyle(color: MaokaiColors.muted),
          ),
        ],
      ],
    );
  }
}

/// Shows "投屏中" while a DLNA cast runs, opening its controls.
class DlnaCastShortcut extends StatelessWidget {
  const DlnaCastShortcut({super.key, this.floating = false});

  final bool floating;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: DlnaCasting.instance,
    builder: (context, _) {
      final session = DlnaCasting.instance.session;
      if (session == null || !session.active) return const SizedBox.shrink();
      void open() => Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: (_) => const DlnaCastPage()));
      if (floating) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: FloatingActionButton.small(
            heroTag: 'maokai-dlna',
            tooltip: '投屏到 ${session.device.friendlyName}',
            onPressed: open,
            child: const Icon(Icons.cast_connected_rounded),
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: OutlinedButton.icon(
          onPressed: open,
          icon: const Icon(Icons.cast_connected_rounded),
          label: Text('投屏中 · ${session.device.friendlyName}'),
        ),
      );
    },
  );
}

/// Settings entries for receiving DLNA casts on this device.
class DlnaReceiverSection extends StatelessWidget {
  const DlnaReceiverSection({super.key});

  Future<void> _rename(BuildContext context) async {
    final settings = DlnaReceiverSettings.instance;
    final input = TextEditingController(text: settings.name);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('投屏设备名称'),
        content: DpadTextField(
          child: TextField(
            controller: input,
            autofocus: true,
            maxLength: 60,
            onSubmitted: (text) => Navigator.of(context).pop(text),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(input.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    input.dispose();
    if (value != null) await settings.rename(value);
  }

  @override
  Widget build(BuildContext context) {
    final settings = DlnaReceiverSettings.instance;
    final service = DlnaRendererService.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([settings, service]),
      builder: (context, _) => Column(
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('接收 DLNA 投屏'),
            subtitle: Text(
              service.error ??
                  (settings.enabled && service.running
                      ? '手机上的视频 App 可投屏到「${settings.name}」'
                      : '让同一局域网的手机把视频投到这台设备上播放'),
            ),
            value: settings.enabled,
            onChanged: (value) => unawaited(settings.setEnabled(value)),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('投屏设备名称'),
            subtitle: Text(settings.name),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _rename(context),
          ),
        ],
      ),
    );
  }
}
