import '../emby/emby.dart';

/// How Maokai talks to a network share.
enum StorageProtocol {
  webdav('WebDAV'),
  alist('AList'),
  ftp('FTP'),
  smb('SMB');

  const StorageProtocol(this.label);

  final String label;

  int defaultPort({bool https = false}) => switch (this) {
    webdav => https ? 443 : 80,
    alist => https ? 443 : 5244,
    ftp => 21,
    smb => 445,
  };

  /// WebDAV and AList run over HTTP and can use TLS.
  bool get supportsHttps => this == webdav || this == alist;

  static StorageProtocol? parse(Object? name) =>
      values.where((protocol) => protocol.name == name).firstOrNull;
}

/// A network share. The repository hydrates the username from secure storage.
class StorageConnection {
  const StorageConnection({
    required this.id,
    required this.name,
    required this.protocol,
    required this.host,
    required this.port,
    this.path = '',
    this.https = false,
    this.anonymous = false,
    this.username = '',
    this.pinned = false,
  });

  final String id;
  final String name;
  final StorageProtocol protocol;
  final String host;
  final int port;

  /// WebDAV: the server path of the WebDAV root, e.g. `/dav`.
  /// AList: the path AList is served under behind a proxy, usually empty.
  /// FTP: the folder browsing starts in.
  /// SMB: the share name, optionally followed by a folder in it.
  final String path;
  final bool https;

  /// Guest access: no login for AList, anonymous FTP, SMB guest, no WebDAV
  /// credentials.
  final bool anonymous;
  final String username;
  final bool pinned;

  String get title => name.trim().isEmpty ? host : name.trim();

  bool get usesHttps => protocol.supportsHttps && https;

  /// `host:port`, with brackets around IPv6 addresses.
  String get authority {
    final bracketed = host.contains(':') && !host.startsWith('[')
        ? '[$host]'
        : host;
    return port == protocol.defaultPort(https: usesHttps)
        ? bracketed
        : '$bracketed:$port';
  }

  /// Whether [other] signs in to the same account at the same address, so a
  /// sign-in token issued for one works for the other.
  bool sameAccount(StorageConnection other) =>
      protocol == other.protocol &&
      host == other.host &&
      port == other.port &&
      usesHttps == other.usesHttps &&
      normalizeStoragePath(path) == normalizeStoragePath(other.path) &&
      anonymous == other.anonymous &&
      username == other.username;

  /// One line describing where the share is, e.g. `WebDAV · nas:5005/dav`.
  String get summary {
    final location = normalizeStoragePath(path);
    final scheme = usesHttps ? '${protocol.label} (HTTPS)' : protocol.label;
    return '$scheme · $authority${location == '/' ? '' : location}';
  }

  /// The SMB share and the folder inside it that browsing starts in.
  ({String share, String folder}) get smbShare {
    final segments = storageSegments(path);
    return (
      share: segments.firstOrNull ?? '',
      folder: normalizeStoragePath(segments.skip(1).join('/')),
    );
  }

  StorageConnection copyWith({
    String? id,
    String? name,
    StorageProtocol? protocol,
    String? host,
    int? port,
    String? path,
    bool? https,
    bool? anonymous,
    String? username,
    bool? pinned,
  }) => StorageConnection(
    id: id ?? this.id,
    name: name ?? this.name,
    protocol: protocol ?? this.protocol,
    host: host ?? this.host,
    port: port ?? this.port,
    path: path ?? this.path,
    https: https ?? this.https,
    anonymous: anonymous ?? this.anonymous,
    username: username ?? this.username,
    pinned: pinned ?? this.pinned,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'protocol': protocol.name,
    'host': host,
    'port': port,
    'path': path,
    'https': https,
    'anonymous': anonymous,
    'pinned': pinned,
  };

  static StorageConnection? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final protocol = StorageProtocol.parse(json['protocol']);
    final host = json['host'];
    if (id is! String || id.isEmpty || protocol == null || host is! String) {
      return null;
    }
    final https = json['https'] == true;
    final port = json['port'];
    return StorageConnection(
      id: id,
      name: json['name'] is String ? json['name'] as String : '',
      protocol: protocol,
      host: host,
      port: port is int && port > 0 && port <= 65535
          ? port
          : protocol.defaultPort(https: https),
      path: json['path'] is String ? json['path'] as String : '',
      https: https,
      anonymous: json['anonymous'] == true,
      username: json['username'] is String ? json['username'] as String : '',
      pinned: json['pinned'] == true,
    );
  }
}

