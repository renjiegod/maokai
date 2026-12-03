import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../storage/network_storage.dart';
import '../storage/storage_client.dart';
import '../storage/storage_models.dart';
import '../storage/storage_repository.dart';
import 'network_storage_view.dart';
import 'theme.dart';
import 'storage_prompts.dart' show DpadTextField;
import 'widgets.dart';

/// Adds or edits a network share. Pops `true` once saved.
class StorageConnectionForm extends StatefulWidget {
  const StorageConnectionForm({
    super.key,
    required this.storage,
    required this.television,
    this.initial,
    this.password,
  });

  final NetworkStorage storage;
  final bool television;
  final StorageConnection? initial;
  final String? password;

  @override
  State<StorageConnectionForm> createState() => _StorageConnectionFormState();
}

class _StorageConnectionFormState extends State<StorageConnectionForm> {
  late StorageProtocol _protocol =
      widget.initial?.protocol ?? widget.storage.protocols.first;
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _host = TextEditingController(text: widget.initial?.host);
  late final _port = TextEditingController(text: _initialPort());
  late final _path = TextEditingController(text: widget.initial?.path);
  late final _username = TextEditingController(text: widget.initial?.username);
  late final _password = TextEditingController(text: widget.password);
  late final _fields = [_name, _host, _port, _path, _username, _password];
  late final _fieldChanges = Listenable.merge(_fields);
  late final Object _initialDraft;
  late bool _https = widget.initial?.https ?? false;
  late bool _anonymous = widget.initial?.anonymous ?? false;
  var _errors = <String, String>{};
  bool _busy = false;
  bool _revealPassword = false;
  bool _confirmingDiscard = false;

  /// The id of the connection, also while a new one is not saved yet.
  late final _id = widget.initial?.id ?? StorageRepository.newId();

  /// The values of the last 测试连接 and the sign-in token it got, which
  /// the connection keeps if it is saved with the same values.
  ({StorageConnection connection, String password, MemoryTokenStore tokens})?
  _tested;

  /// How many AList folder passwords are saved for the edited connection.
  int _folderPasswords = 0;

  @override
  void initState() {
    super.initState();
    _initialDraft = _draft;
    final initial = widget.initial;
    if (initial?.protocol == StorageProtocol.alist) {
      widget.storage.repository
          .folderPasswords(initial!.id)
          .read()
          .then((saved) {
            if (mounted) setState(() => _folderPasswords = saved.length);
          })
          .catchError((Object _) {});
    }
  }

