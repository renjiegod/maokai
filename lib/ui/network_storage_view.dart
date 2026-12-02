import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import '../storage/network_storage.dart';
import '../storage/storage_client.dart';
import '../storage/storage_models.dart';
import 'app_controller.dart';
import 'network_storage_browser.dart';
import 'network_storage_form.dart';
import 'storage_prompts.dart';
import 'theme.dart';
import 'widgets.dart';

final networkStorageProvider = Provider<NetworkStorage>(
  (ref) => NetworkStorage(),
);

/// Opens the saved network shares.
Future<void> openNetworkStorage(
  BuildContext context, {
  required EmbyAccount account,
  required bool television,
}) {
  final container = ProviderScope.containerOf(context, listen: false);
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => NetworkStoragePage(
        storage: container.read(networkStorageProvider),
        controller: container.read(appControllerProvider),
        account: account,
        television: television,
      ),
    ),
  );
}

/// The 网络存储 tile at the top of the 媒体库 page. It needs nothing from
/// Emby, so it stays usable when the libraries fail to load.
class NetworkStorageEntry extends StatelessWidget {
  const NetworkStorageEntry({
    super.key,
    required this.account,
    required this.television,
  });

  final EmbyAccount account;
  final bool television;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: FocusCard(
      television: television,
      label: '网络存储',
      onTap: () => unawaited(
        openNetworkStorage(context, account: account, television: television),
      ),
      child: Container(
        constraints: const BoxConstraints(minHeight: 54, maxWidth: 360),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        color: MaokaiColors.panel,
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lan_outlined, color: MaokaiColors.accent, size: 20),
            SizedBox(width: 9),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('网络存储'),
                  SizedBox(height: 2),
                  Text(
                    '播放 NAS 和网盘里的视频',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: MaokaiColors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            SizedBox(width: 7),
            Icon(
              Icons.arrow_forward_ios_rounded,
              color: MaokaiColors.muted,
              size: 11,
            ),
          ],
        ),
      ),
    ),
  );
}

IconData storageProtocolIcon(StorageProtocol protocol) => switch (protocol) {
  StorageProtocol.webdav => Icons.cloud_outlined,
  StorageProtocol.alist => Icons.folder_copy_outlined,
  StorageProtocol.ftp => Icons.dns_outlined,
  StorageProtocol.smb => Icons.lan_outlined,
};

const desktopSmbHint =
    '电脑版暂不支持 SMB。可以先在系统中挂载共享（macOS：访达 → 前往 → 连接服务器；'
    'Windows：映射网络驱动器），或在 NAS 上开启 WebDAV 或 FTP 后在这里添加。';

/// Lists the root of [connection] and describes the result for people.
/// [prompts] answers what the share asks for while signing in; the time
/// spent answering does not count towards [limit]. The sign-in token, if
/// any, goes to [tokens].
Future<String> testStorageConnection(
  NetworkStorage storage,
  StorageConnection connection,
  String? password, {
  StoragePrompts? prompts,
  StorageTokenStore? tokens,
  Duration limit = const Duration(seconds: 40),
}) async {
  final timed = _TimedPrompts(prompts);
  final client = storage.connect(
    connection,
    password,
    prompts: timed,
    tokens: tokens,
  );
  try {
    final entries = await timed.limit(client.list('/'), limit);
    final folders = entries.where((entry) => entry.isDirectory).length;
    final videos = entries.where((entry) => entry.isVideo).length;
    return '连接成功。根目录有 $folders 个文件夹、$videos 个视频。';
  } on StorageFolderLocked {
    // Signing in worked; the password is asked for when the share opens.
    return '连接成功。根目录设置了访问密码，打开时输入。';
  } finally {
    unawaited(client.close().catchError((Object _) {}));
  }
}

/// Passes questions on to [_prompts] and keeps the time spent answering
/// them out of a connection test's time limit.
class _TimedPrompts implements StoragePrompts {
  _TimedPrompts(this._prompts);

  final StoragePrompts? _prompts;
  final _waiting = Stopwatch()..start();

  Future<String?> _ask(Future<String?> Function(StoragePrompts) ask) async {
    final prompts = _prompts;
    if (prompts == null) return null;
    _waiting.stop();
    try {
      return await ask(prompts);
    } finally {
      _waiting.start();
    }
  }

  @override
  Future<String?> folderPassword(String folder, {required bool wrong}) =>
      _ask((prompts) => prompts.folderPassword(folder, wrong: wrong));

  @override
  Future<String?> otpCode({required bool wrong}) =>
      _ask((prompts) => prompts.otpCode(wrong: wrong));