/// A file or folder on a share. [path] is absolute from the connection's
/// root, which is `/`.
class StorageEntry {
  const StorageEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    this.size,
    this.modified,
    this.sign,
  });

  final String name;
  final String path;
  final bool isDirectory;
  final int? size;
  final DateTime? modified;

  /// The download signature AList lists with each file, if any.
  final String? sign;

  /// The lower-case extension without the dot, or an empty string.
  String get extension => storageExtension(name);

  bool get isVideo => !isDirectory && videoExtensions.contains(extension);

  bool get isSubtitle => !isDirectory && subtitleExtensions.contains(extension);

  /// Dot files and the folders NAS systems keep for themselves.
  bool get isHidden =>
      name.startsWith('.') ||
      name.startsWith('@') ||
      _systemFolders.contains(name.toLowerCase());

  @override
  String toString() => 'StorageEntry($path${isDirectory ? '/' : ''})';
}

const _systemFolders = {
  '#recycle',
  '#snapshot',
  r'$recycle.bin',
  'system volume information',
  'lost+found',
};

const videoExtensions = {
  '3gp',
  'asf',
  'avi',
  'divx',
  'f4v',
  'flv',
  'm2ts',
  'm2v',
  'm4v',
  'mkv',
  'mov',
  'mp4',
  'mpeg',
  'mpg',
  'mts',
  'ogv',
  'rm',
  'rmvb',
  'tp',
  'trp',
  'ts',
  'vob',
  'webm',
  'wmv',
};

const subtitleExtensions = {'srt', 'ass', 'ssa', 'vtt'};

String storageExtension(String name) {
  final dot = name.lastIndexOf('.');
  return dot <= 0 || dot == name.length - 1
      ? ''
      : name.substring(dot + 1).toLowerCase();
}

/// The MIME type players expect for a file, from its extension.
String storageMimeType(String name) => switch (storageExtension(name)) {
  'mkv' => 'video/x-matroska',
  'mp4' || 'm4v' || 'f4v' => 'video/mp4',
  'webm' => 'video/webm',
  'avi' || 'divx' => 'video/x-msvideo',
  'mov' => 'video/quicktime',
  'ts' || 'm2ts' || 'mts' || 'tp' || 'trp' => 'video/mp2t',
  'flv' => 'video/x-flv',
  'wmv' || 'asf' => 'video/x-ms-wmv',
  'mpg' || 'mpeg' || 'm2v' || 'vob' => 'video/mpeg',
  'ogv' => 'video/ogg',
  '3gp' => 'video/3gpp',
  'rm' || 'rmvb' => 'application/vnd.rn-realmedia-vbr',
  'srt' => 'application/x-subrip',
  'ass' || 'ssa' => 'text/x-ssa',
  'vtt' => 'text/vtt',
  _ => 'application/octet-stream',
};

/// Path segments without empty, `.` and `..` parts.
List<String> storageSegments(String path) {
  final segments = <String>[];
  for (final part in path.replaceAll(r'\', '/').split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (segments.isNotEmpty) segments.removeLast();
      continue;
    }
    segments.add(part);
  }
  return segments;
}

/// `/a/b` for `a/b/`, `//a//b` and the like; `/` for the root.
String normalizeStoragePath(String path) =>
    '/${storageSegments(path).join('/')}';

String joinStoragePath(String parent, String name) =>
    normalizeStoragePath('$parent/$name');

String parentStoragePath(String path) {
  final segments = storageSegments(path);
  if (segments.isEmpty) return '/';
  return '/${segments.take(segments.length - 1).join('/')}';
}

/// A share failed in a way to show to the user. It is an [EmbyException] so
/// the player, retry messages and diagnostics show [message] as they do for
/// Emby failures.
class StorageException extends EmbyException {
  const StorageException(super.kind, super.message, {super.statusCode});
}

/// A folder that needs its access password, which was not given.
class StorageFolderLocked extends StorageException {
  const StorageFolderLocked(this.folder, String message)
    : super(EmbyErrorKind.forbidden, message, statusCode: 403);

  /// The folder that asked for the password.
  final String folder;
}

/// Rejects text that would break a protocol line, such as FTP commands.
bool hasControlCharacters(String value) =>
    value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f);
