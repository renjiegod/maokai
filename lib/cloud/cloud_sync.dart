import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../emby/emby.dart';
import 'cloud_api.dart';

/// Sync document names on maokai-server.
const serversDocKey = 'servers';
const settingsDocKey = 'settings';
const embyAccountsDocKey = 'emby-accounts';

/// One Emby connection route as stored in the `servers` document.
class SyncedRoute {
  const SyncedRoute({
    required this.baseUri,
    this.proxyHost,
    this.proxyPort,
    this.proxyUsername,
    this.proxyPassword,
  });

  factory SyncedRoute.fromRoute(EmbyRoute route) => SyncedRoute(
    baseUri: route.baseUri.toString(),
    proxyHost: route.proxy?.host,
    proxyPort: route.proxy?.port,
    proxyUsername: route.proxy?.username,
    proxyPassword: route.proxy?.password,
  );

  final String baseUri;
  final String? proxyHost;
  final int? proxyPort;
  final String? proxyUsername;
  final String? proxyPassword;

  EmbyProxy? get proxy {
    final host = proxyHost;
    final port = proxyPort;
    if (host == null || port == null) return null;
    return EmbyProxy(
      host: host,
      port: port,
      username: proxyUsername,
      password: proxyUsername == null ? null : proxyPassword,
    );
  }

  /// Throws [EmbyException] for values another device could not have saved.
  EmbyRoute toRoute() {
    final uri = Uri.tryParse(baseUri);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.port < 1 ||
        uri.port > 65535 ||
        (proxyHost == null) != (proxyPort == null)) {
      throw const EmbyException(EmbyErrorKind.invalidAddress, '同步的服务器地址无效。');
    }
    final settings = proxy;
    settings?.validate();
    return EmbyRoute(baseUri: uri, proxy: settings);
  }

  String get key =>
      embyStorageKey([baseUri, proxyHost, proxyPort, proxyUsername]);

  Map<String, Object?> toJson() => {
    'baseUri': baseUri,
    'proxyHost': ?proxyHost,
    'proxyPort': ?proxyPort,
    'proxyUsername': ?proxyUsername,
    'proxyPassword': ?proxyPassword,
  };

  static SyncedRoute? fromJson(Object? value) {
    if (value is! Map || value['baseUri'] is! String) return null;
    final host = value['proxyHost'];
    final port = value['proxyPort'];
    final user = value['proxyUsername'];
    final password = value['proxyPassword'];
    return SyncedRoute(
      baseUri: value['baseUri'] as String,
      proxyHost: host is String && host.isNotEmpty ? host : null,
      proxyPort: port is int ? port : null,
      proxyUsername: user is String && user.isNotEmpty ? user : null,
      proxyPassword: password is String ? password : null,
    );
  }

  bool same(SyncedRoute other) =>
      key == other.key && proxyPassword == other.proxyPassword;
}

/// A server from the legacy document, or a user on it from the encrypted one.
class SyncedServer {
  const SyncedServer({
    required this.serverId,
    required this.name,
    required this.userName,
    this.userId,
    this.token,
    this.authenticatedAt = 0,
    this.routes = const [],
    this.updatedAt = 0,
    this.deleted = false,
  });

  factory SyncedServer.fromAccount(
    EmbyAccount account,
    Iterable<EmbyRoute> routes,
  ) {
    final others =
        routes.where((route) => route.key != account.route.key).toList()
          ..sort((a, b) => a.key.compareTo(b.key));
    return SyncedServer(
      serverId: account.serverId,
      name: account.serverName,
      userName: account.userName,
      userId: account.userId,
      token: account.token,
      authenticatedAt: account.authenticatedAt,
      routes: [
        for (final route in [account.route, ...others])
          SyncedRoute.fromRoute(route),
      ],
    );
  }

  final String serverId;
  final String name;
  final String userName;
  final String? userId;
  final String? token;
  final int authenticatedAt;
  final List<SyncedRoute> routes;

  String get key =>
      userId == null ? serverId : embyStorageKey([serverId, userId]);

  /// Milliseconds since epoch of the last change, used for last-writer-wins.
  final int updatedAt;

  /// The server was removed on some device; kept so the removal spreads.
  final bool deleted;

  SyncedServer stamped(int at) => SyncedServer(
    serverId: serverId,
    name: name,
    userName: userName,
    userId: userId,
    token: token,
    authenticatedAt: authenticatedAt,
    routes: routes,
    updatedAt: at,
    deleted: deleted,
  );

  SyncedServer removed(int at) => SyncedServer(
    serverId: serverId,
    name: name,
    userName: userName,
    userId: userId,
    updatedAt: at,
    deleted: true,
  );

