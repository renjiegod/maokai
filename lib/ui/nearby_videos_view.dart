import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../dlna/network.dart';
import '../emby/emby.dart';
import '../nearby/discovery.dart';
import '../nearby/local_video_files.dart';
import '../nearby/pairing.dart';
import '../nearby/share_server.dart';
import '../storage/network_storage.dart';
import '../storage/storage_models.dart';
import 'app_controller.dart';
import 'network_storage_browser.dart';
import 'storage_prompts.dart';
import 'widgets.dart';

typedef _Connected = ({StorageConnection storage, String password});

final _localAccount = EmbyAccount(
  serverId: 'maokai-local',
  userId: 'nearby-video',
  serverName: '附近视频',
  userName: '',
  token: '',
  route: EmbyRoute(baseUri: Uri.parse('http://127.0.0.1')),
  deviceId: '',
);

class NearbyVideosEntry extends StatelessWidget {
  const NearbyVideosEntry({
    super.key,
    required this.controller,
    required this.television,
  });

  final AppController controller;
  final bool television;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: OutlinedButton.icon(
      onPressed: () => Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) =>
              NearbyVideosPage(controller: controller, television: television),
        ),
      ),
      icon: const Icon(Icons.video_library_outlined),
      label: const Text('附近视频'),
    ),
  );
}

class NearbyVideosPage extends StatefulWidget {
  const NearbyVideosPage({
    super.key,
    required this.controller,
    required this.television,
  });

  final AppController controller;
  final bool television;

  @override
  State<NearbyVideosPage> createState() => _NearbyVideosPageState();
}

class _NearbyVideosPageState extends State<NearbyVideosPage> {
  late Future<List<NearbyDevice>> _devices = findNearbyDevices();

  bool get _canShare =>
      !widget.television && (Platform.isMacOS || Platform.isAndroid);

  Future<void> _open([NearbyDevice? device]) async {
    final connected = await showDialog<_Connected>(
      context: context,
      builder: (_) => _ConnectDialog(device: device),
    );
    if (!mounted || connected == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => StorageBrowserPage(
          storage: NetworkStorage(),
          connection: connected.storage,
          sessionPassword: connected.password,
          controller: widget.controller,
          account: _localAccount,
          television: widget.television,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('附近视频'),
      actions: [
        IconButton(
          tooltip: '搜索附近设备',
          onPressed: () => setState(() => _devices = findNearbyDevices()),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: ListView(
        padding: EdgeInsets.all(pageGutter(context, widget.television)),
        children: [
          if (_canShare) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(builder: (_) => const _SharePage()),
                ),
                icon: const Icon(Icons.ios_share_rounded),
                label: const Text('分享本机视频'),
              ),
            ),
            const SizedBox(height: 24),
          ],
          const Text('在同一 Wi-Fi 的 Mac 或 Android 手机上打开 Maokai，选择要分享的视频。'),
          const SizedBox(height: 12),
          FutureBuilder<List<NearbyDevice>>(
            future: _devices,
            builder: (context, snapshot) {
              final scanning = snapshot.connectionState != ConnectionState.done;
              final devices = snapshot.data ?? const <NearbyDevice>[];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (scanning)
                    const LinearProgressIndicator(semanticsLabel: '正在搜索附近设备'),
                  if (!scanning && devices.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('没有找到正在分享的设备。也可以输入共享页面上的地址。'),
                    ),
                  for (final device in devices)
                    ListTile(
                      key: ValueKey(device.endpoint),
                      leading: Icon(
                        device.name == 'Mac'
                            ? Icons.laptop_mac
                            : Icons.smartphone,
                      ),
                      title: Text(device.name),
                      subtitle: Text(device.endpoint),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _open(device),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              autofocus: widget.television,
              onPressed: _open,
              icon: const Icon(Icons.wifi_outlined),
              label: const Text('输入设备地址'),
            ),
          ),
        ],
      ),
    ),
  );
}

