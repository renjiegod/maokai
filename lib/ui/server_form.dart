import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../cloud/cloud_sync.dart';
import '../diagnostics.dart';
import '../emby/emby.dart';
import 'app_controller.dart';
import 'cloud_view.dart';
import 'nearby_videos_view.dart';
import 'storage_prompts.dart' show DpadTextField;
import 'theme.dart';
import 'update_view.dart';
import 'widgets.dart';

class ServerFormPage extends StatefulWidget {
  const ServerFormPage({
    super.key,
    required this.controller,
    required this.television,
    this.initial = false,
    this.existingAccount,
  });

  final AppController controller;
  final bool television;
  final bool initial;
  final EmbyAccount? existingAccount;

  @override
  State<ServerFormPage> createState() => _ServerFormPageState();
}

class _ServerFormPageState extends State<ServerFormPage> {
  final _address = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _proxyHost = TextEditingController();
  final _proxyPort = TextEditingController();
  final _proxyUser = TextEditingController();
  final _proxyPassword = TextEditingController();
  bool _useProxy = false;
  bool _busy = false;
  String? _notice;
  AppDiagnostic? _failure;

  bool get _routeOnly => widget.existingAccount != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingAccount;
    if (existing != null) {
      _address.text = existing.route.baseUri.toString();
    }
  }

  @override
  void dispose() {
    for (final entry in [
      _address,
      _username,
      _password,
      _proxyHost,
      _proxyPort,
      _proxyUser,
      _proxyPassword,
    ]) {
      entry.dispose();
    }
    super.dispose();
  }

  EmbyProxy? _proxy() {
    if (!_useProxy) return null;
    final host = _proxyHost.text.trim();
    final port = int.tryParse(_proxyPort.text);
    if (host.isEmpty ||
        host.contains('://') ||
        host.contains('/') ||
        host.contains('@') ||
        RegExp(r'\s').hasMatch(host)) {
      throw const EmbyException(
        EmbyErrorKind.invalidInput,
        '请填写电脑的局域网 IP 或主机名。',
      );
    }
    if (port == null || port < 1 || port > 65535) {
      throw const EmbyException(
        EmbyErrorKind.invalidInput,
        '请填写 Clash 显示的 HTTP 或 Mixed 端口。',
      );
    }
    final username = _proxyUser.text.trim();
    final password = _proxyPassword.text;
    if (username.isEmpty && password.isNotEmpty) {
      throw const EmbyException(EmbyErrorKind.invalidInput, '请填写代理用户名。');
    }
    return EmbyProxy(
      host: host,
      port: port,
      username: username.isEmpty ? null : username,
      password: username.isEmpty ? null : password,
    );
  }

  /// Fills the form with a server saved on another device of the Maokai account.
  void _applySynced(SyncedServer server) {
    final route = server.routes.first;
    setState(() {
      _address.text = route.baseUri;
      _username.text = server.userName;
      _password.clear();
      _useProxy = route.proxyHost != null;
      _proxyHost.text = route.proxyHost ?? '';
      _proxyPort.text = route.proxyPort?.toString() ?? '';
      _proxyUser.text = route.proxyUsername ?? '';
      _proxyPassword.text = route.proxyPassword ?? '';
      _failure = null;
      _notice = '已填入 ${server.name}，请输入 Emby 密码后登录。';
    });
  }

  void _clearNotice(String _) {
    if (_notice != null || _failure != null) {
      setState(() {
        _notice = null;
        _failure = null;
      });
    }
  }

  Future<void> _submit({required bool test}) async {
    if (_busy) return;
    final address = _address.text.trim();
    final username = _username.text.trim();
    final password = _password.text;
    setState(() {
      _busy = true;
      _notice = null;
      _failure = null;
    });
    var operation = test ? '测试 Emby 连接' : '登录 Emby';
    try {
      if (address.isEmpty) {
        throw const EmbyException(
          EmbyErrorKind.invalidInput,
          '请填写 Emby 服务器地址。',
        );
      }
      if (!test && !_routeOnly && username.isEmpty) {
        throw const EmbyException(EmbyErrorKind.invalidInput, '请填写 Emby 用户名。');
      }
      final server = await widget.controller.api.probe(
        address,
        proxy: _proxy(),
      );
      final account = widget.existingAccount;
      if (account != null && server.id != account.serverId) {
        throw const EmbyException(
          EmbyErrorKind.wrongServer,
          '此地址属于另一个 Emby 服务器。请将它添加为新账号。',
        );
      }
      if (test) {
        if (mounted) {
          setState(
            () => _notice = '已连接 ${server.name} · Emby ${server.version}',
          );
        }
        return;
      }
      if (account != null) {
        operation = '保存并切换 Emby 线路';
        await widget.controller.store.saveRoute(account, server);
        await widget.controller.select(account.withRoute(server.route));
      } else {
        await widget.controller.signIn(
          server,
          username: username,
          password: password,
        );
      }
      if (mounted && !widget.initial) {
        setState(() => _busy = false);
        Navigator.of(context).pop(true);
      }
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: operation);
      if (mounted) {
        setState(() => _failure = failure);
      }
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    bool secret = false,
    bool first = false,
    TextInputType? keyboard,
    List<TextInputFormatter>? inputFormatters,
    VoidCallback? onComplete,
  }) {
    if (widget.television) {
      return FocusCard(
        television: true,
        autofocus: first,
        onTap: _busy
            ? null
            : () async {
                final value = await showDialog<String>(
                  context: context,
                  builder: (_) => _TvFieldEditor(
                    label: label,
                    initial: controller.text,
                    hint: hint,
                    secret: secret,
                    keyboard: keyboard,
                    inputFormatters: inputFormatters,
                  ),
                );
                if (mounted && value != null) {
                  setState(() {
                    controller.text = value;
                    _notice = null;
                    _failure = null;
                  });
                }
              },
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            suffixIcon: const Icon(Icons.edit_outlined, size: 20),
          ),
          child: Text(
            controller.text.isEmpty
                ? hint ?? '按确定输入'
                : secret
                ? '••••••••'
                : controller.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: controller.text.isEmpty
                  ? MaokaiColors.muted
                  : MaokaiColors.foreground,
            ),
          ),
        ),
      );
    }
    return TextField(
      controller: controller,
      enabled: !_busy,
      obscureText: secret,
      enableSuggestions: !secret,
      autocorrect: false,
      keyboardType: keyboard,
      inputFormatters: inputFormatters,
      textInputAction: onComplete == null
          ? TextInputAction.next
          : TextInputAction.done,
      onChanged: _clearNotice,
      onSubmitted: (_) => onComplete?.call(),
      decoration: InputDecoration(labelText: label, hintText: hint),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = _routeOnly ? '添加连接线路' : '连接 Emby';
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: widget.initial ? null : AppBar(title: Text(title)),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final wide = bounds.maxWidth >= 850;
              return SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: widget.television
                      ? 48
                      : wide
                      ? 38
                      : 18,
                  vertical: wide ? 34 : 24,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1020),
                    child: FocusTraversalGroup(
                      child: Flex(
                        direction: wide ? Axis.horizontal : Axis.vertical,
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: wide
                            ? CrossAxisAlignment.start
                            : CrossAxisAlignment.center,
                        children: [
                          if (wide && widget.initial)
                            const Expanded(child: _ConnectionIntro()),
                          if (wide && widget.initial) const SizedBox(width: 38),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: wide ? 480 : 520,
                            ),
                            child: _fields(context, title, wide),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _fields(BuildContext context, String title, bool wide) => Material(
    color: MaokaiColors.panel,
    shape: RoundedRectangleBorder(
      side: const BorderSide(color: MaokaiColors.border),
      borderRadius: BorderRadius.circular(20),
    ),
    // Down from the last field or switch goes to 登录, the first button,
    // rather than to whichever button sits nearest the middle.
    child: FocusTraversalGroup(
      policy: LineTraversalPolicy(startOfLine: true),
      child: Padding(
        padding: EdgeInsets.all(wide ? 26 : 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.initial && !wide) ...[
              const MaokaiMark(),
              const SizedBox(height: 25),
            ],
            Text(title, style: Theme.of(context).textTheme.headlineMedium),
            if (widget.initial) ...[
              const UpdateEntry(),
              NearbyVideosEntry(
                controller: widget.controller,
                television: widget.television,
              ),
              if (!widget.television)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => openRemoteDevices(context, false),
                    icon: const Icon(Icons.settings_remote_rounded),
                    label: const Text('遥控其他设备'),
                  ),
                ),
            ],
            if (_routeOnly) ...[
              const SizedBox(height: 9),
              Text(
                '为 ${widget.existingAccount!.serverName} 保存另一个访问地址或代理。',
                style: const TextStyle(color: MaokaiColors.muted),
              ),
            ],
            if (!_routeOnly)
              CloudServerPicker(
                television: widget.television,
                onPick: _applySynced,
              ),
            const SizedBox(height: 24),
            _field(
              _address,
              '服务器地址',
              hint: 'https://emby.example.com',
              first: true,
              keyboard: TextInputType.url,
            ),
            if (!_routeOnly) ...[
              const SizedBox(height: 13),
              _field(_username, 'Emby 用户名'),
              const SizedBox(height: 13),
              _field(
                _password,
                'Emby 密码',
                secret: true,
                onComplete: () => _submit(test: false),
              ),
            ],
            const SizedBox(height: 14),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('使用 HTTP 代理'),
              subtitle: const Text('通过电脑上的 Clash 连接此服务器'),
              value: _useProxy,
              onChanged: (value) {
                if (_busy) return;
                setState(() {
                  _useProxy = value;
                  _notice = null;
                  _failure = null;
                });
              },
            ),
            if (_useProxy) ...[
              const SizedBox(height: 10),
              _field(_proxyHost, '电脑局域网 IP', hint: '192.168.1.20'),
              const SizedBox(height: 13),
              _field(
                _proxyPort,
                'HTTP 或 Mixed 端口',
                keyboard: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              ),
              const SizedBox(height: 13),
              _field(_proxyUser, '代理用户名（选填）'),
              const SizedBox(height: 13),
              _field(
                _proxyPassword,
                '代理密码（选填）',
                secret: true,
                onComplete: () => _submit(test: false),
              ),
            ],
            if (_notice != null || _failure != null) ...[
              const SizedBox(height: 14),
              Semantics(
                liveRegion: true,
                child: Text(
                  _failure?.message ?? _notice!,
                  style: TextStyle(
                    color: _failure != null
                        ? Theme.of(context).colorScheme.error
                        : MaokaiColors.accent,
                  ),
                ),
              ),
              if (_failure case final failure?)
                Align(
                  alignment: Alignment.centerLeft,
                  child: FailureDetailsButton(failure: failure),
                ),
            ],
            const SizedBox(height: 20),
            if (_busy) const LinearProgressIndicator(),
            if (_busy) const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                // The buttons stay enabled while busy, so that a TV remote
                // keeps its place on them; _submit ignores presses meanwhile.
                FilledButton.icon(
                  onPressed: () => _submit(test: false),
                  icon: Icon(
                    _routeOnly
                        ? Icons.route_outlined
                        : Icons.arrow_forward_rounded,
                  ),
                  label: Text(_routeOnly ? '保存并切换' : '登录'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _submit(test: true),
                  icon: const Icon(Icons.wifi_find_rounded),
                  label: const Text('测试连接'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class _TvFieldEditor extends StatefulWidget {
  const _TvFieldEditor({
    required this.label,
    required this.initial,
    required this.hint,
    required this.secret,
    required this.keyboard,
    required this.inputFormatters,
  });

  final String label;
  final String initial;
  final String? hint;
  final bool secret;
  final TextInputType? keyboard;
  final List<TextInputFormatter>? inputFormatters;

  @override
  State<_TvFieldEditor> createState() => _TvFieldEditorState();
}

class _TvFieldEditorState extends State<_TvFieldEditor> {
  late final _input = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _accept() => Navigator.of(context).pop(_input.text);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.label),
    content: SizedBox(
      width: 440,
      // Once Back hides the keyboard, down reaches 取消 and 完成.
      child: DpadTextField(
        child: TextField(
          controller: _input,
          autofocus: true,
          obscureText: widget.secret,
          enableSuggestions: !widget.secret,
          autocorrect: false,
          keyboardType: widget.keyboard,
          inputFormatters: widget.inputFormatters,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _accept(),
          decoration: InputDecoration(hintText: widget.hint),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _accept, child: const Text('完成')),
    ],
  );
}

class _ConnectionIntro extends StatelessWidget {
  const _ConnectionIntro();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 30),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const MaokaiMark(),
        const SizedBox(height: 52),
        Text(
          '你的 Emby\n媒体库',
          style: Theme.of(context).textTheme.displaySmall
              ?.copyWith(height: 1.22, fontSize: 51),
        ),
        const SizedBox(height: 16),
        const Text(
          '登录后同步电影收藏、剧集和观看进度。',
          style: TextStyle(
            color: MaokaiColors.muted,
            fontSize: 17,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 36),
        const _ConnectionGraphic(),
      ],
    ),
  );
}

class _ConnectionGraphic extends StatelessWidget {
  const _ConnectionGraphic();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _symbol(Icons.storage_rounded),
        _line(),
        _symbol(Icons.connected_tv_outlined, highlighted: true),
        _line(),
        _symbol(Icons.phone_android_rounded),
      ],
    ),
  );

  Widget _line() => Container(width: 24, height: 1, color: MaokaiColors.border);

  Widget _symbol(IconData icon, {bool highlighted = false}) => Container(
    width: 50,
    height: 50,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: highlighted ? MaokaiColors.accent : MaokaiColors.panel,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(
        color: highlighted ? MaokaiColors.accent : MaokaiColors.border,
      ),
    ),
    child: Icon(
      icon,
      color: highlighted ? MaokaiColors.ink : MaokaiColors.muted,
      size: 22,
    ),
  );
}