  Future<void> _forgetFolderPasswords() async {
    final initial = widget.initial;
    if (initial == null || _busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('忘记文件夹密码'),
        content: const Text('忘记这个 AList 保存的文件夹访问密码？再打开这些文件夹时需要重新输入。'),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('忘记'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.storage.repository.forgetFolderPasswords(initial.id);
      if (!mounted) return;
      setState(() => _folderPasswords = 0);
      showMessage(context, '已忘记文件夹密码');
    } catch (error, stack) {
      final failure = recordFailure(
        error,
        stack,
        operation: '忘记文件夹密码',
        message: '无法忘记文件夹密码。',
      );
      if (mounted) showFailure(context, failure);
    }
  }

  /// An empty port follows the protocol's default.
  String _initialPort() {
    final initial = widget.initial;
    if (initial == null ||
        initial.port ==
            initial.protocol.defaultPort(https: initial.usesHttps)) {
      return '';
    }
    return '${initial.port}';
  }

  @override
  void dispose() {
    for (final controller in _fields) {
      controller.dispose();
    }
    super.dispose();
  }

  bool get _httpsShown => _protocol.supportsHttps;

  Object get _draft => (
    protocol: _protocol,
    https: _httpsShown && _https,
    anonymous: _anonymous,
    name: _name.text,
    host: _host.text,
    port: _port.text,
    path: _path.text,
    username: _anonymous ? '' : _username.text,
    password: _anonymous ? '' : _password.text,
  );

  Future<void> _confirmDiscard() async {
    if (_busy || _confirmingDiscard || _draft == _initialDraft) return;
    _confirmingDiscard = true;
    try {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('放弃未保存的修改？'),
          content: const Text('离开后，这次修改将丢失。'),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('放弃修改'),
            ),
          ],
        ),
      );
      if (mounted &&
          discard == true &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } finally {
      _confirmingDiscard = false;
    }
  }

  int get _defaultPort => _protocol.defaultPort(https: _httpsShown && _https);

  String get _pathLabel => switch (_protocol) {
    StorageProtocol.smb => '共享名称',
    StorageProtocol.ftp => '起始目录',
    _ => '路径',
  };

  String get _pathHint => switch (_protocol) {
    StorageProtocol.webdav => '服务器的 WebDAV 路径，例如 /dav',
    StorageProtocol.alist => '通常留空；AList 部署在子路径时填写，例如 /alist',
    StorageProtocol.ftp => '留空从根目录开始，例如 /share',
    StorageProtocol.smb => '例如 Movies，也可以写 Movies/电影',
  };

  String get _anonymousLabel => switch (_protocol) {
    StorageProtocol.alist => '游客访问（不登录）',
    StorageProtocol.ftp => '匿名登录',
    StorageProtocol.smb => '来宾访问',
    StorageProtocol.webdav => '无需登录',
  };

  /// Splits an address pasted as a URL into the form's fields.
  void _absorbAddress() {
    final text = _host.text.trim();
    if (!text.contains('://')) {
      _host.text = text;
      return;
    }
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) return;
    final scheme = uri.scheme.toLowerCase();
    _protocol = switch (scheme) {
      'ftp' => StorageProtocol.ftp,
      'smb' when widget.storage.smbSupported => StorageProtocol.smb,
      'http' ||
      'https' ||
      'dav' ||
      'davs' when _protocol != StorageProtocol.alist => StorageProtocol.webdav,
      _ => _protocol,
    };
    if (scheme == 'https' || scheme == 'davs') _https = true;
    if (scheme == 'http' || scheme == 'dav') _https = false;
    _host.text = uri.host;
    if (uri.hasPort) _port.text = '${uri.port}';
    if (uri.path.length > 1 && _path.text.trim().isEmpty) {
      _path.text = Uri.decodeFull(uri.path);
    }
    final user = uri.userInfo.split(':').first;
    if (user.isNotEmpty && _username.text.trim().isEmpty) {
      _username.text = Uri.decodeComponent(user);
    }
  }

  Map<String, String> _validate() {
    final errors = <String, String>{};
    final host = _host.text.trim();
    if (host.isEmpty) {
      errors['host'] = '请输入地址';
    } else if (RegExp(r'[\s/?#@\\]').hasMatch(host) ||
        hasControlCharacters(host)) {
      errors['host'] = '只填写 IP 地址或域名，例如 192.168.1.10';
    }
    final port = _port.text.trim();
    if (port.isNotEmpty) {
      final value = int.tryParse(port);
      if (value == null || value < 1 || value > 65535) {
        errors['port'] = '端口应为 1 到 65535';
      }
    }
    if (_protocol == StorageProtocol.smb &&
        storageSegments(_path.text).isEmpty) {
      errors['path'] = '请输入共享名称';
    }
    if (!_anonymous && _username.text.trim().isEmpty) {
      errors['username'] = '请输入用户名，或打开“$_anonymousLabel”';
    }
    for (final (key, controller) in [
      ('name', _name),
      ('path', _path),
      ('username', _username),
      ('password', _password),
    ]) {
      if (hasControlCharacters(controller.text)) {
        errors[key] = '包含不支持的字符';
      }
    }
    return errors;
  }

  StorageConnection _connection() {
    final path = _path.text.trim();
    return StorageConnection(
      id: _id,
      name: _name.text.trim(),
      protocol: _protocol,
      host: _host.text.trim(),
      port: int.tryParse(_port.text.trim()) ?? _defaultPort,
      path: path.isEmpty ? '' : normalizeStoragePath(path),
      https: _httpsShown && _https,
      anonymous: _anonymous,
      username: _anonymous ? '' : _username.text.trim(),
      pinned: widget.initial?.pinned ?? false,
    );
  }

  bool _check() {
    setState(() {
      _absorbAddress();
      _errors = _validate();
    });
    return _errors.isEmpty;
  }

  Future<void> _test() async {
    if (_busy || !_check()) return;
    if (!widget.television) FocusManager.instance.primaryFocus?.unfocus();
    final connection = _connection();
    final password = _anonymous ? null : _password.text;
    final tokens = MemoryTokenStore();
    _tested = (
      connection: connection,
      password: password ?? '',
      tokens: tokens,
    );
    await showStorageTest(
      context,
      (prompts) => testStorageConnection(
        widget.storage,
        connection,
        password,
        prompts: prompts,
        tokens: tokens,
      ),
    );
  }

  Future<void> _save() async {
    if (_busy || !_check()) return;
    setState(() => _busy = true);
    final connection = _connection();
    final password = _anonymous ? '' : _password.text;
    final tested = _tested;
    final repository = widget.storage.repository;
    try {
      await repository.save(connection, password: password);
      // The first open goes on with the sign-in of a test of these values,
      // e.g. without asking for another two-step code.
      final token = tested?.tokens.token;
      if (token != null &&
          tested!.password == password &&
          tested.connection.sameAccount(connection)) {
        await repository.tokens(connection.id).save(token);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error, stack) {
      final failure = recordFailure(
        error,
        stack,
        operation: '保存网络存储',
        message: '无法保存网络存储。',
      );
      if (!mounted) return;
      setState(() => _busy = false);
      showFailure(context, failure);
    }
  }

  void _select(StorageProtocol protocol) => setState(() {
    _protocol = protocol;
    _errors = {};
  });

  @override
  Widget build(BuildContext context) {
    final protocols = {...widget.storage.protocols, _protocol}.toList()
      ..sort((a, b) => a.index - b.index);
    final gap = SizedBox(height: widget.television ? 14 : 12);
    return ListenableBuilder(
      listenable: _fieldChanges,
      builder: (context, child) => PopScope<bool>(
        canPop: !_busy && _draft == _initialDraft,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_confirmDiscard());
        },
        child: child!,
      ),
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.initial == null ? '添加网络存储' : '编辑网络存储'),
        ),
        body: SafeArea(
          top: false,
          child: FocusTraversalGroup(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: pageGutter(context, widget.television),
                vertical: 18,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        '类型',
                        style: TextStyle(color: MaokaiColors.muted),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final protocol in protocols)
                            ChoiceChip(
                              autofocus:
                                  widget.television && protocol == _protocol,
                              avatar: Icon(
                                storageProtocolIcon(protocol),
                                size: 18,
                              ),
                              label: Text(protocol.label),
                              selected: protocol == _protocol,
                              onSelected: _busy
                                  ? null
                                  : (_) => _select(protocol),
                            ),
                        ],
                      ),
                      if (!widget.storage.smbSupported) ...[
                        const SizedBox(height: 8),
                        const Text(
                          desktopSmbHint,
                          style: TextStyle(
                            color: MaokaiColors.muted,
                            fontSize: 12,
                            height: 1.45,
                          ),
                        ),
                      ],
                      const SizedBox(height: 18),
                      _field('name', _name, '名称', hint: '例如 家里的 NAS（可选）'),
                      gap,
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 3,
                            child: _field(
                              'host',
                              _host,
                              '地址',
                              hint: 'IP 地址或域名',
                              keyboard: TextInputType.url,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _field(
                              'port',
                              _port,
                              '端口',
                              hint: '$_defaultPort',
                              keyboard: TextInputType.number,
                              formatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(5),
                              ],
                            ),
                          ),
                        ],
                      ),
                      gap,
                      _field('path', _path, _pathLabel, hint: _pathHint),
                      if (_httpsShown)
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('使用 HTTPS'),
                          value: _https,
                          onChanged: _busy
                              ? null
                              : (value) => setState(() => _https = value),
                        ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(_anonymousLabel),
                        value: _anonymous,
                        onChanged: _busy
                            ? null
                            : (value) => setState(() {
                                _anonymous = value;
                                _errors.remove('username');
                              }),
                      ),
                      if (!_anonymous) ...[
                        _field(
                          'username',
                          _username,
                          '用户名',
                          hint: _protocol == StorageProtocol.smb
                              ? '域账号写成 域\\用户名'
                              : null,
                        ),
                        gap,
                        _field('password', _password, '密码', secret: true),
                      ],
                      if (_protocol == StorageProtocol.alist &&
                          _folderPasswords > 0) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '已保存 $_folderPasswords 个文件夹的访问密码',
                                style: const TextStyle(
                                  color: MaokaiColors.muted,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _forgetFolderPasswords,
                              icon: const Icon(Icons.lock_reset_rounded),
                              label: const Text('忘记文件夹密码'),
                            ),
                          ],
                        ),
                      ],
                      if (_protocol == StorageProtocol.smb) ...[
                        const SizedBox(height: 10),
                        const Text(
                          '支持 SMB 2 和 SMB 3。共享名称是 NAS 上共享文件夹的名字，不含服务器地址。',
                          style: TextStyle(
                            color: MaokaiColors.muted,
                            fontSize: 12,
                            height: 1.45,
                          ),
                        ),
                      ],
                      const SizedBox(height: 22),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _test,
                            icon: const Icon(Icons.network_check_rounded),
                            label: const Text('测试连接'),
                          ),
                          FilledButton.icon(
                            onPressed: _busy ? null : _save,
                            icon: const Icon(Icons.check_rounded),
                            label: const Text('保存'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _changed(String key) {
    if (_errors.containsKey(key)) setState(() => _errors.remove(key));
  }

  Widget _field(
    String key,
    TextEditingController controller,
    String label, {
    String? hint,
    bool secret = false,
    TextInputType? keyboard,
    List<TextInputFormatter>? formatters,
  }) {
    final error = _errors[key];
    if (widget.television) {
      return FocusCard(
        television: true,
        label: label,
        onTap: _busy
            ? null
            : () async {
                final value = await showDialog<String>(
                  context: context,
                  builder: (_) => _TvTextEditor(
                    label: label,
                    initial: controller.text,
                    hint: hint,
                    secret: secret,
                    keyboard: keyboard,
                    formatters: formatters,
                  ),
                );
                if (!mounted || value == null) return;
                setState(() {
                  controller.text = value;
                  _errors.remove(key);
                  if (key == 'host') _absorbAddress();
                });
              },
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            errorText: error,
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
      obscureText: secret && !_revealPassword,
      enableSuggestions: !secret,
      autocorrect: false,
      keyboardType: keyboard,
      inputFormatters: formatters,
      textInputAction: TextInputAction.next,
      onChanged: (_) => _changed(key),
      onEditingComplete: key == 'host'
          ? () {
              setState(_absorbAddress);
              FocusScope.of(context).nextFocus();
            }
          : null,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        errorText: error,
        errorMaxLines: 2,
        suffixIcon: secret
            ? IconButton(
                tooltip: _revealPassword ? '隐藏密码' : '显示密码',
                onPressed: () =>
                    setState(() => _revealPassword = !_revealPassword),
                icon: Icon(
                  _revealPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
              )
            : null,
      ),
    );
  }
}

/// Edits one field in a dialog, so TV remotes never get stuck in a text
/// field.
class _TvTextEditor extends StatefulWidget {
  const _TvTextEditor({
    required this.label,
    required this.initial,
    required this.hint,
    required this.secret,
    required this.keyboard,
    required this.formatters,
  });

  final String label;
  final String initial;
  final String? hint;
  final bool secret;
  final TextInputType? keyboard;
  final List<TextInputFormatter>? formatters;

  @override
  State<_TvTextEditor> createState() => _TvTextEditorState();
}

class _TvTextEditorState extends State<_TvTextEditor> {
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
          inputFormatters: widget.formatters,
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
