import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show appFlavor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud/library_sync.dart';
import '../diagnostics.dart';
import '../downloads/download_manager.dart';
import '../downloads/download_repository.dart';
import '../emby/emby.dart';
import '../emby/uhd_account.dart';
import '../metadata/ratings.dart';
import '../network/global_proxy.dart';
import '../playback/decoder_recovery.dart';
import '../playback/engine_factory.dart';
import '../playback/uhd_routes.dart';
import 'admin_access.dart';
import 'client_preferences.dart';

final appControllerProvider = Provider<AppController>((ref) {
  final isTv = appFlavor == 'tv';
  final api = EmbyApi(
    maxImageCacheBytes: isTv ? 10 * 1024 * 1024 : 32 * 1024 * 1024,
    maxImageCacheEntries: isTv ? 64 : 192,
    imageQuality: isTv ? 80 : 88,
  );
  final controller = AppController(api, EmbyStore());
  ref.onDispose(controller.dispose);
  unawaited(controller.load());
  controller.administrators.follow(controller, () => controller.account);
  return controller;
});

class PlaybackPreferences {
  const PlaybackPreferences({
    this.originalOnly = false,
    this.autoplay = true,
    this.bitrate,
  });

  final bool originalOnly;
  final bool autoplay;
  final int? bitrate;
}

class AppController extends ChangeNotifier {
  AppController(
    this.api,
    this.store, {
    ClientPreferences? preferences,
    this._downloads,
    ExternalRatings? ratings,
  }) : preferences = preferences ?? ClientPreferences(),
       ratings = ratings ?? ExternalRatings() {
    globalProxy.addListener(_networkChanged);
    globalProxy.connection.addListener(_proxyConnectionChanged);
  }

  final EmbyApi api;
  final EmbyStore store;
  final uhdRoutes = UhdRoutes();

  /// Search history and library sort choices kept on this device.
  final ClientPreferences preferences;
  late final decoderMemory = DecoderMemory(preferences.store);

  /// Douban and IMDb ratings for detail pages.
  final ExternalRatings ratings;
  late final _prefs = SharedPreferencesAsync();
  DownloadManager? _downloads;

  /// Which signed-in accounts may scan libraries and change metadata.
  late final administrators = AdminAccess(api);

  /// Titles downloaded for offline playback, set up on first use.
  DownloadManager get downloads => _downloads ??= DownloadManager(
    api: api,
    repository: StoreDownloadRepository(store),
    accountFor: (key) => account?.key == key
        ? account
        : accounts.where((entry) => entry.key == key).firstOrNull,
  );

  List<EmbyAccount> accounts = const [];
  EmbyAccount? account;
  int? _cloudUserId;
  int? get cloudUserId => _cloudUserId;
  set cloudUserId(int? owner) {
    if (owner == _cloudUserId) return;
    _cloudUserId = owner;
    for (final activity in _activities.values) {
      activity.reset();
    }
  }

  final _activities = <String, LibraryActivity>{};
  LibraryActivity activityFor(String accountKey) => _activities.putIfAbsent(
    accountKey,
    () => LibraryActivity(
      preferences.store,
      accountKey,
      () => cloudUserId,
      _changed,
    ),
  );

  PlaybackPreferences playback = const PlaybackPreferences();

  /// The Android kernel new players use. It stays on this device; switching
  /// kernels inside the player leaves it unchanged.
  PlayerKernel playerKernel = PlayerKernel.exoplayer;

