import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../cloud/remote.dart';
import '../emby/models.dart';
import '../nearby/discovery.dart';
import '../nearby/pairing.dart';
import '../nearby/pairing_store.dart';
import '../nearby/proxy_sharing.dart';
import '../network/global_proxy.dart';
import '../storage/storage_models.dart';
import 'tv_field_editor.dart';
import 'widgets.dart';

String proxyConnectionLabel(ProxyConnection state) => switch (state) {
  ProxyConnection.disabled => '已关闭',
  ProxyConnection.checking => '正在检测',
  ProxyConnection.reachable => '已连接',
  ProxyConnection.reconnecting => '自动重连中',
};

class GlobalProxyEntry extends StatelessWidget {
  const GlobalProxyEntry({
    super.key,
    required this.television,
    this.enabled = true,
  });

  final bool television;
  final bool enabled;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([globalProxy, globalProxy.connection]),
    builder: (context, _) {
      final proxy = globalProxy.active;
      final device = globalProxy.device;
      final target = device != null
          ? nearbyProxyLabel(device.device)
          : proxy == null
          ? null
          : '${proxy.host}:${proxy.port}';
      final status = proxyConnectionLabel(globalProxy.connection.value);
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.lan_outlined),
        title: const Text('全局 HTTP 代理'),
        subtitle: Text(target == null ? status : '$target · $status'),
        trailing: const Icon(Icons.chevron_right_rounded),
        enabled: enabled,
        onTap: !enabled
            ? null
            : () {
                final revision = globalProxy.settingsRevision;
                final initial = globalProxy.configured;
                Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => GlobalProxyPage(
                      television: television,
                      initial: initial,
                      enabled: globalProxy.active != null,
                      initialDevice: device,
                      allowNearby: true,
                      onSave: (proxy, enabled, _, device) => globalProxy.save(
                        proxy,
                        enabled: enabled,
                        device: device,
                        expectedRevision: revision,
                      ),
                    ),
                  ),
                );
              },
      );
    },
  );
}

class GlobalProxyPage extends StatefulWidget {
  const GlobalProxyPage({
    super.key,
    required this.television,
    required this.initial,
    required this.enabled,
    required this.onSave,
    this.storedCredentials = false,
    this.deviceName,
    this.initialDevice,
    this.allowNearby = false,
    this.remoteNearbyName,
  });

  final bool television;
  final EmbyProxy? initial;
  final bool enabled;
  final bool storedCredentials;
  final String? deviceName;
  final SavedNearbyDevice? initialDevice;
  final bool allowNearby;
  final String? remoteNearbyName;
  final Future<void> Function(
    EmbyProxy? proxy,
    bool enabled,
    bool keepCredentials,
    SavedNearbyDevice? device,
  )
  onSave;

  @override
  State<GlobalProxyPage> createState() => _GlobalProxyPageState();
}

