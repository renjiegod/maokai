import 'package:flutter/services.dart';

import '../emby/emby.dart';
import 'storage_client.dart';
import 'storage_models.dart';
import 'stream_server.dart';

/// Browses an SMB 2/3 share through the Android bridge (SMBJ). Files reach
/// the player through a range proxy in the bridge.
class SmbStorageClient implements StorageClient {
  SmbStorageClient(this.connection, {String? password, MethodChannel? channel})
    : _password = password ?? '',
      _channel = channel ?? const MethodChannel('maokai/smb');

  final StorageConnection connection;
  final String _password;
  final MethodChannel _channel;
  final _sessions = <String>[];

  Map<String, Object?> get _target {
    final guest = connection.anonymous;
    final account = connection.username.trim();
    final slash = account.indexOf(r'\');
    return {
      'host': uriHost(connection.host),
      'port': connection.port,
      'share': connection.smbShare.share,
      'domain': guest || slash < 0 ? '' : account.substring(0, slash),
      'username': guest
          ? ''
          : slash < 0
          ? account
          : account.substring(slash + 1),
      'password': guest ? '' : _password,
      'guest': guest,
    };
  }

  /// The path in the share, relative to the folder the connection starts in.
  String remote(String path) =>
      normalizeStoragePath('${connection.smbShare.folder}/$path');

  @override
  Future<List<StorageEntry>> list(String path) async {
    final folder = normalizeStoragePath(path);
    final result = await _invoke<List<Object?>>('list', {
      ..._target,
      'path': remote(folder),
    });
    return [
      for (final item in result ?? const <Object?>[])
        if (item is Map)
          if (embyString(item['name']) case final String name
              when !name.contains('/') && name != '.' && name != '..')
            StorageEntry(
              name: name,
              path: joinStoragePath(folder, name),
              isDirectory: item['directory'] == true,
              size: item['directory'] == true ? null : embyInt(item['size']),
              modified: switch (embyInt(item['modified'])) {
                final int millis when millis > 0 =>
                  DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true),
                _ => null,
              },
            ),
    ];
  }

  @override
  Future<PublishedStream> stream(
    StorageEntry file, {
    List<StorageEntry> subtitles = const [],
  }) async {
    final result = await _invoke<Map<Object?, Object?>>('publish', {
      ..._target,
      'path': remote(file.path),
      'name': file.name,
      'subtitles': [
        for (final subtitle in subtitles)
          {'path': remote(subtitle.path), 'name': subtitle.name},
      ],
    });
    final session = embyString(result?['session']);
    final url = Uri.tryParse(embyString(result?['url']) ?? '');
    final links = result?['subtitles'];
    if (session == null || url == null || links is! List) {
      throw const StorageException(
        EmbyErrorKind.invalidResponse,
        'SMB 播放服务没有准备好。',
      );
    }
    _sessions.add(session);
    return PublishedStream(url, [
      for (final link in links)
        if (link is String) Uri.parse(link),
    ]);
  }

  @override
  Future<void> releaseStreams() async {
    if (_sessions.isEmpty) return;
    final sessions = List.of(_sessions);
    _sessions.clear();
    try {
      await _channel.invokeMethod<void>('release', {'sessions': sessions});
    } on PlatformException {
      // The bridge drops sessions when the app goes away anyway.
    } on MissingPluginException {
      // No bridge, nothing was published.
    }
  }

  @override
  Future<void> close() => releaseStreams();

  Future<T?> _invoke<T>(String method, Map<String, Object?> arguments) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      throw const StorageException(
        EmbyErrorKind.invalidInput,
        '这台设备不支持 SMB。请在系统中挂载共享，或改用 WebDAV、FTP。',
      );
    } on PlatformException catch (error) {
      throw smbFailure(error.code, connection);
    }
  }
}

/// The message for an error code the SMB bridge reports.
StorageException smbFailure(
  String code,
  StorageConnection connection,
) => switch (code) {
  'auth' => const StorageException(EmbyErrorKind.unauthorized, 'SMB 用户名或密码错误。'),
  'denied' => const StorageException(
    EmbyErrorKind.forbidden,
    '没有权限访问这个共享或文件夹。',
  ),
  'share' => StorageException(
    EmbyErrorKind.notFound,
    '找不到共享“${connection.smbShare.share}”，请检查共享名称。',
  ),
  'not_found' => const StorageException(EmbyErrorKind.notFound, '找不到这个文件或文件夹。'),
  'timeout' => StorageException(
    EmbyErrorKind.timeout,
    '连接 ${connection.host} 超时，请检查地址和网络。',
  ),
  'network' => StorageException(
    EmbyErrorKind.network,
    '无法连接 ${connection.authority}，请检查地址、端口和网络。',
  ),
  'protocol' => const StorageException(
    EmbyErrorKind.server,
    '无法与服务器协商 SMB 协议。请在 NAS 上启用 SMB 2 或更高版本。',
  ),
  'invalid' => const StorageException(
    EmbyErrorKind.invalidInput,
    'SMB 连接信息不完整，请检查地址和共享名称。',
  ),
  _ => const StorageException(EmbyErrorKind.server, 'SMB 操作失败，请重试。'),
};
