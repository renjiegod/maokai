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
  StorageClientOptions options,
);

StorageClient createStorageClient(
  StorageConnection connection,
  String? password, [
  StorageClientOptions options = const StorageClientOptions(),
]) => switch (connection.protocol) {
  StorageProtocol.webdav => WebDavClient(connection, password: password),
  StorageProtocol.alist => AListClient(
    connection,
    password: password,
    folderPasswords: options.folderPasswords,
    tokens: options.tokens,
    prompts: options.prompts,
  ),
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

  /// A client for [connection] with its stored password, folder passwords
  /// and sign-in token. [prompts] asks for what is missing.
  Future<StorageClient> open(
    StorageConnection connection, {
    StoragePrompts? prompts,
  }) async => _clients(
    connection,
    await repository.password(connection.id),
    StorageClientOptions(
      folderPasswords: repository.folderPasswords(connection.id),
      tokens: repository.tokens(connection.id),
      prompts: prompts,
    ),
  );

  /// A client for unsaved form values. Folder passwords it learns are not
  /// saved; its sign-in token goes to [tokens], if given.
  StorageClient connect(
    StorageConnection connection,
    String? password, {
    StoragePrompts? prompts,
    StorageTokenStore? tokens,
  }) => _clients(
    connection,
    password,
    StorageClientOptions(
      folderPasswords: MemoryFolderPasswordStore(),
      tokens: tokens,
      prompts: prompts,
    ),
  );
}