class _GlobalProxyPageState extends State<GlobalProxyPage> {
  late final _host = TextEditingController(text: widget.initial?.host);
  late final _port = TextEditingController(
    text: widget.initial?.port.toString(),
  );
  late final _user = TextEditingController(text: widget.initial?.username);
  late final _password = TextEditingController(text: widget.initial?.password);
  late bool _enabled = widget.enabled;
  late bool _keepCredentials = widget.storedCredentials;
  late SavedNearbyDevice? _device = widget.initialDevice;
  late int? _nearbyPort = widget.initial?.port;
  bool _discovering = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final field in [_host, _port, _user, _password]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final proxy = _enabled
          ? EmbyProxy(
              host: _device?.device.address.address ?? _host.text.trim(),
              port:
                  (_device == null
                      ? int.tryParse(_port.text.trim())
                      : _nearbyPort) ??
                  0,
              username: _user.text.trim().isEmpty ? null : _user.text.trim(),
              password: _password.text.isEmpty ? null : _password.text,
            )
          : widget.initial;
      if (_enabled && proxy != null) {
        if (_keepCredentials) {
          proxy.validate();
        } else {
          httpProxyDirective(proxy);
        }
      }
      await widget.onSave(
        proxy,
        _enabled,
        _keepCredentials,
        _enabled ? _device : widget.initialDevice,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = switch (error) {
            EmbyException(:final message) ||
            RemoteFailure(:final message) => message,
            _ => '无法保存全局代理，请重试。',
          };
        });
      }
    }
  }

  Future<void> _chooseNearby() async {
    setState(() {
      _discovering = true;
      _error = null;
    });
    try {
      final devices = (await findNearbyDevices(proxy: true))
          .where((device) => device.id != null)
          .toList();
      if (!mounted) return;
      if (devices.isEmpty) {
        setState(() => _error = '未找到代理设备。请确认在同一局域网，且电脑已开启代理地址共享。');
        return;
      }
      final device = await showDialog<NearbyDevice>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('选择附近代理设备'),
          children: [
            for (final (index, device) in devices.indexed)
              TextButton(
                autofocus: index == 0 && widget.television,
                onPressed: () => Navigator.pop(context, device),
                child: Text(
                  '${nearbyProxyLabel(device)} · ${device.address.address}',
                ),
              ),
          ],
        ),
      );
      if (!mounted || device == null || device.id == _device?.device.id) return;
      final pair = await showDialog<PairedNearbyProxy>(
        context: context,
        builder: (_) =>
            _ProxyApprovalDialog(device: device, television: widget.television),
      );
      if (!mounted || pair == null) return;
      setState(() {
        _device = pair.saved;
        _nearbyPort = pair.port;
        _user.clear();
        _password.clear();
      });
    } on StorageException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on IOException {
      if (mounted) setState(() => _error = '无法搜索代理设备，请检查局域网连接后重试。');
    } on OSError {
      if (mounted) setState(() => _error = '无法搜索代理设备，请检查局域网连接后重试。');
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  Widget _field(
    TextEditingController field,
    String label, {
    String? hint,
    bool secret = false,
    bool number = false,
  }) {
    final keyboard = number ? TextInputType.number : null;
    final filters = number ? [FilteringTextInputFormatter.digitsOnly] : null;
    final decoration = InputDecoration(labelText: label, hintText: hint);
    if (!widget.television) {
      return TextField(
        controller: field,
        enabled: !_saving,
        keyboardType: keyboard,
        inputFormatters: filters,
        obscureText: secret,
        enableSuggestions: !secret,
        autocorrect: false,
        decoration: decoration,
      );
    }
    return FocusCard(
      television: true,
      onTap: _saving
          ? null
          : () async {
              final value = await showDialog<String>(
                context: context,
                builder: (_) => TvFieldEditor(
                  label: label,
                  initial: field.text,
                  hint: hint,
                  secret: secret,
                  keyboard: keyboard,
                  inputFormatters: filters,
                ),
              );
              if (mounted && value != null) setState(() => field.text = value);
            },
      child: InputDecorator(
        decoration: decoration.copyWith(
          suffixIcon: const Icon(Icons.edit_outlined),
        ),
        child: Text(
          field.text.isEmpty
              ? hint ?? '按确定输入'
              : secret
              ? '••••••••'
              : field.text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.deviceName == null
            ? '全局 HTTP 代理'
            : '${widget.deviceName} · 全局 HTTP 代理',
      ),
    ),
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: FocusTraversalGroup(
              policy: LineTraversalPolicy(startOfLine: true),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 14,
                children: [
                  SwitchListTile(
                    autofocus: widget.television,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('启用全局代理'),
                    subtitle: const Text('任意 Emby 线路、测速、播放和更新均使用此代理。'),
                    value: _enabled,
                    onChanged: _saving
                        ? null
                        : (enabled) => setState(() => _enabled = enabled),
                  ),
                  if (_enabled) ...[
                    if (widget.allowNearby)
                      OutlinedButton(
                        onPressed: _saving || _discovering
                            ? null
                            : _chooseNearby,
                        child: Text(_discovering ? '正在搜索附近代理设备…' : '选择附近代理设备'),
                      ),
                    if (_device case final device?) ...[
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(nearbyProxyLabel(device.device)),
                        subtitle: Text(
                          '${device.device.address.address}:$_nearbyPort · 电脑退出 Maokai 后仍可使用代理。换址时请打开电脑上的 Maokai。',
                        ),
                      ),
                      TextButton(
                        onPressed: _saving || _discovering
                            ? null
                            : () => setState(() {
                                _device = null;
                                _user.clear();
                                _password.clear();
                              }),
                        child: const Text('改用手动地址'),
                      ),
                    ] else ...[
                      if (widget.remoteNearbyName case final name?)
                        Text('附近设备 $name。修改主机或端口会改用手动地址。'),
                      _field(_host, '代理主机', hint: '电脑的局域网 IP 或主机名'),
                      _field(_port, 'HTTP 或 Mixed 端口', number: true),
                    ],
                    if (widget.storedCredentials)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('沿用目标设备的代理认证'),
                        subtitle: const Text('代理地址变更时，关闭此项并填写新认证。'),
                        value: _keepCredentials,
                        onChanged: _saving
                            ? null
                            : (keep) => setState(() => _keepCredentials = keep),
                      ),
                    if (!_keepCredentials) ...[
                      _field(_user, '代理用户名（选填）'),
                      _field(_password, '代理密码（选填）', secret: true),
                    ],
                  ],
                  if (_error case final error?)
                    Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      onPressed: _saving || _discovering ? null : _save,
                      child: Text(_saving ? '正在保存…' : '保存'),
                    ),
                  ),
                  if (widget.allowNearby &&
                      (Platform.isMacOS || Platform.isWindows))
                    const _ProxySharingPanel(),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _ProxyApprovalDialog extends StatefulWidget {
  const _ProxyApprovalDialog({required this.device, required this.television});

  final NearbyDevice device;
  final bool television;

  @override
  State<_ProxyApprovalDialog> createState() => _ProxyApprovalDialogState();
}

class _ProxyApprovalDialogState extends State<_ProxyApprovalDialog> {
  final _client = HttpClient();
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    try {
      final pair = await pairNearbyProxy(
        widget.device,
        kind: NearbyDeviceKind.current(television: widget.television),
        client: _client,
      );
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(pair);
      }
    } on StorageException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  @override
  void dispose() {
    _client.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(nearbyProxyLabel(widget.device)),
    content: Text(_error ?? '请在共享电脑的「全局 HTTP 代理 → 共享本机代理地址」下，点这次连接请求的「允许」。'),
    actions: [
      TextButton(
        autofocus: widget.television,
        onPressed: () => Navigator.of(context).pop(),
        child: Text(_error == null ? '取消' : '关闭'),
      ),
    ],
  );
}