  /// [future], or a timeout once [limit] has passed outside the prompts.
  Future<T> limit<T>(Future<T> future, Duration limit) {
    final result = Completer<T>();
    final timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (_waiting.elapsed >= limit && !result.isCompleted) {
        result.completeError(
          const StorageException(EmbyErrorKind.timeout, '连接超时，请检查地址、端口和网络。'),
        );
      }
    });
    future.then(
      (value) {
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!result.isCompleted) result.completeError(error, stack);
      },
    );
    return result.future.whenComplete(timer.cancel);
  }
}

/// The message to show for a failed storage operation.
String storageErrorMessage(Object error) => switch (error) {
  EmbyException(:final message) => message,
  AppDiagnostic(:final message) => message,
  _ => '操作未完成，请稍后重试。',
};

/// Shows the progress and outcome of a connection test. [test] gets the
/// prompts to pass to the client: two-step codes are asked for over the
/// dialog, folder passwords are not.
Future<void> showStorageTest(
  BuildContext context,
  Future<String> Function(StoragePrompts prompts) test,
) => showDialog<void>(
  context: context,
  builder: (context) => _TestDialog(test: test),
);

class _TestDialog extends StatefulWidget {
  const _TestDialog({required this.test});

  final Future<String> Function(StoragePrompts prompts) test;

  @override
  State<_TestDialog> createState() => _TestDialogState();
}

class _TestDialogState extends State<_TestDialog> implements StoragePrompts {
  late final Future<String> _result = widget.test(this);

  @override
  Future<String?> folderPassword(String folder, {required bool wrong}) async =>
      null;

  @override
  Future<String?> otpCode({required bool wrong}) => askOtpCode(this, wrong);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('测试连接'),
    content: SizedBox(
      width: 380,
      child: FutureBuilder<String>(
        future: _result,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Row(
              children: [
                SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                SizedBox(width: 16),
                Expanded(child: Text('正在连接…')),
              ],
            );
          }
          final failed = snapshot.hasError;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                failed ? Icons.error_outline : Icons.check_circle_outline,
                color: failed
                    ? Theme.of(context).colorScheme.error
                    : MaokaiColors.accent,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  failed
                      ? storageErrorMessage(snapshot.error!)
                      : snapshot.data!,
                  style: const TextStyle(height: 1.45),
                ),
              ),
            ],
          );
        },
      ),
    ),
    actions: [
      TextButton(
        autofocus: true,
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('关闭'),
      ),
    ],
  );
}

enum _Action { open, edit, test, pin, up, down, delete }

/// Saved network shares: open, add, edit, test, order and delete them.
class NetworkStoragePage extends StatefulWidget {
  const NetworkStoragePage({
    super.key,
    required this.storage,
    required this.controller,
    required this.account,
    required this.television,
    this.play,
  });

  final NetworkStorage storage;
  final AppController controller;
  final EmbyAccount account;
  final bool television;

  /// Opens the player; tests replace it.
  final StoragePlayer? play;

  @override
  State<NetworkStoragePage> createState() => _NetworkStoragePageState();
}

class _NetworkStoragePageState extends State<NetworkStoragePage> {
  late Future<List<StorageConnection>> _connections = _read();

  NetworkStorage get _storage => widget.storage;

  Future<List<StorageConnection>> _read() async {
    try {
      return await _storage.repository.connections();
    } catch (error, stack) {
      throw recordFailure(
        error,
        stack,
        operation: '读取网络存储',
        message: '无法读取保存的网络存储。',
      );
    }
  }

  void _reload() => setState(() {
    _connections = _read();
  });

