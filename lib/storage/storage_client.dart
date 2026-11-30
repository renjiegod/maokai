import 'dart:io';

import 'package:dio/dio.dart';

import '../emby/emby.dart';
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

Dio storageDio() => Dio(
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