  SyncedServer withCredentialFrom(SyncedServer credential) => SyncedServer(
    serverId: serverId,
    name: name,
    userName: userName,
    userId: userId,
    token: credential.token,
    authenticatedAt: credential.authenticatedAt,
    routes: routes,
    updatedAt: updatedAt,
  );

  bool sameContent(SyncedServer other) {
    if (name != other.name ||
        userName != other.userName ||
        userId != other.userId ||
        token != other.token ||
        authenticatedAt != other.authenticatedAt ||
        deleted != other.deleted ||
        routes.length != other.routes.length) {
      return false;
    }
    for (var i = 0; i < routes.length; i++) {
      if (!routes[i].same(other.routes[i])) return false;
    }
    return true;
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'userName': userName,
    'routes': [for (final route in routes) route.toJson()],
    'updatedAt': updatedAt,
    if (deleted) 'deleted': true,
  };

  static SyncedServer? fromJson(
    String serverId,
    Object? value, {
    String? userId,
    String? token,
    int authenticatedAt = 0,
  }) {
    if (value is! Map) return null;
    final name = value['name'];
    final userName = value['userName'];
    final routes = value['routes'];
    final updatedAt = value['updatedAt'];
    return SyncedServer(
      serverId: serverId,
      name: name is String ? name : serverId,
      userName: userName is String ? userName : '',
      userId: userId,
      token: token,
      authenticatedAt: authenticatedAt,
      routes: routes is List
          ? routes.map(SyncedRoute.fromJson).nonNulls.toList()
          : const [],
      updatedAt: updatedAt is int ? updatedAt : 0,
      deleted: value['deleted'] == true,
    );
  }
}

/// The wire document contains only an authenticated ciphertext. The key is
/// scoped to the signed-in Maokai account and kept in memory for its session.
class EmbyAccountCipher {
  EmbyAccountCipher(List<int> key) : _key = SecretKeyData(key);

  static final _algorithm = AesGcm.with256bits();
  static final _domain = utf8.encode('maokai:emby-accounts:v1');
  static final _castDomain = utf8.encode('maokai:dlna-original:v1');
  static final _libraryDomain = utf8.encode('maokai:emby-library:v1');
  final SecretKeyData _key;

  Future<Map<String, Object?>> seal(Iterable<SyncedServer> accounts) async {
    final payload = [
      for (final account in accounts)
        {
          ...account.toJson(),
          'serverId': account.serverId,
          'userId': account.userId,
          'token': ?account.token,
          'authenticatedAt': account.authenticatedAt,
        },
    ];
    return _seal(payload, _domain);
  }

  // A separate domain prevents a DLNA reference from being accepted as a
  // sync document (or vice versa).
  Future<String> sealCast(Map<String, Object?> data) async =>
      (await _seal(data, _castDomain))['sealed'] as String;

  Future<Map<String, Object?>?> openCast(String sealed) async {
    if (sealed.isEmpty || sealed.length > 4096) return null;
    try {
      final payload = await _decrypt({'v': 1, 'sealed': sealed}, _castDomain);
      return payload is Map<String, Object?> ? payload : null;
    } on CloudException {
      return null;
    }
  }

  Future<Map<String, Object?>> sealLibrary(Map<String, Object?> data) =>
      _seal(data, _libraryDomain);

  Future<Map<String, Object?>> openLibrary(CloudDoc? doc) async {
    if (doc == null) return {};
    final data = await _decrypt(doc.data, _libraryDomain);
    if (data is Map<String, Object?>) return data;
    throw const CloudException('invalid_library', '无法读取媒体库同步数据。');
  }

  Future<Map<String, Object?>> _seal(Object payload, List<int> domain) async {
    final box = await _algorithm.encrypt(
      utf8.encode(jsonEncode(payload)),
      secretKey: _key,
      aad: domain,
    );
    return {'v': 1, 'sealed': base64Encode(box.concatenation())};
  }

  Future<Object?> _decrypt(Object? data, List<int> domain) async {
    try {
      if (data case {'v': 1, 'sealed': final String encoded}) {
        final box = SecretBox.fromConcatenation(
          base64Decode(encoded),
          nonceLength: _algorithm.nonceLength,
          macLength: _algorithm.macAlgorithm.macLength,
        );
        final clear = await _algorithm.decrypt(
          box,
          secretKey: _key,
          aad: domain,
        );
        return jsonDecode(utf8.decode(clear));
      }
    } on FormatException {
      // Leave the remote document intact if this client cannot read it.
    } on SecretBoxAuthenticationError {
      // This can happen if the Maokai server's key was replaced.
    } on ArgumentError {
      // The ciphertext is too short to contain its nonce and MAC.
    }
    throw const CloudException('invalid_emby_sync', '无法读取加密的 Emby 同步数据。');
  }

