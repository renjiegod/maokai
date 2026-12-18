import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../diagnostics.dart';
import '../dlna/renderer_service.dart';
import '../emby/emby.dart';
import '../network/global_proxy.dart';
import '../security/credential_store.dart';
import '../ui/app_controller.dart';
import '../updates/update_controller.dart';
import 'cloud_api.dart';
import 'cloud_sync.dart';
import 'diagnostic_reports.dart';
import 'library_sync.dart';
import 'remote.dart';
import 'remote_catalog.dart';
import 'remote_settings.dart';
import 'tv_remote_host.dart';

final cloudControllerProvider = Provider<CloudController>((ref) {
  final updates = ref.read(updateControllerProvider);
  final cloud = CloudController(
    CloudApi(cloudServerUrl),
    ref.read(appControllerProvider),
    appVersion: () async {
      await updates.loadVersion();
      return updates.version;
    },
  );
  ref.onDispose(cloud.dispose);
  unawaited(cloud.start());
  return cloud;
});

enum CloudConnection { offline, connecting, online }

/// Maokai account: session, multi-device sync and the remote-control link.
class CloudController extends ChangeNotifier {
  CloudController(
    this.api,
    this.app, {
    FlutterSecureStorage? secureStorage,
    this._preferences,
    RemotePlayback? playback,
    this.appVersion,
    bool? diagnosticsAvailable,
  }) : _secrets = CredentialStore(
         secureStorage ?? const FlutterSecureStorage(),
       ),
       playback = playback ?? RemotePlayback.instance,
       diagnosticsAvailable = diagnosticsAvailable ?? Platform.isAndroid {
    DlnaRendererService.instance.addListener(_rendererChanged);
    globalProxy.addListener(_onProxyChanged);
    globalProxy.connection.addListener(_onProxyConnectionChanged);
  }

  static const _tokenKey = 'maokai_cloud_token';
  static const _userKey = 'maokai_cloud_user';
  static const _deviceNameKey = 'maokai_cloud_device_name';
  static const _settingsAtKey = 'maokai_cloud_settings_at';
  static const _commandTimeout = Duration(seconds: 12);

  final CloudApi api;
  final AppController app;
  final RemotePlayback playback;
  RemoteCatalogHost? _catalogHost;
  TvRemoteHost? _tvRemoteHost;
  final Future<String?> Function()? appVersion;
  final bool diagnosticsAvailable;
  final CredentialStore _secrets;
  final SharedPreferencesAsync? _preferences;
  late final _prefs = _preferences ?? SharedPreferencesAsync();
  late final DiagnosticReporter? diagnostics = diagnosticsAvailable
      ? DiagnosticReporter(api, _prefs)
      : null;
  late final _deviceSettings = DeviceSettingsHost(app, playback);

  CloudUser? user;
  String? deviceId;
  String deviceName = '';
  bool starting = true;
  CloudConnection connection = CloudConnection.offline;
  DateTime? lastSynced;
  AppDiagnostic? syncError;

  /// Online devices of the account, including this one.
  Map<String, CloudDevice> peers = const {};

  /// The `servers` document as last read from or written to the server.
  Map<String, SyncedServer> syncedServers = const {};

  String? _token;
  int _serversVersion = 0;
  int _settingsVersion = 0;
  int _accountsVersion = 0;
  int _libraryVersion = 0;
  EmbyAccountCipher? _accountCipher;
  Map<String, SyncedServer>? _localAccounts;
  Map<String, SyncedServer>? _localServers;
  SyncedSettings? _localSettings;
  Future<void> _queue = Future.value();
  Timer? _localCheck;
  WebSocket? _socket;
  StreamSubscription<Object?>? _frames;
  bool _connecting = false;
  int _proxyRevision = globalProxy.revision;
  ProxyConnection _proxyConnection = globalProxy.connection.value;
  bool _directSocket = false;
  int _remoteProxyWrites = 0;
  Timer? _reconnect;
  Duration _backoff = const Duration(seconds: 1);
  final _pending = <String, ({String target, Completer<Object?> done})>{};
  RemoteState? _sentState;
  DateTime _sentAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _stateTimer;
  AppLifecycleListener? _lifecycle;
  bool _disposed = false;

  bool get signedIn => _token != null && user != null;

  Future<String?> Function(Map<String, Object?>)? get castSealer =>
      _accountCipher == null ? null : _sealCast;

  Future<String?> _sealCast(Map<String, Object?> data) async =>
      _accountCipher?.sealCast(data);

  Future<Map<String, Object?>?> openCast(String sealed) async =>
      _accountCipher?.openCast(sealed);

  RemoteCatalogHost? get catalogHost => _catalogHost;

