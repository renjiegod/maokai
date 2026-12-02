import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../cloud/remote.dart';
import '../diagnostics.dart';
import '../emby/emby.dart';
import '../playback/playback_hold.dart';
import '../playback/playback_remote.dart';
import '../ui/client_preferences.dart';
import 'credential_store.dart';
import 'lock_credential.dart';

final appLockProvider = Provider<AppLockController>((ref) {
  final lock = AppLockController(onLock: pauseLocalPlayback);
  ref.onDispose(lock.dispose);
  // Media keys and the media session can't start playback behind the lock.
  final hold = PlaybackHold.instance..follow(lock, () => lock.locked);
  ref.onDispose(() => hold.held = false);
  unawaited(lock.load());
  return lock;
});

/// Pauses a title playing on this device when the app locks. A DLNA cast
/// keeps going: it plays on another screen.
Future<void> pauseLocalPlayback() async {
  // Android pauses the player itself when the app leaves the screen
  // (MainActivity.onStop). Pausing again before Flutter hears of it would
  // toggle playback back on, so only a player on screen is paused here.
  if (Platform.isAndroid &&
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
    return;
  }
  final active = RemotePlayback.instance.active;
  if (active is PlaybackRemote) await active.pause();
}

class SecurePreferenceStore implements PreferenceStore {
  SecurePreferenceStore([FlutterSecureStorage? storage])
    : _storage = CredentialStore(storage);

  final CredentialStore _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// The app lock choices kept in preferences. The credential itself lives in
/// secure storage.
class AppLockSettings {
  const AppLockSettings({
    this.enabled = false,
    this.method = LockMethod.pin,
    this.delay = defaultDelay,
    this.autoUnlock = true,
  });

  static const defaultDelay = Duration(seconds: 30);
  static const delays = [
    Duration.zero,
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 5),
  ];

  final bool enabled;
  final LockMethod method;

  /// How long the app may stay in the background before it locks again.
  final Duration delay;

  /// Unlocks as soon as the last PIN digit is entered.
  final bool autoUnlock;

  AppLockSettings copyWith({
    bool? enabled,
    LockMethod? method,
    Duration? delay,
    bool? autoUnlock,
  }) => AppLockSettings(
    enabled: enabled ?? this.enabled,
    method: method ?? this.method,
    delay: delay ?? this.delay,
    autoUnlock: autoUnlock ?? this.autoUnlock,
  );

  factory AppLockSettings.fromJson(Map<String, dynamic> json) {
    final seconds = json['delaySeconds'];
    final delay = seconds is int ? Duration(seconds: seconds) : defaultDelay;
    return AppLockSettings(
      enabled: json['enabled'] == true,
      method: json['method'] == LockMethod.pattern.name
          ? LockMethod.pattern
          : LockMethod.pin,
      delay: delays.contains(delay) ? delay : defaultDelay,
      autoUnlock: json['autoUnlock'] != false,
    );
  }

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'method': method.name,
    'delaySeconds': delay.inSeconds,
    'autoUnlock': autoUnlock,
  };
}

enum UnlockOutcome {
  accepted,

  /// Wrong PIN or pattern. It may have started a cooldown.
  rejected,

  /// Not checked: too many wrong attempts, try again later.
  coolingDown,
}

/// Locks the whole app behind a PIN or pattern on a cold start and after the
/// app spent longer than [AppLockSettings.delay] in the background.
///
/// There is no recovery: clearing the app data removes the lock (and every
/// signed-in account with it).
class AppLockController extends ChangeNotifier with WidgetsBindingObserver {
  AppLockController({
    PreferenceStore? settingsStore,
    PreferenceStore? secretStore,
    this.derive = deriveInBackground,
    this.iterations = lockHashIterations,
    DateTime Function()? clock,
    this.onLock,
    this.leaveApp = SystemNavigator.pop,
    bool observeLifecycle = true,
  }) : _settingsStore = settingsStore ?? SharedPreferenceStore(),
       _secrets = secretStore ?? SecurePreferenceStore(),
       _clock = clock ?? DateTime.now,
       _observing = observeLifecycle {
    // Registered before the app's navigator so a back press on the lock
    // screen does not close pages hidden behind it.
    if (observeLifecycle) WidgetsBinding.instance.addObserver(this);
  }

  static const maxFailures = 5;
  static const cooldown = Duration(seconds: 30);
  static const _settingsKey = 'app_lock.settings';
  static const _credentialKey = 'maokai_app_lock_credential';
  static const _attemptsKey = 'maokai_app_lock_attempts';

  final PreferenceStore _settingsStore;
  final PreferenceStore _secrets;
  final LockKeyDerivation derive;
  final int iterations;
  final DateTime Function() _clock;
  final bool _observing;

