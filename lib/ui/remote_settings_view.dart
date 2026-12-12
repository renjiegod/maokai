import 'package:material_ui/material_ui.dart';

import '../cloud/cloud_controller.dart';
import '../cloud/remote.dart';
import '../cloud/remote_settings.dart';
import '../network/global_proxy.dart';
import 'global_proxy_view.dart';
import 'widgets.dart';

class RemoteSettingsPage extends StatefulWidget {
  const RemoteSettingsPage({
    super.key,
    required this.cloud,
    required this.deviceId,
    required this.deviceName,
  });

  final CloudController cloud;
  final String deviceId;
  final String deviceName;

  @override
  State<RemoteSettingsPage> createState() => _RemoteSettingsPageState();
}

class _RemoteSettingsPageState extends State<RemoteSettingsPage> {
  late Future<RemoteDeviceSettings> _settings = _read();
  RemoteProxySettings? _updatedProxy;
  String? _selectedRoute;
  bool _switching = false;
  bool get _television => widget.cloud.kind == 'tv';

  Future<RemoteDeviceSettings> _read() async => RemoteDeviceSettings.fromJson(
    await widget.cloud.requestSettings(
      widget.deviceId,
      DeviceSettingsCommand.getDeviceSettings,
    ),
  );

  void _refresh() => setState(() {
    _updatedProxy = null;
    _selectedRoute = null;
    _settings = _read();
  });

  Future<void> _editProxy(RemoteProxySettings initial) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => GlobalProxyPage(
          television: _television,
          deviceName: widget.deviceName,
          initial: initial.configured,
          enabled: initial.enabled,
          storedCredentials: initial.hasCredentials,
          remoteNearbyName: initial.nearbyName,
          onSave: (proxy, enabled, keepCredentials, _) async {
            final result = await widget.cloud.requestSettings(
              widget.deviceId,
              DeviceSettingsCommand.setDeviceProxy,
              {
                'revision': initial.revision,
                'enabled': enabled,
                if (enabled && proxy != null) ...{
                  'host': proxy.host,
                  'port': proxy.port,
                  'keepCredentials': keepCredentials,
                  if (!keepCredentials) ...{
                    'username': ?proxy.username,
                    'password': ?proxy.password,
                  },
                },
              },
            );
            if (mounted) {
              setState(
                () => _updatedProxy = RemoteProxySettings.fromJson(
                  result['proxy'],
                ),
              );
            }
          },
        ),
      ),
    );
    if (saved == true && mounted) {
      showMessage(context, '已在${widget.deviceName}保存代理设置。');
    }
  }

  Future<void> _selectRoute(
    RemoteDeviceSettings settings,
    RemoteRoute route,
  ) async {
    if (_switching) return;
    setState(() => _switching = true);
    try {
      final result = await widget.cloud.requestSettings(
        widget.deviceId,
        DeviceSettingsCommand.setDeviceRoute,
        {
          'account': settings.account,
          'fromRoute': _selectedRoute ?? settings.activeRoute,
          'route': route.id,
        },
      );
      if (result['activeRoute'] != route.id) {
        throw const RemoteFailure('目标设备未确认线路切换。');
      }
      if (!mounted) return;
      setState(() => _selectedRoute = route.id);
      showMessage(context, '已在${widget.deviceName}切换线路。');
    } catch (error) {
      if (mounted) {
        showMessage(
          context,
          error is RemoteFailure ? error.message : '无法切换目标设备的线路。',
        );
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text('${widget.deviceName} · 远程设置'),
      actions: [
        IconButton(
          onPressed: _switching ? null : _refresh,
          icon: const Icon(Icons.refresh_rounded),
          tooltip: '刷新设备设置',
        ),
      ],
    ),
    body: SafeArea(
      child: FutureBuilder(
        future: _settings,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final settings = snapshot.data;
          if (settings == null) {
            return PageMessage(
              icon: Icons.settings_remote_rounded,
              title: '无法读取设备设置',
              description: switch (snapshot.error) {
                RemoteFailure(:final message) => message,
                _ => '请确认目标设备在线后重试。',
              },
              action: FilledButton(
                onPressed: _refresh,
                autofocus: _television,
                child: const Text('重试'),
              ),
            );
          }
          return ListenableBuilder(
            listenable: widget.cloud,
            builder: (context, _) => _panel(settings),
          );
        },
      ),
    ),
  );

  Widget _panel(RemoteDeviceSettings settings) {
    final device = widget.cloud.peers[widget.deviceId];
    final proxy = _updatedProxy ?? settings.proxy;
    final address = proxy.configured;
    final reported = device?.state?.proxyConnection;
    final reportedConnection = ProxyConnection.values.asNameMap()[reported];
    final status = proxy.enabled
        ? proxyConnectionLabel(
            reportedConnection == ProxyConnection.disabled
                ? proxy.connection
                : reportedConnection ?? proxy.connection,
          )
        : proxyConnectionLabel(ProxyConnection.disabled);
    final selected = _selectedRoute ?? settings.activeRoute;
    final enabled = !_switching && device != null;
    return ListView(
      padding: EdgeInsets.symmetric(
        horizontal: pageGutter(context, _television),
        vertical: 20,
      ),
      children: [
        if (device == null)
          const ListTile(
            leading: Icon(Icons.wifi_off_rounded),
            title: Text('设备已离线'),
          ),
        ListTile(
          autofocus: _television,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.lan_outlined),
          title: const Text('全局 HTTP 代理'),
          subtitle: Text(
            proxy.enabled && address != null
                ? '${proxy.nearbyName ?? '${address.host}:${address.port}'} · $status'
                : status,
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: enabled ? () => _editProxy(proxy) : null,
        ),
        const Divider(),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Emby 线路'),
          subtitle: Text(
            [
              settings.server ?? '目标设备尚未连接 Emby',
              if (proxy.enabled) '流量经全局代理',
            ].join(' · '),
          ),
        ),
        for (final route in settings.routes)
          ListTile(
            contentPadding: EdgeInsets.zero,
            selected: selected == route.id,
            leading: Icon(
              route.proxyAddress == null ? Icons.language : Icons.lan_outlined,
            ),
            title: Text(
              route.address,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              route.proxyAddress == null
                  ? '直连'
                  : 'HTTP 代理 · ${route.proxyAddress}',
            ),
            trailing: selected == route.id
                ? const Icon(Icons.check_rounded, semanticLabel: '当前线路')
                : null,
            onTap: enabled && selected != route.id
                ? () => _selectRoute(settings, route)
                : null,
          ),
      ],
    );
  }
}
