import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../nearby/discovery.dart';
import '../nearby/pairing.dart';
import '../nearby/share_server.dart';
import '../nearby/sharing.dart';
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

class NearbyVideosPage extends ConsumerStatefulWidget {
  const NearbyVideosPage({
    super.key,
    required this.controller,
    required this.television,
  });

  final AppController controller;
  final bool television;

  @override
  ConsumerState<NearbyVideosPage> createState() => _NearbyVideosPageState();
}

class _NearbyVideosPageState extends ConsumerState<NearbyVideosPage> {
  late Future<List<NearbyDevice>> _devices = _scan();
  NearbySharing get _sharing => ref.read(nearbySharingProvider);

  Future<List<NearbyDevice>> _scan() =>
      findNearbyDevices(exclude: _sharing.active?.server.endpoints ?? const []);

  Future<void> _openShare() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            _SharePage(sharing: _sharing, television: widget.television),
      ),
    );
    if (mounted) setState(() => _devices = _scan());
  }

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
          onPressed: () => setState(() => _devices = _scan()),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: _sharing,
        builder: (context, _) => ListView(
          padding: EdgeInsets.all(pageGutter(context, widget.television)),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: _openShare,
                icon: const Icon(Icons.ios_share_rounded),
                label: Text(_sharing.active == null ? '分享本机视频' : '本机共享中'),
              ),
            ),
            const SizedBox(height: 24),
            const Text('选择同一 Wi-Fi 上正在共享视频的 Maokai 设备。'),
            const SizedBox(height: 12),
            FutureBuilder<List<NearbyDevice>>(
              future: _devices,
              builder: (context, snapshot) {
                final scanning =
                    snapshot.connectionState != ConnectionState.done;
                final own =
                    _sharing.active?.server.endpoints ?? const <String>[];
                final devices = [
                  for (final device in snapshot.data ?? const <NearbyDevice>[])
                    if (!own.contains(device.endpoint)) device,
                ];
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
                        leading: Icon(switch (device.name) {
                          'Mac' => Icons.laptop_mac,
                          'Windows' => Icons.computer_outlined,
                          'Android TV' => Icons.tv_outlined,
                          _ => Icons.smartphone,
                        }),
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

class _SharePage extends StatelessWidget {
  const _SharePage({required this.sharing, required this.television});

  final NearbySharing sharing;
  final bool television;

  bool get _canPickFiles =>
      !television && (Platform.isMacOS || Platform.isAndroid);

  Future<int?> _chooseMediaFolder(
    BuildContext context,
    List<({int id, String path})> folders,
  ) {
    if (!context.mounted) return Future.value();
    return showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('选择视频文件夹'),
        content: SizedBox(
          width: 460,
          height: 300,
          child: ListView.builder(
            itemCount: folders.length,
            itemBuilder: (context, index) {
              final folder = folders[index];
              return ListTile(
                autofocus: index == 0,
                leading: const Icon(Icons.folder_outlined),
                title: Text(folder.path),
                onTap: () => Navigator.of(context).pop(folder.id),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sharing,
    builder: (context, _) {
      final active = sharing.active;
      return Scaffold(
        appBar: AppBar(title: const Text('分享本机视频')),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: EdgeInsets.all(pageGutter(context, television)),
            children: [
              if (active == null) ...[
                const Text('选择要在局域网共享的视频文件夹（含子文件夹）。'),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      autofocus: television,
                      onPressed: () => sharing.start(
                        chooseFolder: (folders) =>
                            _chooseMediaFolder(context, folders),
                      ),
                      icon: const Icon(Icons.folder_open_outlined),
                      label: const Text('选择文件夹并分享'),
                    ),
                    if (_canPickFiles)
                      OutlinedButton.icon(
                        onPressed: sharing.start,
                        icon: const Icon(Icons.video_file_outlined),
                        label: const Text('选择视频并分享'),
                      ),
                  ],
                ),
                if (sharing.busy) const LinearProgressIndicator(),
                if (sharing.error case final error?)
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
                Text(
                  '正在共享 · ${active.name}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                Text('连接码', style: Theme.of(context).textTheme.titleMedium),
                Text(
                  active.server.code,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 8),
                const Text('设备地址'),
                for (final endpoint in active.server.endpoints) Text(endpoint),
                const SizedBox(height: 14),
                const Text('保持 Maokai 打开即可继续共享。你可以返回浏览其他设备。'),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    autofocus: television,
                    onPressed: sharing.stop,
                    icon: const Icon(Icons.stop_circle_outlined),
                    label: const Text('停止共享'),
                  ),
                ),
                if (active.selectedVideos.isNotEmpty)
                  const SizedBox(height: 14),
                for (final name in active.selectedVideos)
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
    },
  );
}