class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog({this.device});

  final NearbyDevice? device;

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  final _address = TextEditingController();
  final _code = TextEditingController();
  final _codeFocus = FocusNode();
  bool _connecting = false;
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (_connecting) return;
    final device = widget.device ?? NearbyDevice.fromEndpoint(_address.text);
    if (device == null || _code.text.length != nearbyCodeLength) {
      setState(
        () => _error = device == null
            ? '请输入共享页面上的局域网地址和端口。'
            : '请输入共享页面上的 $nearbyCodeLength 位连接码。',
      );
      return;
    }
    setState(() {
      _error = null;
      _connecting = true;
    });
    try {
      final result = await connectNearby(device, _code.text);
      if (mounted) Navigator.of(context).pop(result);
    } on StorageException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.device?.name ?? '连接附近设备'),
    scrollable: true,
    content: SizedBox(
      width: 410,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.device == null) ...[
            DpadTextField(
              child: TextField(
                controller: _address,
                autofocus: true,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                onEditingComplete: _codeFocus.requestFocus,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '设备地址',
                  hintText: '192.168.1.20:39821',
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          DpadTextField(
            child: TextField(
              controller: _code,
              focusNode: _codeFocus,
              autofocus: widget.device != null,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(nearbyCodeLength),
              ],
              onSubmitted: (_) => _connect(),
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(labelText: '连接码'),
            ),
          ),
          if (_connecting) const LinearProgressIndicator(),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _connect, child: const Text('连接')),
    ],
  );
}

typedef _ActiveShare = ({
  NearbyShareServer server,
  LocalVideoFiles files,
  NearbyAnnouncement? announcement,
});

class _SharePage extends StatefulWidget {
  const _SharePage();

  @override
  State<_SharePage> createState() => _SharePageState();
}

class _SharePageState extends State<_SharePage> {
  _ActiveShare? _active;
  AppLifecycleListener? _lifecycle;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      _lifecycle = AppLifecycleListener(onPause: () => unawaited(_stop()));
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    if (_active case final share?) unawaited(_closeShare(share));
    super.dispose();
  }

  Future<void> _start() async {
    if (_busy || _active != null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final files = LocalVideoFiles();
    NearbyShareServer? server;
    NearbyAnnouncement? announcement;
    try {
      final selected = await files.pick();
      if (selected == null || !mounted) return;
      server = await NearbyShareServer.start(
        selected,
        await LanNetwork.addresses(),
      );
      await files.keepAwake();
      announcement = await NearbyAnnouncement.start(
        port: server.port,
        mac: Platform.isMacOS,
      );
      if (!mounted) return;
      setState(
        () => _active = (
          server: server!,
          files: files,
          announcement: announcement,
        ),
      );
    } on StorageException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? '无法读取所选视频。');
    } on MissingPluginException {
      if (mounted) setState(() => _error = '无法打开系统视频选择器。');
    } finally {
      if (_active == null) {
        try {
          await server?.close();
          await announcement?.close();
        } finally {
          await files.close().catchError((Object _) {});
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  static Future<void> _closeShare(_ActiveShare share) async {
    try {
      await share.server.close();
      await share.announcement?.close();
    } finally {
      await share.files.close();
    }
  }

  Future<void> _stop() async {
    final share = _active;
    if (share == null) return;
    setState(() {
      _active = null;
      _busy = true;
    });
    try {
      await _closeShare(share);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = _active;
    final gutter = pageGutter(context, false);
    return Scaffold(
      appBar: AppBar(title: const Text('分享本机视频')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: EdgeInsets.all(gutter),
          children: [
            if (active == null) ...[
              const Text('选择要分享的视频。电视可在 Maokai 的「附近视频」里打开。'),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _start,
                  icon: const Icon(Icons.video_file_outlined),
                  label: const Text('选择视频并分享'),
                ),
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ] else ...[
              Text('连接码', style: Theme.of(context).textTheme.titleMedium),
              Text(
                active.server.code,
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 8),
              const Text('设备地址'),
              for (final endpoint in active.server.endpoints) Text(endpoint),
              const SizedBox(height: 14),
              const Text('电视播放时，请保持此页面打开。'),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _stop,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('停止共享'),
                ),
              ),
              const SizedBox(height: 14),
              for (final name in active.server.videos)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.video_file_outlined),
                  title: Text(name),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
