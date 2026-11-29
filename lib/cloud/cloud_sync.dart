import '../emby/emby.dart';

/// Sync document names on maokai-server.
const serversDocKey = 'servers';
const settingsDocKey = 'settings';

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
        uri.host.isEmpty) {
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

/// An Emby server known to the account. Emby access tokens are never synced.
class SyncedServer {
  const SyncedServer({
    required this.serverId,
    required this.name,
    required this.userName,
    this.routes = const [],
    this.updatedAt = 0,
    this.deleted = false,
  });

  final String serverId;
  final String name;
  final String userName;
  final List<SyncedRoute> routes;

  /// Milliseconds since epoch of the last change, used for last-writer-wins.
  final int updatedAt;

  /// The server was removed on some device; kept so the removal spreads.
  final bool deleted;

  SyncedServer stamped(int at) => SyncedServer(
    serverId: serverId,
    name: name,
    userName: userName,
    routes: routes,
    updatedAt: at,
    deleted: deleted,
  );

  SyncedServer removed(int at) => SyncedServer(
    serverId: serverId,
    name: name,
    userName: userName,
    updatedAt: at,
    deleted: true,
  );

  bool sameContent(SyncedServer other) {
    if (name != other.name ||
        userName != other.userName ||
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

  static SyncedServer? fromJson(String serverId, Object? value) {
    if (value is! Map) return null;
    final name = value['name'];
    final userName = value['userName'];
    final routes = value['routes'];
    final updatedAt = value['updatedAt'];
    return SyncedServer(
      serverId: serverId,
      name: name is String ? name : serverId,
      userName: userName is String ? userName : '',
      routes: routes is List
          ? routes.map(SyncedRoute.fromJson).nonNulls.toList()
          : const [],
      updatedAt: updatedAt is int ? updatedAt : 0,
      deleted: value['deleted'] == true,
    );
  }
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

/// Merges per server, keeping the newer entry. On a tie [incoming] wins.
Map<String, SyncedServer> mergeServers(
  Map<String, SyncedServer> base,
  Map<String, SyncedServer> incoming,
) {
  final merged = Map<String, SyncedServer>.of(base);
  for (final server in incoming.values) {
    final existing = merged[server.serverId];
    if (existing == null || server.updatedAt >= existing.updatedAt) {
      merged[server.serverId] = server;
    }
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
    if (previous[server.serverId] case final before
        when before == null || !before.sameContent(server))
      server.serverId: server.stamped(now),
  for (final server in previous.values)
    if (!current.containsKey(server.serverId))
      server.serverId: server.removed(now),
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
