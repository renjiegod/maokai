import 'dart:io';

import 'package:dio/dio.dart';

import '../emby/emby.dart';
import '../network/global_proxy.dart';
import 'storage_models.dart';
import 'stream_server.dart';

/// Browses one share and prepares its files for the player.
abstract interface class StorageClient {
  /// The folders and files in [path], where `/` is the connection's root.
  Future<List<StorageEntry>> list(String path);

  /// Makes [file] and its side-loaded [subtitles] readable by the player.
  Future<PublishedStream> stream(
    StorageEntry file, {
    List<StorageEntry> subtitles = const [],
  });

  /// Stops serving what [stream] published, e.g. when the player closes.
  Future<void> releaseStreams();

  /// Releases connections; the client is not used afterwards.
  Future<void> close();
}

/// Asks the user for what a share needs while browsing or playing, such as
/// the password of an AList folder. Each answer is null when the user
/// cancels.
abstract interface class StoragePrompts {
  /// The access password of [folder]. [wrong] says the last one was refused.
  Future<String?> folderPassword(String folder, {required bool wrong});

  /// A two-step verification code for signing in. It is used once and never
  /// saved. [wrong] says the last one was refused.
  Future<String?> otpCode({required bool wrong});
}

/// Folder access passwords saved for one connection, by folder path.
abstract interface class FolderPasswordStore {
  Future<Map<String, String>> read();
  Future<void> save(String folder, String password);
  Future<void> forget(String folder);
}

/// Keeps folder passwords for as long as the client lives, e.g. while
/// testing unsaved form values.
class MemoryFolderPasswordStore implements FolderPasswordStore {
  final passwords = <String, String>{};

  @override
  Future<Map<String, String>> read() async => {...passwords};

  @override
  Future<void> save(String folder, String password) async =>
      passwords[normalizeStoragePath(folder)] = password;

  @override
  Future<void> forget(String folder) async =>
      passwords.remove(normalizeStoragePath(folder));
}

/// The sign-in token of one connection, kept from one client to the next,
/// such as AList's, which lasts about two days.
abstract interface class StorageTokenStore {
  Future<String?> read();
  Future<void> save(String token);
  Future<void> forget();
}

/// Keeps a token for as long as the store lives, e.g. for a connection test.
class MemoryTokenStore implements StorageTokenStore {
  String? token;

  @override
  Future<String?> read() async => token;

  @override
  Future<void> save(String token) async => this.token = token;

  @override
  Future<void> forget() async => token = null;
}

/// The saved password that opens [path]: the one saved for it, else the one
/// for the closest folder above it, as AList folder passwords can cover
/// subfolders.
({String folder, String password})? folderPasswordFor(
  Map<String, String> passwords,
  String path,
) {
  var segments = storageSegments(path);
  while (true) {
    final folder = '/${segments.join('/')}';
    if (passwords[folder] case final String password) {
      return (folder: folder, password: password);
    }
    if (segments.isEmpty) return null;
    segments = segments.sublist(0, segments.length - 1);
  }
}

/// What a client gets besides its connection and password.
class StorageClientOptions {
  const StorageClientOptions({this.folderPasswords, this.tokens, this.prompts});

  /// Where folder passwords are saved; without it they last as long as the
  /// client.
  final FolderPasswordStore? folderPasswords;

  /// Where a sign-in token is kept for the next client; without it the token
  /// lasts as long as the client.
  final StorageTokenStore? tokens;

  /// Asks the user for folder passwords and two-step codes; without it,
  /// such folders fail with [StorageFolderLocked] and such accounts cannot
  /// sign in.
  final StoragePrompts? prompts;
}

/// A client whose files reach the player through [StorageStreamServer].
abstract class ProxiedStorageClient implements StorageClient {
  StorageStreamServer? _server;

  Future<PublishedStream> publish(
    StreamSource media,
    String name, {
    List<({StreamSource source, String name})> subtitles = const [],
  }) => (_server ??= StorageStreamServer()).publish(
    media,
    name,
    subtitles: subtitles,
  );

  @override
  Future<void> releaseStreams() async {
    final server = _server;
    _server = null;
    await server?.close();
  }

  @override
  Future<void> close() => releaseStreams();
}

/// Host names go into URIs without the brackets people type around IPv6.
String uriHost(String host) => host.startsWith('[') && host.endsWith(']')
    ? host.substring(1, host.length - 1)
    : host;

Dio storageDio() => globalProxy.dio(
  BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    sendTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 25),
    validateStatus: (_) => true,
    followRedirects: false,
  ),
);

/// What went wrong talking to [host], for people rather than logs.
StorageException storageNetworkFailure(Object error, String host) {
  if (error is StorageException) return error;
  if (error is DioException) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return StorageException(
          EmbyErrorKind.timeout,
          '连接 $host 超时，请检查地址、端口和网络。',
        );
      case DioExceptionType.badCertificate:
        return const StorageException(
          EmbyErrorKind.tls,
          '服务器证书不受信任。请使用有效证书，或关闭 HTTPS。',
        );
      case DioExceptionType.cancel:
        return const StorageException(EmbyErrorKind.cancelled, '已取消。');
      case DioExceptionType.badResponse:
        return httpStorageFailure(error.response?.statusCode ?? 0);
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        final cause = error.error;
        if (cause is HandshakeException || cause is TlsException) {
          return const StorageException(
            EmbyErrorKind.tls,
            '无法建立安全连接。请检查服务器是否启用 HTTPS 和证书是否有效。',
          );
        }
        return StorageException(
          EmbyErrorKind.network,
          '无法连接 $host，请检查地址、端口和网络。',
        );
    }
  }
  if (error is HandshakeException || error is TlsException) {
    return const StorageException(EmbyErrorKind.tls, '无法建立安全连接。');
  }
  if (error is SocketException) {
    return StorageException(EmbyErrorKind.network, '无法连接 $host，请检查地址、端口和网络。');
  }
  return StorageException(EmbyErrorKind.network, '与 $host 的连接中断，请重试。');
}

/// A share answered with a redirect, which API calls do not follow.
StorageException? storageRedirectFailure(
  int status,
  String? location,
  Uri from,
) {
  if (status < 300 || status >= 400 || status == 304) return null;
  if (from.scheme == 'http' &&
      (location?.toLowerCase().startsWith('https:') ?? false)) {
    return const StorageException(
      EmbyErrorKind.invalidAddress,
      '服务器要求使用 HTTPS，请打开“使用 HTTPS”并检查端口。',
    );
  }
  return const StorageException(
    EmbyErrorKind.invalidAddress,
    '服务器把请求转到了其他地址，请检查端口和路径。',
  );
}
