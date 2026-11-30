import 'dart:io';

import 'alist_client.dart';
import 'ftp_client.dart';
import 'smb_client.dart';
import 'storage_client.dart';
import 'storage_models.dart';
import 'storage_repository.dart';
import 'webdav_client.dart';

typedef StorageClientFactory = StorageClient Function(
  StorageConnection connection,
  String? password,
);

StorageClient createStorageClient(
  StorageConnection connection,
  String? password,
) => switch (connection.protocol) {
  StorageProtocol.webdav => WebDavClient(connection, password: password),
  StorageProtocol.alist => AListClient(connection, password: password),
  StorageProtocol.ftp => FtpStorageClient(connection, password: password),
  StorageProtocol.smb => SmbStorageClient(connection, password: password),
};

/// Saved shares and the clients that open them.
class NetworkStorage {
  NetworkStorage({
    StorageRepository? repository,
    StorageClientFactory? clients,
    bool? smbSupported,
  }) : repository = repository ?? StorageRepository(),
       _clients = clients ?? createStorageClient,
       smbSupported = smbSupported ?? Platform.isAndroid;

  final StorageRepository repository;
  final StorageClientFactory _clients;

  /// SMB goes through SMBJ in the Android app; desktops mount shares in the
  /// system instead.
  final bool smbSupported;

  List<StorageProtocol> get protocols => [
    for (final protocol in StorageProtocol.values)
      if (protocol != StorageProtocol.smb || smbSupported) protocol,
  ];

  bool supports(StorageConnection connection) =>
      connection.protocol != StorageProtocol.smb || smbSupported;

  /// A client for [connection] with its stored password.
  Future<StorageClient> open(StorageConnection connection) async =>
      _clients(connection, await repository.password(connection.id));

  /// A client for unsaved form values.
  StorageClient connect(StorageConnection connection, String? password) =>
      _clients(connection, password);
}