  /// Called when the lock engages, to pause playback.
  final Future<void> Function()? onLock;

  /// Sends the app to the background, for back presses on the lock screen.
  final Future<void> Function() leaveApp;

  bool _loading = true;
  bool _locked = false;
  bool _busy = false;
  bool _disposed = false;
  AppDiagnostic? _loadFailure;
  AppLockSettings _settings = const AppLockSettings();
  LockCredential? _credential;
  int _failures = 0;
  DateTime? _blockedUntil;
  DateTime? _hiddenAt;
  Stopwatch? _hiddenFor;

  /// Whether the settings are still being read. The app stays covered.
  bool get loading => _loading;

  /// Whether the lock screen covers the app.
  bool get locked => _locked;

  /// Whether a PIN or pattern is being checked or saved.
  bool get busy => _busy;

  /// Set when the lock is on but its credential could not be read.
  AppDiagnostic? get loadFailure => _loadFailure;

  AppLockSettings get settings => _settings;
  bool get enabled => _settings.enabled && _credential != null;
  LockMethod get method => _credential?.method ?? _settings.method;

  /// The PIN length, used to unlock as soon as the PIN is complete.
  int? get pinLength =>
      _credential?.method == LockMethod.pin ? _credential!.length : null;

  /// Wrong attempts left before the cooldown.
  int get attemptsLeft => maxFailures - _failures;

  /// Time left before another attempt is allowed.
  Duration get cooldownRemaining {
    final until = _blockedUntil;
    if (until == null) return Duration.zero;
    final now = _clock();
    final left = until.difference(now);
    if (left <= Duration.zero) return Duration.zero;
    // The clock was turned back: wait one cooldown from now instead.
    if (left > cooldown) _blockedUntil = now.add(cooldown);
    return left > cooldown ? cooldown : left;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    _loading = true;
    _loadFailure = null;
    _notify();
    try {
      final raw = await _settingsStore.read(_settingsKey);
      final json = raw == null ? null : jsonDecode(raw);
      _settings = json is Map<String, dynamic>
          ? AppLockSettings.fromJson(json)
          : const AppLockSettings();
    } catch (_) {
      // Without readable preferences there is no lock to restore.
      _settings = const AppLockSettings();
    }
    if (_settings.enabled) {
      try {
        final stored = await _secrets.read(_credentialKey);
        _credential = stored == null
            ? null
            : LockCredential.fromJson(jsonDecode(stored));
        _readAttempts(await _secrets.read(_attemptsKey));
        if (_credential != null) {
          _locked = true;
        } else if (CredentialStore.usesMacOSFiles) {
          // A lock from an older build may still have its PIN in Keychain.
          _loadFailure = recordFailure(
            StateError('本机应用锁凭据缺失'),
            StackTrace.current,
            operation: '读取应用锁',
            message: '找不到本机应用锁凭据。若刚升级，请在旧版关闭应用锁后再升级。',
          );
          _locked = true;
        } else {
          // Nothing to check a PIN against, so the lock cannot stay on.
          _settings = _settings.copyWith(enabled: false);
          unawaited(_writeSettings(_settings).catchError((Object _) {}));
        }
      } catch (error, stack) {
        // Fails closed: the lock stays on until the credential can be read.
        _loadFailure = recordFailure(
          error,
          stack,
          operation: '读取应用锁',
          message: '无法读取应用锁，请重试。',
        );
        _locked = true;
      }
    }
    _loading = false;
    _notify();
  }