  set catalogHost(RemoteCatalogHost? host) {
    if (identical(_catalogHost, host)) return;
    _catalogHost = host;
    _sendState();
  }

  TvRemoteHost? get tvRemoteHost => _tvRemoteHost;

  set tvRemoteHost(TvRemoteHost? host) {
    if (identical(_tvRemoteHost, host)) return;
    _tvRemoteHost?.removeListener(_onTvScreenChanged);
    _tvRemoteHost = host;
    host?.addListener(_onTvScreenChanged);
    _sendState();
  }

  void _onTvScreenChanged() {
    if (_socket == null) return;
    _sendState();
  }

  String get kind =>
      Platform.isAndroid ? (appFlavor == 'tv' ? 'tv' : 'phone') : 'desktop';

  /// Online devices other than this one.
  List<CloudDevice> get otherDevices => [
    for (final device in peers.values)
      if (device.id != deviceId) device,
  ]..sort((a, b) => a.name.compareTo(b.name));

  /// Servers signed in on another device but not on this one.
  List<SyncedServer> get pendingServers {
    final local = {
      for (final account in app.accounts)
        (account.serverId, account.userName.toLowerCase()),
    };
    return [
      for (final server in syncedServers.values)
        if (!server.deleted &&
            server.routes.isNotEmpty &&
            !local.contains((server.serverId, server.userName.toLowerCase())))
          server,
    ]..sort((a, b) => a.name.compareTo(b.name));
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  String _defaultName() {
    if (Platform.isAndroid) return appFlavor == 'tv' ? '电视' : '手机';
    var host = '';
    try {
      host = Platform.localHostname.replaceFirst(RegExp(r'\.local$'), '');
    } catch (_) {}
    if (host.isNotEmpty && host.length <= 64) return host;
    return Platform.isMacOS ? 'Mac' : '电脑';
  }

  Future<void> start() async {
    deviceName = _defaultName();
    try {
      _token = await _secrets.read(key: _tokenKey);
      if (_token != null) {
        deviceId = await app.store.deviceId();
        deviceName = await _prefs.getString(_deviceNameKey) ?? deviceName;
        final stored = await _prefs.getString(_userKey);
        try {
          user = CloudUser.fromJson(jsonDecode(stored ?? ''));
        } on Object {
          _token = null;
        }
      }
    } on MissingPluginException {
      // No secure storage on this platform (e.g. tests): no saved session.
      _token = null;
    } catch (error, stack) {
      _token = null;
      recordFailure(error, stack, operation: '读取 Maokai 账号');
    } finally {
      starting = false;
      _changed();
    }
    if (_disposed) return;
    await _bindDiagnostics();
    if (_disposed) return;
    app.addListener(_scheduleLocalCheck);
    playback.addListener(_onPlaybackChanged);
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    if (signedIn) {
      app.cloudUserId = user!.id;
      _scheduleLocalCheck();
      unawaited(_connect());
    }
  }

  Future<void> _bindDiagnostics({bool newSession = false}) async {
    final reporter = diagnostics;
    if (reporter == null) return;
    try {
      if (!reporter.ready) await reporter.initialize();
      final token = _token;
      final owner = user?.id;
      if (!_disposed && token != null && owner != null) {
        await reporter.bind(owner, token, newSession: newSession);
      }
    } catch (error, stack) {
      recordFailure(error, stack, operation: '读取诊断上报设置');
    }
  }

  Future<CloudDeviceInfo> _deviceInfo() async {
    deviceName = await _prefs.getString(_deviceNameKey) ?? deviceName;
    String version = '';
    try {
      version = await appVersion?.call() ?? '';
    } catch (_) {}
    return CloudDeviceInfo(
      id: deviceId ?? await app.store.deviceId(),
      name: deviceName.isEmpty ? _defaultName() : deviceName,
      kind: kind,
      platform: Platform.operatingSystem,
      appVersion: RegExp(r'^[0-9A-Za-z.+-]{0,32}$').hasMatch(version)
          ? version
          : '',
    );
  }

  /// Signs in, or creates the account first when [register] is set.
  Future<void> signIn(
    String username,
    String password, {
    bool register = false,
  }) => _serial(() async {
    final info = await _deviceInfo();
    final session = register
        ? await api.register(username.trim(), password, info)
        : await api.login(username.trim(), password, info);
    await _secrets.write(key: _tokenKey, value: session.token);
    await _prefs.setString(
      _userKey,
      jsonEncode({'id': session.user.id, 'username': session.user.username}),
    );
    _token = session.token;
    user = session.user;
    app.cloudUserId = session.user.id;
    deviceId = info.id;
    _resetAccountSync();
    _localServers = null;
    _localSettings = null;
    syncedServers = const {};
    _serversVersion = 0;
    _settingsVersion = 0;
    lastSynced = null;
    syncError = null;
    _changed();
    await _bindDiagnostics(newSession: true);
    await _sync();
    unawaited(_connect());
  });

  Future<void> signOut() => _serial(() async {
    final token = _token;
    if (token != null) {
      try {
        await api.logout(token);
      } on CloudException {
        // The session is forgotten locally even when the server is unreachable.
      }
    }
    await _forget();
  });

  Future<void> _forget() async {
    _token = null;
    diagnostics?.unbind();
    user = null;
    app.cloudUserId = null;
    _localCheck?.cancel();
    _resetAccountSync();
    await _secrets.delete(key: _tokenKey);
    await _prefs.remove(_userKey);
    _closeSocket();
    _reconnect?.cancel();
    peers = const {};
    syncedServers = const {};
    _localServers = null;
    _localSettings = null;
    _serversVersion = 0;
    _settingsVersion = 0;
    lastSynced = null;
    syncError = null;
    connection = CloudConnection.offline;
    _changed();
  }

  void _resetAccountSync() {
    _accountCipher?.dispose();
    _accountCipher = null;
    _accountsVersion = 0;
    _libraryVersion = 0;
    _localAccounts = null;
  }

  Future<void> rename(String name) async {
    final value = name.trim();
    if (value.isEmpty || value.characters.length > 64) {
      throw const CloudException('bad_device', '设备名称需要 1 到 64 个字符。');
    }
    final token = _token;
    if (token != null) await api.renameDevice(token, value);
    deviceName = value;
    await _prefs.setString(_deviceNameKey, value);
    _changed();
  }

  Future<void> changePassword(String current, String next) async {
    final token = _token;
    if (token == null) return;
    await api.changePassword(token, current, next);
  }

  /// Pulls every document now, then pushes local changes.
  Future<void> syncNow() => _serial(() async {
    await _sync(reportError: true);
  });

  // ---- sync ----

  Future<void> _serial(Future<void> Function() task) {
    final result = _queue.then((_) => task());
    _queue = result.catchError((Object _) {});
    return result;
  }

  void _scheduleLocalCheck() {
    if (!signedIn || _disposed) return;
    _localCheck?.cancel();
    _localCheck = Timer(
      const Duration(milliseconds: 600),
      () => unawaited(_runSync()),
    );
  }

  Future<void> _runSync() => _serial(_sync);

  Future<void> _sync({bool reportError = false}) async {
    if (_disposed || !signedIn || app.loading) return;
    try {
      final libraryDoc = await _pull();
      await _pushLocal();
      await _syncLibrary(libraryDoc);
      syncError = null;
    } on CloudException catch (error, stack) {
      if (error.unauthorized) {
        await _forget();
        if (reportError) rethrow;
        return;
      }
      syncError = recordFailure(error, stack, operation: '同步 Maokai 数据');
    } catch (error, stack) {
      syncError = recordFailure(error, stack, operation: '同步 Maokai 数据');
    }
    _changed();
    if (reportError && syncError != null) throw syncError!;
  }

  Future<Map<String, SyncedServer>> _localSnapshot() async {
    final servers = <String, SyncedServer>{};
    final owned = _accountCipher == null
        ? app.accounts.where((account) => !account.restored).toList()
        : await app.store.accountsForSync(user!.id);
    final active = app.account;
    final accounts = [
      if (active != null && owned.any((account) => account.key == active.key))
        active,
      for (final account in owned)
        if (account.key != active?.key) account,
    ];
    for (final account in accounts) {
      if (servers.containsKey(account.serverId)) continue;
      List<EmbyRoute> routes;
      try {
        routes = await app.store.routes(account);
      } catch (_) {
        routes = [account.route];
      }
      servers[account.serverId] = SyncedServer(
        serverId: account.serverId,
        name: account.serverName,
        userName: account.userName,
        routes: [for (final route in routes) SyncedRoute.fromRoute(route)],
      );
    }
    return servers;
  }

  SyncedSettings _settingsSnapshot() => SyncedSettings(
    originalOnly: app.playback.originalOnly,
    autoplay: app.playback.autoplay,
    bitrate: app.playback.bitrate,
  );

  Future<CloudDoc?> _pull() async {
    final token = _token;
    if (token == null) return null;
    final docs = await api.docs(token);
    CloudDoc? accountsDoc;
    CloudDoc? libraryDoc;
    for (final doc in docs) {
      if (doc.key == serversDocKey) {
        _serversVersion = doc.version;
        syncedServers = decodeServers(doc.data);
      } else if (doc.key == settingsDocKey) {
        _settingsVersion = doc.version;
        await _applySettings(SyncedSettings.fromJson(doc.data));
      } else if (doc.key == embyAccountsDocKey) {
        accountsDoc = doc;
      } else if (doc.key == libraryDocKey) {
        libraryDoc = doc;
      }
    }
    final protectedServers = await _syncAccounts(token, user!.id, accountsDoc);
    if (accountsDoc != null || _accountCipher == null) {
      final accounts = _accountCipher == null
          ? app.accounts
          : await app.store.accountsForSync(user!.id);
      await _applyRoutes(accounts, protectedServers);
    }
    return libraryDoc;
  }

  Future<void> _syncLibrary(CloudDoc? libraryDoc) async {
    final token = _token;
    if (token == null) return;
    final cipher = _accountCipher;
    if (!_disposed && cipher != null && _localAccounts != null) {
      _libraryVersion = await syncLibrary(
        api: api,
        token: token,
        cipher: cipher,
        owner: user!.id,
        // Favorites belong to the Maokai user even for a login kept only
        // on this device. Never claim guest edits from someone else's login.
        ownedAccounts: _localAccounts!.keys.toSet(),
        accounts: {
          for (final key in _localAccounts!.keys) key: app.activityFor(key),
          for (final account in app.accounts)
            account.key: app.activityFor(account.key),
        },
        doc: libraryDoc,
      );
    }
    lastSynced = DateTime.now();
    _changed();
  }

  Future<Set<String>> _syncAccounts(
    String token,
    int owner,
    CloudDoc? doc,
  ) async {
    var cipher = _accountCipher;
    if (cipher == null) {
      final key = await api.embySyncKey(token);
      if (key == null || _disposed) return {};
      cipher = _accountCipher = EmbyAccountCipher(key);
    }
    var remote = await cipher.open(doc);
    final accounts = await app.store.accountsForSync(owner);
    if (doc == null) await _applyRoutes(accounts, const {});
    final routes = <String, List<EmbyRoute>>{};
    final local = <String, SyncedServer>{};
    for (final account in accounts) {
      local[account.key] = SyncedServer.fromAccount(
        account,
        routes[account.serverId] ??= await app.store.routes(account),
      );
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final previous = _localAccounts;
    final changes = <String, SyncedServer>{};
    for (final account in local.values) {
      final cloud = remote[account.key];
      final changed = previous == null
          ? cloud == null ||
                account.authenticatedAt >
                    (cloud.deleted ? cloud.updatedAt : cloud.authenticatedAt)
          : previous[account.key]?.sameContent(account) != true;
      if (changed) changes[account.key] = account.stamped(now);
    }
    for (final removal in (await app.store.syncRemovals(owner)).entries) {
      final account = remote[removal.key];
      if (account != null &&
          !account.deleted &&
          !local.containsKey(removal.key) &&
          removal.value >= account.updatedAt) {
        changes[removal.key] = account.removed(removal.value);
      }
    }
    _accountsVersion = doc?.version ?? 0;
    if (changes.isNotEmpty) {
      remote = await _putAccounts(token, cipher, remote, changes);
    }

    var refreshed = false;
    final device = await app.store.deviceId();
    for (final entry in remote.values) {
      if (_disposed) break;
      if (entry.deleted || identical(entry, changes[entry.key])) continue;
      final restoredRoutes = <EmbyRoute>[];
      for (final route in entry.routes) {
        try {
          restoredRoutes.add(route.toRoute());
        } on EmbyException {
          // Other saved routes can still be restored.
        }
      }
      if (restoredRoutes.isEmpty) continue;
      final restored = await app.store.restoreAccount(
        EmbyAccount(
          serverId: entry.serverId,
          userId: entry.userId!,
          serverName: entry.name,
          userName: entry.userName,
          token: entry.token!,
          route: restoredRoutes.first,
          deviceId: device,
          restored: true,
          authenticatedAt: entry.authenticatedAt,
        ),
        restoredRoutes,
        owner: owner,
        updatedAt: entry.updatedAt,
        expectedToken: local[entry.key]?.token,
      );
      if (restored != null) {
        refreshed = true;
        local[entry.key] = SyncedServer.fromAccount(
          restored.account,
          restored.routes,
        );
      }
    }
    _localAccounts = local;
    if (refreshed && !_disposed) await app.refreshAccounts();
    return {for (final account in remote.values) account.serverId};
  }

  Future<Map<String, SyncedServer>> _putAccounts(
    String token,
    EmbyAccountCipher cipher,
    Map<String, SyncedServer> remote,
    Map<String, SyncedServer> changes,
  ) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final merged = mergeServers(remote, changes);
      try {
        final doc = await api.putDoc(
          token,
          embyAccountsDocKey,
          _accountsVersion,
          await cipher.seal(merged.values),
        );
        _accountsVersion = doc.version;
        return merged;
      } on CloudConflict catch (conflict) {
        _accountsVersion = conflict.current.version;
        remote = await cipher.open(conflict.current);
      }
    }
    throw const CloudException('conflict', '同步冲突未能解决，请稍后重试。');
  }

