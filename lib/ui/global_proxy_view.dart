import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../cloud/remote.dart';
import '../emby/models.dart';
import '../network/global_proxy.dart';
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
      final status = proxyConnectionLabel(globalProxy.connection.value);
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.lan_outlined),
        title: const Text('全局 HTTP 代理'),
        subtitle: Text(
          proxy == null ? status : '${proxy.host}:${proxy.port} · $status',
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
        enabled: enabled,
        onTap: !enabled
            ? null
            : () {
                final revision = globalProxy.revision;
                final initial = globalProxy.configured;
                Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => GlobalProxyPage(
                      television: television,
                      initial: initial,
                      enabled: proxy != null,
                      onSave: (proxy, enabled, _) => globalProxy.save(
                        proxy,
                        enabled: enabled,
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
  });

  final bool television;
  final EmbyProxy? initial;
  final bool enabled;
  final bool storedCredentials;
  final String? deviceName;
  final Future<void> Function(
    EmbyProxy? proxy,
    bool enabled,
    bool keepCredentials,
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
              host: _host.text.trim(),
              port: int.tryParse(_port.text.trim()) ?? 0,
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
      await widget.onSave(proxy, _enabled, _keepCredentials);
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
                    _field(_host, '代理主机', hint: '电脑的局域网 IP'),
                    _field(_port, 'HTTP 或 Mixed 端口', number: true),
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
                      onPressed: _saving ? null : _save,
                      child: Text(_saving ? '正在保存…' : '保存'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