  void _readAttempts(String? raw) {
    _failures = 0;
    _blockedUntil = null;
    if (raw == null) return;
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return;
      final failures = json['failures'];
      final until = json['blockedUntil'];
      if (failures is int) _failures = failures.clamp(0, maxFailures - 1);
      if (until is int) {
        _blockedUntil = DateTime.fromMillisecondsSinceEpoch(until);
      }
    } on FormatException {
      return;
    }
  }

  Future<void> _saveAttempts() async {
    try {
      if (_failures == 0 && _blockedUntil == null) {
        await _secrets.delete(_attemptsKey);
      } else {
        await _secrets.write(
          _attemptsKey,
          jsonEncode({
            'failures': _failures,
            'blockedUntil': ?_blockedUntil?.millisecondsSinceEpoch,
          }),
        );
      }
    } catch (error, stack) {
      recordFailure(error, stack, operation: '保存应用锁尝试次数');
    }
  }

  Future<void> _writeSettings(AppLockSettings settings) =>
      _settingsStore.write(_settingsKey, jsonEncode(settings.toJson()));

  Future<void> _saveSettings(AppLockSettings settings) async {
    await _writeSettings(settings);
    _settings = settings;
    _notify();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      handleLifecycle(state);

  /// Locks after the whole app was hidden for at least the delay. Losing
  /// focus to another window, a system dialog or picture-in-picture only
  /// makes the app inactive and does not count.
  void handleLifecycle(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        if (_hiddenAt == null) {
          _hiddenAt = _clock();
          _hiddenFor = Stopwatch()..start();
        }
        if (enabled && _settings.delay <= Duration.zero) lockNow();
      case AppLifecycleState.resumed:
        final hiddenAt = _hiddenAt;
        final hiddenFor = _hiddenFor;
        _hiddenAt = null;
        _hiddenFor = null;
        if (hiddenAt == null || hiddenFor == null || !enabled) return;
        // The wall clock counts time asleep; the stopwatch survives the
        // clock being turned back.
        final away = _clock().difference(hiddenAt);
        final elapsed = away > hiddenFor.elapsed ? away : hiddenFor.elapsed;
        if (elapsed >= _settings.delay) lockNow();
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  /// Shows the lock screen if the lock is on.
  void lockNow() {
    if (_locked || !enabled) return;
    _locked = true;
    _notify();
    final pause = onLock;
    if (pause != null) unawaited(pause().catchError((Object _) {}));
  }

  @override
  Future<bool> didPopRoute() async {
    if (!_locked) return false;
    // Back on the lock screen leaves the app instead of closing pages
    // hidden behind it. Platforms without a system back stack stay put.
    unawaited(leaveApp().catchError((Object _) {}));
    return true;
  }

  /// Checks [secret] without unlocking, for changing or turning off the
  /// lock. Wrong attempts count toward the cooldown here too.
  Future<UnlockOutcome> check(String secret) async {
    final credential = _credential;
    if (credential == null || _busy) return UnlockOutcome.rejected;
    if (cooldownRemaining > Duration.zero) return UnlockOutcome.coolingDown;
    _busy = true;
    _notify();
    final bool matches;
    try {
      matches = await credential.verify(secret, derive: derive);
    } finally {
      _busy = false;
    }
    if (matches) {
      if (_failures != 0 || _blockedUntil != null) {
        _failures = 0;
        _blockedUntil = null;
        await _saveAttempts();
      }
      _notify();
      return UnlockOutcome.accepted;
    }
    _failures++;
    if (_failures >= maxFailures) {
      _failures = 0;
      _blockedUntil = _clock().add(cooldown);
    }
    await _saveAttempts();
    _notify();
    return UnlockOutcome.rejected;
  }

  /// Checks [secret] and removes the lock screen when it matches.
  Future<UnlockOutcome> unlock(String secret) async {
    final outcome = await check(secret);
    if (outcome == UnlockOutcome.accepted && _locked) {
      _locked = false;
      _hiddenAt = null;
      _hiddenFor = null;
      _notify();
    }
    return outcome;
  }

  /// Turns the lock on with a new PIN or pattern, replacing the current one.
  /// Callers check the current credential first.
  Future<void> enable(LockMethod method, String secret) async {
    final valid = switch (method) {
      LockMethod.pin => isValidPin(secret),
      LockMethod.pattern => isValidPattern([
        for (final unit in secret.codeUnits) unit - 0x30,
      ]),
    };
    if (!valid) throw ArgumentError.value(secret, 'secret');
    _busy = true;
    _notify();
    try {
      final credential = await LockCredential.create(
        method,
        secret,
        derive: derive,
        iterations: iterations,
      );
      await _secrets.write(_credentialKey, jsonEncode(credential.toJson()));
      _credential = credential;
      _failures = 0;
      _blockedUntil = null;
      await _saveAttempts();
      await _saveSettings(_settings.copyWith(enabled: true, method: method));
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// Turns the lock off. Callers check the current credential first.
  Future<void> disable() async {
    await _saveSettings(_settings.copyWith(enabled: false));
    _credential = null;
    _failures = 0;
    _blockedUntil = null;
    _locked = false;
    _notify();
    await _secrets.delete(_credentialKey);
    await _secrets.delete(_attemptsKey);
  }

  Future<void> setDelay(Duration delay) =>
      _saveSettings(_settings.copyWith(delay: delay));

  Future<void> setAutoUnlock(bool value) =>
      _saveSettings(_settings.copyWith(autoUnlock: value));

  /// Seconds shown in the cooldown message, rounded up.
  int get cooldownSeconds =>
      math.max(0, (cooldownRemaining.inMilliseconds / 1000).ceil());

  @override
  void dispose() {
    _disposed = true;
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