  Future<Map<String, SyncedServer>> open(CloudDoc? doc) async {
    if (doc == null) return {};
    final payload = await _decrypt(doc.data, _domain);
    try {
      if (payload is List) {
        final accounts = <String, SyncedServer>{};
        for (final entry in payload) {
          if (entry
              case {
                'serverId': final String serverId,
                'userId': final String userId,
              }
              when serverId.isNotEmpty && userId.isNotEmpty) {
            final token = entry['token'];
            final authenticatedAt = entry['authenticatedAt'];
            final deleted = entry['deleted'] == true;
            if (deleted || (token is String && token.isNotEmpty)) {
              final account = SyncedServer.fromJson(
                serverId,
                entry,
                userId: userId,
                token: deleted ? null : token as String,
                authenticatedAt: authenticatedAt is int ? authenticatedAt : 0,
              )!;
              accounts[account.key] = account;
              continue;
            }
          }
          throw const FormatException();
        }
        return accounts;
      }
    } on FormatException {
      // Fail closed instead of overwriting invalid accounts.
    }
    throw const CloudException('invalid_emby_sync', '无法读取加密的 Emby 账号同步数据。');
  }

  void dispose() => _key.destroy();
}

Map<String, SyncedServer> decodeServers(Object? data) {
  final servers = data is Map ? data['servers'] : null;
  if (servers is! Map) return {};
  final decoded = <String, SyncedServer>{};
  for (final MapEntry(:key, :value) in servers.entries) {
    if (key is! String) continue;
    final server = SyncedServer.fromJson(key, value);
    if (server != null) decoded[key] = server;
  }
  return decoded;
}

Map<String, Object?> encodeServers(Map<String, SyncedServer> servers) => {
  'servers': {
    for (final server in servers.values) server.serverId: server.toJson(),
  },
};

/// Merges by server or user key, keeping the newer entry.
Map<String, SyncedServer> mergeServers(
  Map<String, SyncedServer> base,
  Map<String, SyncedServer> incoming,
) {
  final merged = Map<String, SyncedServer>.of(base);
  for (final server in incoming.values) {
    final existing = merged[server.key];
    if (existing == null) {
      merged[server.key] = server;
      continue;
    }
    final newest = server.updatedAt >= existing.updatedAt ? server : existing;
    final credential = server.authenticatedAt > existing.authenticatedAt
        ? server
        : existing;
    merged[server.key] =
        server.userId == null ||
            server.deleted ||
            existing.deleted ||
            identical(newest, credential)
        ? newest
        : newest.withCredentialFrom(credential);
  }
  return merged;
}

/// Changes from [previous] to [current] local snapshots, stamped with [now].
Map<String, SyncedServer> localServerChanges(
  Map<String, SyncedServer> previous,
  Map<String, SyncedServer> current,
  int now,
) => {
  for (final server in current.values)
    if (previous[server.key] case final before
        when before == null || !before.sameContent(server))
      server.key: server.stamped(now),
  for (final server in previous.values)
    if (!current.containsKey(server.key)) server.key: server.removed(now),
};

/// Routes of [remote] that the local device does not have yet.
List<SyncedRoute> missingRoutes(
  SyncedServer remote,
  Iterable<EmbyRoute> local,
) {
  final known = {for (final route in local) route.key};
  return [
    for (final route in remote.routes)
      if (!known.contains(_routeKey(route))) route,
  ];
}

String _routeKey(SyncedRoute route) {
  try {
    return route.toRoute().key;
  } on EmbyException {
    return route.key;
  }
}

/// Playback preferences as stored in the `settings` document.
class SyncedSettings {
  const SyncedSettings({
    required this.originalOnly,
    required this.autoplay,
    this.bitrate,
    this.updatedAt = 0,
  });

  final bool originalOnly;
  final bool autoplay;
  final int? bitrate;
  final int updatedAt;

  bool sameContent(SyncedSettings other) =>
      originalOnly == other.originalOnly &&
      autoplay == other.autoplay &&
      bitrate == other.bitrate;

  SyncedSettings stamped(int at) => SyncedSettings(
    originalOnly: originalOnly,
    autoplay: autoplay,
    bitrate: bitrate,
    updatedAt: at,
  );

  Map<String, Object?> toJson() => {
    'originalOnly': originalOnly,
    'autoplay': autoplay,
    'bitrate': bitrate,
    'updatedAt': updatedAt,
  };

  static SyncedSettings? fromJson(Object? value) {
    if (value is! Map ||
        value['originalOnly'] is! bool ||
        value['autoplay'] is! bool) {
      return null;
    }
    final bitrate = value['bitrate'];
    final updatedAt = value['updatedAt'];
    return SyncedSettings(
      originalOnly: value['originalOnly'] as bool,
      autoplay: value['autoplay'] as bool,
      bitrate: bitrate is int && bitrate > 0 ? bitrate : null,
      updatedAt: updatedAt is int ? updatedAt : 0,
    );
  }
}