  /// Adds routes saved on other devices to servers signed in here.
  Future<void> _applyRoutes(
    Iterable<EmbyAccount> accounts,
    Set<String> protectedServers,
  ) async {
    for (final account in accounts) {
      if (account.restored || protectedServers.contains(account.serverId)) {
        continue;
      }
      final remote = syncedServers[account.serverId];
      if (remote == null || remote.deleted) continue;
      final local = await app.store.routes(account);
      for (final route in missingRoutes(remote, local)) {
        try {
          await app.store.saveRoute(
            account,
            EmbyServer(
              route: route.toRoute(),
              id: account.serverId,
              name: account.serverName,
              version: '',
            ),
          );
        } on EmbyException {
          // Skip a route this device cannot use; the others still apply.
        }
      }
    }
  }

  Future<void> _applySettings(SyncedSettings? remote) async {
    if (remote == null) return;
    final appliedAt = await _prefs.getInt(_settingsAtKey) ?? 0;
    if (remote.updatedAt <= appliedAt) return;
    await _prefs.setInt(_settingsAtKey, remote.updatedAt);
    _localSettings = remote;
    if (!remote.sameContent(_settingsSnapshot())) {
      await app.updatePlayback(
        PlaybackPreferences(
          originalOnly: remote.originalOnly,
          autoplay: remote.autoplay,
          bitrate: remote.bitrate,
        ),
      );
    }
  }