class _ProxySharingPanel extends StatelessWidget {
  const _ProxySharingPanel();

  Future<void> _setPort(
    BuildContext context,
    NearbyProxySharing sharing,
  ) async {
    final value = await showDialog<String>(
      context: context,
      builder: (_) => TvFieldEditor(
        label: '本机代理的 HTTP 或 Mixed 端口',
        initial: '${sharing.port ?? 7890}',
        hint: null,
        secret: false,
        keyboard: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      ),
    );
    if (value == null || !context.mounted) return;
    final port = int.tryParse(value);
    if (port == null || port < 1 || port > 65535) {
      showMessage(context, '请输入 1 到 65535 范围内的端口。');
      return;
    }
    await _savePort(context, sharing, port);
  }

  Future<void> _savePort(
    BuildContext context,
    NearbyProxySharing sharing,
    int? port,
  ) async {
    try {
      await sharing.setPort(port);
    } on Exception {
      if (context.mounted) showMessage(context, '无法保存代理地址共享设置。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final sharing = NearbyProxySharing.instance;
    return ListenableBuilder(
      listenable: sharing,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('共享本机代理地址'),
            subtitle: const Text('请先在代理软件里允许局域网连接。关闭共享后，已配对设备仍可使用原地址。'),
            value: sharing.port != null,
            onChanged: !sharing.loaded
                ? null
                : (enabled) => enabled
                      ? _setPort(context, sharing)
                      : _savePort(context, sharing, null),
          ),
          if (sharing.port case final port?)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('端口 $port'),
              subtitle: Text(sharing.online ? sharing.name! : '正在等待可用的局域网连接'),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () => _setPort(context, sharing),
            ),
          for (final request in sharing.requests)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${request.kind.label} 请求使用代理'),
              subtitle: Text(request.address.address),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  TextButton(
                    onPressed: () => sharing.decide(request, allowed: false),
                    child: const Text('拒绝'),
                  ),
                  FilledButton(
                    onPressed: () => sharing.decide(request, allowed: true),
                    child: const Text('允许'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