  Future<void> _edit([StorageConnection? connection]) async {
    final password = connection == null
        ? null
        : await _storage.repository.password(connection.id);
    if (!mounted) return;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => StorageConnectionForm(
          storage: _storage,
          television: widget.television,
          initial: connection,
          password: password,
        ),
      ),
    );
    if (saved == true) _reload();
  }

  Future<void> _open(StorageConnection connection) async {
    if (!_storage.supports(connection)) {
      showMessage(context, desktopSmbHint);
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => StorageBrowserPage(
          storage: _storage,
          connection: connection,
          controller: widget.controller,
          account: widget.account,
          television: widget.television,
          play: widget.play,
        ),
      ),
    );
  }

  Future<void> _menu(StorageConnection connection, int index, int count) async {
    final action = await showDialog<_Action>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(connection.title),
        children: [
          for (final (position, (action, icon, label)) in [
            (_Action.open, Icons.folder_open_outlined, '打开'),
            (_Action.edit, Icons.edit_outlined, '编辑'),
            (_Action.test, Icons.network_check_rounded, '测试连接'),
            (
              _Action.pin,
              connection.pinned
                  ? Icons.push_pin_rounded
                  : Icons.push_pin_outlined,
              connection.pinned ? '取消置顶' : '置顶',
            ),
            if (index > 0) (_Action.up, Icons.arrow_upward_rounded, '上移'),
            if (index < count - 1)
              (_Action.down, Icons.arrow_downward_rounded, '下移'),
            (_Action.delete, Icons.delete_outline_rounded, '删除'),
          ].indexed)
            DialogOption(
              autofocus: position == 0,
              onPressed: () => Navigator.of(context).pop(action),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: MaokaiColors.accent),
                  const SizedBox(width: 12),
                  Text(label),
                ],
              ),
            ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    final repository = _storage.repository;
    switch (action) {
      case _Action.open:
        await _open(connection);
      case _Action.edit:
        await _edit(connection);
      case _Action.test:
        if (!_storage.supports(connection)) {
          showMessage(context, desktopSmbHint);
          return;
        }
        await showStorageTest(context, (prompts) async {
          final password = await repository.password(connection.id);
          return testStorageConnection(
            _storage,
            connection,
            password,
            prompts: prompts,
          );
        });
      case _Action.pin:
        await repository.setPinned(connection.id, !connection.pinned);
        _reload();
      case _Action.up || _Action.down:
        await repository.move(connection.id, action == _Action.up ? -1 : 1);
        _reload();
      case _Action.delete:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('删除网络存储'),
            content: Text('删除“${connection.title}”？保存的密码也会一并删除，共享上的文件不受影响。'),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        await repository.delete(connection.id);
        if (mounted) showMessage(context, '已删除“${connection.title}”');
        _reload();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('网络存储'),
      actions: [
        IconButton(
          tooltip: '添加网络存储',
          onPressed: _edit,
          icon: const Icon(Icons.add_rounded),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: FutureBuilder<List<StorageConnection>>(
        future: _connections,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return RetryMessage(error: snapshot.error, retry: _reload);
          }
          final connections = snapshot.data;
          if (connections == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (connections.isEmpty) return _empty();
          final gutter = pageGutter(context, widget.television);
          return FocusTraversalGroup(
            child: ListView(
              padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 34),
              children: [
                for (final (index, connection) in connections.indexed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 9),
                    child: _tile(connection, index, connections.length),
                  ),
                if (!_storage.smbSupported) ...[
                  const SizedBox(height: 14),
                  const Text(
                    desktopSmbHint,
                    style: TextStyle(color: MaokaiColors.muted, height: 1.5),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    ),
  );

  Widget _empty() => PageMessage(
    icon: Icons.lan_outlined,
    title: '还没有网络存储',
    description: _storage.smbSupported
        ? '添加 WebDAV、AList、FTP 或 SMB 共享，直接播放 NAS 和网盘里的视频。'
        : '添加 WebDAV、AList 或 FTP 共享，直接播放 NAS 和网盘里的视频。\n$desktopSmbHint',
    action: FilledButton.icon(
      autofocus: widget.television,
      onPressed: _edit,
      icon: const Icon(Icons.add_rounded),
      label: const Text('添加网络存储'),
    ),
  );

  Widget _tile(StorageConnection connection, int index, int count) {
    final supported = _storage.supports(connection);
    return Row(
      children: [
        Expanded(
          child: FocusCard(
            television: widget.television,
            autofocus: widget.television && index == 0,
            label: connection.title,
            onTap: () => unawaited(_open(connection)),
            onMenu: () => unawaited(_menu(connection, index, count)),
            child: Container(
              color: MaokaiColors.panel,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Icon(
                    storageProtocolIcon(connection.protocol),
                    color: supported ? MaokaiColors.accent : MaokaiColors.muted,
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          connection.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          supported
                              ? connection.summary
                              : '${connection.summary} · 电脑版暂不支持',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: MaokaiColors.muted,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (connection.pinned)
                    const Padding(
                      padding: EdgeInsets.only(left: 8),
                      child: Icon(
                        Icons.push_pin_rounded,
                        size: 17,
                        color: MaokaiColors.muted,
                        semanticLabel: '已置顶',
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        IconButton(
          tooltip: '更多操作',
          onPressed: () => unawaited(_menu(connection, index, count)),
          icon: const Icon(Icons.more_vert_rounded),
        ),
      ],
    );
  }
}