  Future<void> _pushLocal() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final current = await _localSnapshot();
    final previous = _localServers;
    _localServers = current;
    final Map<String, SyncedServer> changes;
    if (previous == null) {
      // First look after sign-in or start: upload servers the account lacks.
      changes = {
        for (final server in current.values)
          if (!syncedServers.containsKey(server.serverId))
            server.serverId: server.stamped(now),
      };
    } else {
      changes = localServerChanges(previous, current, now);
    }
    if (changes.isNotEmpty) await _putServers(changes);

    final settings = _settingsSnapshot();
    final before = _localSettings;
    _localSettings = settings;
    if (before == null) {
      // Only seed the account's settings; an existing copy wins at start.
      if (_settingsVersion == 0) await _putSettings(settings.stamped(now));
    } else if (!before.sameContent(settings)) {
      await _putSettings(settings.stamped(now));
    }
  }

  Future<void> _putServers(Map<String, SyncedServer> changes) async {
    final token = _token;
    if (token == null) return;
    for (var attempt = 0; attempt < 4; attempt++) {
      final merged = mergeServers(syncedServers, changes);
      try {
        final doc = await api.putDoc(
          token,
          serversDocKey,
          _serversVersion,
          encodeServers(merged),
        );
        _serversVersion = doc.version;
        syncedServers = merged;
        lastSynced = DateTime.now();
        return;
      } on CloudConflict catch (conflict) {
        _serversVersion = conflict.current.version;
        syncedServers = decodeServers(conflict.current.data);
      }
    }
    throw const CloudException('conflict', '同步冲突未能解决，请稍后重试。');
  }

  Future<void> _putSettings(SyncedSettings settings) async {
    final token = _token;
    if (token == null) return;
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        final doc = await api.putDoc(
          token,
          settingsDocKey,
          _settingsVersion,
          settings.toJson(),
        );
        _settingsVersion = doc.version;
        await _prefs.setInt(_settingsAtKey, settings.updatedAt);
        return;
      } on CloudConflict catch (conflict) {
        _settingsVersion = conflict.current.version;
        final remote = SyncedSettings.fromJson(conflict.current.data);
        if (remote != null && remote.updatedAt > settings.updatedAt) {
          await _applySettings(remote);
          return;
        }
      }
    }
    throw const CloudException('conflict', '同步冲突未能解决，请稍后重试。');
  }

  // ---- remote-control link ----

  /// A laptop can wake with the remote link still in reconnect backoff.
  /// Refresh account devices together with the LAN search.
  void refreshCastDevices() {
    if (signedIn && _socket == null) unawaited(_connect());
  }

  void _onResume() {
    if (!signedIn) return;
    diagnostics?.kick(immediate: true);
    if (_socket == null) {
      _reconnect?.cancel();
      _backoff = const Duration(seconds: 1);
      unawaited(_connect());
    }
    unawaited(_runSync());
  }

  void _onProxyChanged() {
    if (_remoteProxyWrites != 0 || _proxyRevision == globalProxy.revision) {
      return;
    }
    _proxyRevision = globalProxy.revision;
    _reconnectForProxy();
  }

  void _onProxyConnectionChanged() {
    final previous = _proxyConnection;
    _proxyConnection = globalProxy.connection.value;
    _sendState();
    if (_proxyConnection == ProxyConnection.reconnecting ||
        _proxyConnection == ProxyConnection.reachable ||
        _proxyConnection == ProxyConnection.disabled) {
      diagnostics?.kick(immediate: true);
    }
    if (previous == ProxyConnection.reconnecting &&
        _proxyConnection == ProxyConnection.reachable &&
        (_directSocket || _socket == null) &&
        _remoteProxyWrites == 0) {
      _reconnectForProxy();
    }
  }

  void _reconnectForProxy() {
    if (!signedIn || _disposed) return;
    _closeSocket();
    peers = const {};
    _backoff = const Duration(seconds: 1);
    unawaited(_connect());
  }

  Future<void> _connect() async {
    final token = _token;
    if (token == null || _socket != null || _connecting || _disposed) return;
    _connecting = true;
    _reconnect?.cancel();
    connection = CloudConnection.connecting;
    _changed();
    final proxyRevision = globalProxy.revision;
    final useProxy = globalProxy.active != null;
    final directFirst =
        useProxy && _proxyConnection == ProxyConnection.reconnecting;
    bool current() =>
        !_disposed && _token == token && proxyRevision == globalProxy.revision;
    var unauthorized = false;
    try {
      for (final direct in [directFirst, if (useProxy) !directFirst]) {
        if (!current()) return;
        final WebSocket socket;
        try {
          socket = await _dial(token, direct: direct);
        } on Exception catch (error) {
          unauthorized |=
              error is WebSocketException && error.httpStatusCode == 401;
          continue;
        }
        if (!current()) {
          unawaited(socket.close());
          return;
        }
        socket.pingInterval = const Duration(seconds: 15);
        _socket = socket;
        _directSocket = direct;
        api.directControl = direct;
        _backoff = const Duration(seconds: 1);
        connection = CloudConnection.online;
        _frames = socket.listen(
          _onFrame,
          onDone: () => _onClosed(socket),
          onError: (Object _) => _onClosed(socket),
          cancelOnError: true,
        );
        _sentState = null;
        _sendState();
        diagnostics?.kick(immediate: true);
        return;
      }
      if (!current()) return;
      connection = CloudConnection.offline;
      if (unauthorized) {
        try {
          await api.me(token);
        } on CloudException catch (check) {
          if (check.unauthorized && _token == token) {
            await _serial(() async {
              if (_token == token) await _forget();
            });
            return;
          }
        }
      }
      _scheduleReconnect();
    } finally {
      _connecting = false;
      _changed();
      if (!current() && signedIn && !_disposed) unawaited(_connect());
    }
  }

  Future<WebSocket> _dial(String token, {required bool direct}) async {
    final client = globalProxy.httpClient(bypassProxy: direct);
    try {
      return await WebSocket.connect(
        api.webSocketUri.toString(),
        headers: {'authorization': 'Bearer $token'},
        customClient: client,
      ).timeout(const Duration(seconds: 8));
    } finally {
      client.close(force: true);
    }
  }

  void _scheduleReconnect() {
    if (_disposed || !signedIn) return;
    _reconnect?.cancel();
    _reconnect = Timer(_backoff, () => unawaited(_connect()));
    final next = _backoff * 2;
    _backoff = next > const Duration(seconds: 60)
        ? const Duration(seconds: 60)
        : next;
  }

  void _closeSocket() {
    final socket = _socket;
    _socket = null;
    _directSocket = false;
    api.directControl = null;
    unawaited(_frames?.cancel());
    _frames = null;
    if (socket != null) unawaited(socket.close());
    for (final pending in _pending.values) {
      if (!pending.done.isCompleted) {
        pending.done.completeError(const RemoteFailure('与 Maokai 服务器的连接已断开。'));
      }
    }
    _pending.clear();
  }

  void _onClosed(WebSocket socket) {
    if (!identical(_socket, socket)) return;
    _closeSocket();
    peers = const {};
    connection = CloudConnection.offline;
    _changed();
    _scheduleReconnect();
  }

  void _send(Map<String, Object?> message) {
    _socket?.add(jsonEncode(message));
  }

  void _setPeers(Object? devices) {
    if (devices is! List) return;
    peers = {
      for (final device in devices.map(CloudDevice.fromJson).nonNulls)
        device.id: device,
    };
  }

  void _onFrame(Object? frame) {
    if (frame is! String) return;
    final Object? message;
    try {
      message = jsonDecode(frame);
    } on FormatException {
      return;
    }
    if (message is! Map) return;
    switch (message['type']) {
      case 'hello':
        _setPeers(message['devices']);
        _changed();
        unawaited(_runSync());
      case 'presence':
        _setPeers(message['devices']);
        _changed();
      case 'state':
        final from = message['from'];
        final device = peers[from];
        final state = RemoteState.fromJson(
          message['state'],
          at: DateTime.now(),
        );
        if (device != null && state != null) {
          peers = {...peers, device.id: device.copyWith(state: state)};
          _changed();
        }
      case 'command':
        unawaited(_execute(message));
      case 'result':
        final pending = _pending[message['id']];
        if (pending != null && message['from'] == pending.target) {
          _pending.remove(message['id']);
          if (message['ok'] == true) {
            pending.done.complete(message['data']);
          } else {
            final text = message['message'];
            pending.done.completeError(
              RemoteFailure(
                text is String && text.isNotEmpty ? text : '目标设备未能执行指令。',
              ),
            );
          }
        }
      case 'error':
        final pending = _pending.remove(message['id']);
        final text = message['message'];
        if (pending != null) {
          pending.done.completeError(
            RemoteFailure(text is String ? text : '遥控指令发送失败。'),
          );
        }
      case 'sync':
        final key = message['key'];
        final version = message['version'];
        final known = key == serversDocKey
            ? _serversVersion
            : key == settingsDocKey
            ? _settingsVersion
            : key == embyAccountsDocKey
            ? _accountsVersion
            : key == libraryDocKey
            ? _libraryVersion
            : null;
        if (known != null && version is int && version > known) {
          unawaited(_runSync());
        }
    }
  }

  Future<void> _execute(Map<Object?, Object?> message) async {
    final id = message['id'];
    final from = message['from'];
    final command = message['command'];
    final socket = _socket;
    final token = _token;
    if (id is! String ||
        from is! String ||
        command is! String ||
        token == null) {
      return;
    }
    final rawArgs = message['args'];
    final args = {if (rawArgs is Map<String, Object?>) ...rawArgs};
    Map<String, Object?>? data;
    String? errorMessage;
    final settingsCommand = DeviceSettingsCommand.values.asNameMap()[command];
    final changesProxy =
        settingsCommand == DeviceSettingsCommand.setDeviceProxy;
    if (changesProxy) _remoteProxyWrites++;
    try {
      try {
        final catalogCommand = RemoteCatalogCommand.byName[command];
        final tvCommand = TvRemoteCommand.byName[command];
        if (settingsCommand != null) {
          data = await _deviceSettings.execute(settingsCommand, args);
        } else if (tvCommand != null) {
          final host = tvRemoteHost;
          if (host == null) throw const RemoteFailure('目标设备不支持远程界面操控。');
          data = await host.execute(tvCommand, args);
        } else if (catalogCommand == null) {
          data = await playback.execute(command, args);
        } else {
          final host = catalogHost;
          if (host == null) throw const RemoteFailure('目标设备尚未打开 Emby 媒体库。');
          data = await host.execute(catalogCommand, args);
        }
      } on RemoteFailure catch (failure) {
        errorMessage = failure.message;
      } catch (error, stack) {
        final failure = recordFailure(error, stack, operation: '执行遥控指令');
        errorMessage = failure.message;
      }
      if (_socket != socket || _token != token) return;
      final replyMessage = errorMessage ?? '';
      _send({
        'type': 'result',
        'id': id,
        'to': from,
        'ok': errorMessage == null,
        'message': utf8.encode(replyMessage).length <= 512
            ? replyMessage
            : String.fromCharCodes(replyMessage.runes.take(128)),
        'data': ?data,
      });
    } finally {
      if (changesProxy) {
        // Flush the acknowledgement on the old link before changing transport.
        _remoteProxyWrites--;
        _onProxyChanged();
      }
    }
  }

  /// Sends [command] to another device and waits for it to finish.
  Future<void> sendCommand(
    String target,
    String command, [
    Map<String, Object?> args = const {},
  ]) async {
    await _request(target, command, args);
  }

  Future<Map<String, Object?>> requestCatalog(
    String target,
    RemoteCatalogCommand command,
    Map<String, Object?> args,
  ) async {
    final data = await _request(target, command.name, args);
    if (data is Map<String, Object?>) return data;
    throw const RemoteFailure('遥控服务器未返回媒体资料，请确认服务端已更新。');
  }

  Future<Map<String, Object?>> requestSettings(
    String target,
    DeviceSettingsCommand command, [
    Map<String, Object?> args = const {},
  ]) async {
    final data = await _request(target, command.name, args);
    if (data is Map<String, Object?>) return data;
    throw const RemoteFailure('遥控服务器未返回设备设置。');
  }

  Future<Map<String, Object?>?> requestCommand(
    String target,
    String command, [
    Map<String, Object?> args = const {},
  ]) async {
    final data = await _request(target, command, args);
    return data is Map<String, Object?> ? data : null;
  }

  Future<void> sendTvKey(String target, String key) =>
      sendCommand(target, TvRemoteCommand.tvKey.name, {'key': key});

  Future<Map<String, Object?>?> sendTvText(
    String target,
    String text, {
    bool replace = true,
    bool submit = false,
    bool searchIfIdle = false,
  }) => requestCommand(target, TvRemoteCommand.tvText.name, {
    'text': text,
    'replace': replace,
    'submit': submit,
    'searchIfIdle': searchIfIdle,
  });

  Future<void> sendTvTextAction(String target, String action) =>
      sendCommand(target, TvRemoteCommand.tvTextAction.name, {
        'action': action,
      });

  Future<void> sendTvNavigate(
    String target,
    String destination, {
    String? query,
  }) => sendCommand(target, TvRemoteCommand.tvNavigate.name, {
    'target': destination,
    if (query != null && query.isNotEmpty) 'query': query,
  });

  Future<Map<String, Object?>> requestPlayerOptions(String target) async {
    final data = await _request(target, 'getPlayerOptions', const {});
    if (data is Map<String, Object?>) return data;
    throw const RemoteFailure('目标设备未返回播放选项。');
  }

  Future<Object?> _request(
    String target,
    String command,
    Map<String, Object?> args,
  ) async {
    if (_socket == null) {
      throw const RemoteFailure('未连接 Maokai 服务器，请稍后重试。');
    }
    final id = const Uuid().v4();
    final done = Completer<Object?>();
    _pending[id] = (target: target, done: done);
    try {
      _send({
        'type': 'command',
        'id': id,
        'to': target,
        'command': command,
        if (args.isNotEmpty) 'args': args,
      });
      return await done.future.timeout(
        command == 'playItem' ||
                RemoteCatalogCommand.byName.containsKey(command)
            ? _commandTimeout * 2
            : _commandTimeout,
      );
    } on TimeoutException {
      throw const RemoteFailure('目标设备没有响应。');
    } finally {
      _pending.remove(id);
    }
  }

  void _onPlaybackChanged() {
    if (_socket == null) return;
    final state = playback.state;
    final previous = _sentState;
    final elapsed = DateTime.now().difference(_sentAt);
    if (previous == null ||
        (state.differsMaterially(previous) &&
            elapsed > const Duration(milliseconds: 300)) ||
        elapsed > const Duration(seconds: 5)) {
      _sendState();
    } else {
      _stateTimer ??= Timer(const Duration(seconds: 1), () {
        _stateTimer = null;
        _onPlaybackChanged();
      });
    }
  }

  String? _advertisedUdn;

  void _rendererChanged() {
    final renderer = DlnaRendererService.instance;
    if (_advertisedUdn != (renderer.running ? renderer.udn : null)) {
      _sendState();
    }
  }

  void _sendState() {
    _stateTimer?.cancel();
    _stateTimer = null;
    if (_socket == null) return;
    final state = playback.state;
    final renderer = DlnaRendererService.instance;
    _advertisedUdn = renderer.running ? renderer.udn : null;
    _sentState = state;
    _sentAt = DateTime.now();
    _send({
      'type': 'state',
      'state': {
        ...state.toJson(),
        'rendererUdn': ?_advertisedUdn,
        'settingsVersion': remoteSettingsVersion,
        'proxyConnection': globalProxy.connection.value.name,
        if (kind == 'tv' || _tvRemoteHost != null) ...{
          'catalogVersion': remoteCatalogVersion,
          'catalogReady': catalogHost != null,
          'controlVersion': remoteControlVersion,
          if (_tvRemoteHost != null) 'screen': _tvRemoteHost!.screen.toJson(),
        },
      },
    });
  }

  @override
  void dispose() {
    _disposed = true;
    DlnaRendererService.instance.removeListener(_rendererChanged);
    globalProxy.removeListener(_onProxyChanged);
    globalProxy.connection.removeListener(_onProxyConnectionChanged);
    app.removeListener(_scheduleLocalCheck);
    playback.removeListener(_onPlaybackChanged);
    _tvRemoteHost?.removeListener(_onTvScreenChanged);
    _lifecycle?.dispose();
    _localCheck?.cancel();
    _reconnect?.cancel();
    _stateTimer?.cancel();
    _closeSocket();
    diagnostics?.dispose();
    _resetAccountSync();
    api.close();
    super.dispose();
  }
}