  /// Whether detail pages look titles up on Douban and IMDb.
  bool externalRatings = true;
  bool loading = true;
  AppDiagnostic? startupError;
  int connectionVersion = 0;
  bool _disposed = false;
  ProxyConnection _proxyConnection = globalProxy.connection.value;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    startupError = null;
    loading = true;
    _changed();
    try {
      accounts = await store.accounts();
      account = await store.activeAccount();
      playback = PlaybackPreferences(
        originalOnly: await _prefs.getBool('original_only') ?? false,
        autoplay: await _prefs.getBool('autoplay_next') ?? true,
        bitrate: await _prefs.getInt('playback_bitrate'),
      );
      playerKernel = PlayerKernel.parse(
        await _prefs.getString('player_kernel'),
      );
      externalRatings = await _prefs.getBool('external_ratings') ?? true;
    } catch (error, stack) {
      startupError = recordFailure(error, stack, operation: '读取本地账号和播放设置');
    } finally {
      loading = false;
      _changed();
    }
  }

  Future<void> signIn(
    EmbyServer server, {
    required String username,
    required String password,
  }) async {
    final syncOwner = cloudUserId;
    final authenticated = await api.login(
      server,
      username: username,
      password: password,
      deviceId: await store.deviceId(),
    );
    await store.saveAccount(authenticated, syncOwner: syncOwner);
    await _activate(authenticated);
  }

  Future<void> selectManualRoute(EmbyAccount selected) async {
    if (supportsUhdAccount(selected.route.baseUri)) {
      await store.setUhdAutoRoute(selected, false);
    }
    await select(selected);
  }

  Future<void> select(EmbyAccount selected, {String? expectedRoute}) async {
    if (expectedRoute == null) {
      await store.setActive(selected);
      await _activate(selected);
    } else {
      await store.selectSavedRoute(selected, expectedRoute: expectedRoute);
      await refreshAccounts();
    }
  }

  void _networkChanged() {
    if (account == null) return;
    connectionVersion++;
    _changed();
  }

  void _proxyConnectionChanged() {
    final previous = _proxyConnection;
    _proxyConnection = globalProxy.connection.value;
    if (previous == ProxyConnection.reconnecting &&
        _proxyConnection == ProxyConnection.reachable) {
      _networkChanged();
    }
  }

  Future<void> _activate(EmbyAccount selected) async {
    accounts = await store.accounts();
    account = selected;
    connectionVersion++;
    _changed();
  }

  Future<void> signOut(EmbyAccount selected) async {
    if (!selected.restored) {
      try {
        await api.logout(selected);
      } on EmbyException {
        // A disconnected or expired account can still be removed on this device.
      }
    }
    await store.removeAccount(selected);
    uhdRoutes.forget(selected);
    accounts = await store.accounts();
    account = await store.activeAccount();
    if (account == null && accounts.isNotEmpty) {
      account = accounts.first;
      await store.setActive(accounts.first);
    }
    connectionVersion++;
    _changed();
  }

  Future<void> refreshAccounts() async {
    accounts = await store.accounts();
    account = await store.activeAccount();
    connectionVersion++;
    _changed();
  }

  Future<void> updatePlayback(PlaybackPreferences preferences) async {
    await _prefs.setBool('original_only', preferences.originalOnly);
    await _prefs.setBool('autoplay_next', preferences.autoplay);
    final bitrate = preferences.bitrate;
    if (bitrate == null) {
      await _prefs.remove('playback_bitrate');
    } else {
      await _prefs.setInt('playback_bitrate', bitrate);
    }
    playback = preferences;
    _changed();
  }

  Future<void> updatePlayerKernel(PlayerKernel kernel) async {
    await _prefs.setString('player_kernel', kernel.name);
    playerKernel = kernel;
    _changed();
  }

  Future<void> updateExternalRatings(bool enabled) async {
    await _prefs.setBool('external_ratings', enabled);
    externalRatings = enabled;
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    globalProxy.removeListener(_networkChanged);
    globalProxy.connection.removeListener(_proxyConnectionChanged);
    for (final activity in _activities.values) {
      activity.dispose();
    }
    _downloads?.dispose();
    administrators.dispose();
    api.close();
    unawaited(
      store.close().catchError((Object error, StackTrace stack) {
        recordFailure(error, stack, operation: '关闭本地数据库');
      }),
    );
    super.dispose();
  }
}
