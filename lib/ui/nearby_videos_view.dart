import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../nearby/discovery.dart';
import '../nearby/pairing.dart';
import '../nearby/pairing_store.dart';
import '../nearby/share_server.dart';
import '../nearby/sharing.dart';
import '../storage/network_storage.dart';
import '../storage/storage_models.dart';
import 'app_controller.dart';
import 'network_storage_browser.dart';
import 'storage_prompts.dart';
import 'widgets.dart';

typedef _NearbyResults = (List<NearbyDevice>, List<SavedNearbyDevice>);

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
  late Future<_NearbyResults> _devices = _scan();
  NearbySharing get _sharing => ref.read(nearbySharingProvider);
  NearbyPairingStore get _pairings => ref.read(nearbyPairingStoreProvider);

  Future<_NearbyResults> _scan() => (
    findNearbyDevices(exclude: _sharing.active?.server.endpoints ?? const []),
    _readSaved(),
  ).wait;

  void _refresh() => setState(() {
    _devices = _scan();
  });

  Future<List<SavedNearbyDevice>> _readSaved() async {
    try {
      return await _pairings.saved();
    } on Exception {
      return const [];
    }
  }

  Future<void> _forget(String id) async {
    try {
      await _pairings.forget(id);
      if (mounted) _refresh();
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法忘记连接，请重试。')));
      }
    }
  }

  Future<void> _openShare() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            _SharePage(sharing: _sharing, television: widget.television),
      ),
    );
    if (mounted) _refresh();
  }

  Future<void> _open(
    List<SavedNearbyDevice> saved, [
    NearbyDevice? device,
  ]) async {
    final connected = await showDialog<NearbyConnection>(
      context: context,
      builder: (_) => _ConnectDialog(device: device, saved: saved),
    );
    if (!mounted || connected == null) return;
    if (connected.saved case final updated?) {
      try {
        await _pairings.remember(updated);
        if (mounted) _refresh();
      } on Exception {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('已连接，无法保存配对。')));
        }
      }
    }
    if (!mounted) return;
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
          onPressed: _refresh,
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
            FutureBuilder<_NearbyResults>(
              future: _devices,
              builder: (context, snapshot) {
                final scanning =
                    snapshot.connectionState != ConnectionState.done;
                final own =
                    _sharing.active?.server.endpoints ?? const <String>[];
                final (found, saved) =
                    snapshot.data ??
                    (const <NearbyDevice>[], const <SavedNearbyDevice>[]);
                final foundIds = found.map((device) => device.id).toSet();
                final foundEndpoints = found
                    .map((device) => device.endpoint)
                    .toSet();
                final pairedIds = saved.map((item) => item.device.id).toSet();
                final devices = [
                  for (final device in found)
                    if (!own.contains(device.endpoint)) device,
                  for (final item in saved)
                    if (!foundIds.contains(item.device.id) &&
                        !foundEndpoints.contains(item.device.endpoint) &&
                        !own.contains(item.device.endpoint))
                      item.device,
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
                        subtitle: Text(
                          pairedIds.contains(device.id)
                              ? '${device.endpoint} · 已配对'
                              : device.endpoint,
                        ),
                        trailing: pairedIds.contains(device.id)
                            ? IconButton(
                                onPressed: () => _forget(device.id!),
                                tooltip: '忘记连接',
                                icon: const Icon(Icons.link_off_rounded),
                              )
                            : const Icon(Icons.chevron_right_rounded),
                        onTap: () => _open(saved, device),
                      ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      autofocus: widget.television,
                      onPressed: () => _open(saved),
                      icon: const Icon(Icons.wifi_outlined),
                      label: const Text('输入设备地址'),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    ),
  );
}

class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog({required this.saved, this.device});

  final NearbyDevice? device;
  final List<SavedNearbyDevice> saved;

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  final _address = TextEditingController();
  final _code = TextEditingController();
  final _codeFocus = FocusNode();
  NearbyDevice? _codeDevice;
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final device = widget.device;
    if (device == null) return;
    if (widget.saved.isNotEmpty &&
        (device.id == null ||
            widget.saved.any((item) => item.device.id == device.id))) {
      _tryConnect(device);
    } else {
      _codeDevice = device;
    }
  }

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (_connecting) return;
    final code = _codeDevice == null ? null : _code.text;
    final device =
        _codeDevice ??
        widget.device ??
        NearbyDevice.fromEndpoint(_address.text);
    if (device == null || (code != null && code.length != nearbyCodeLength)) {
      setState(
        () => _error = device == null
            ? '请输入共享页面上的局域网地址和端口。'
            : '请输入共享页面上的 $nearbyCodeLength 位连接码。',
      );
      return;
    }
    await _tryConnect(device, code: code);
  }

  Future<void> _tryConnect(NearbyDevice device, {String? code}) async {
    setState(() {
      _error = null;
      _connecting = true;
    });
    try {
      final result = code == null
          ? await resumeNearby(device, widget.saved)
          : await connectNearby(device, code);
      if (!mounted) return;
      if (result == null) {
        setState(() => _codeDevice = device);
        _codeFocus.requestFocus();
      } else {
        Navigator.of(context).pop(result);
      }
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
                enabled: !_connecting,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _connect(),
                onChanged: (_) {
                  if (_codeDevice == null && _error == null) return;
                  setState(() {
                    _codeDevice = null;
                    _code.clear();
                    _error = null;
                  });
                },
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '设备地址',
                  hintText: '192.168.1.20:39821',
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_codeDevice != null)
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
          if (_connecting)
            const LinearProgressIndicator(semanticsLabel: '正在连接'),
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
      FilledButton(
        onPressed: _connecting ? null : _connect,
        child: const Text('连接'),
      ),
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
                if (active.server.deviceId == null)
                  const Text('本次共享只支持连接码，无法保存配对。'),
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
