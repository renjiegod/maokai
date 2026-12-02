import 'dart:async';

import 'package:flutter/foundation.dart';

import '../emby/emby.dart';

typedef _AccountKey = (String server, String user, String token);

/// Which signed-in Emby users manage their server. Library scans, metadata
/// refreshes and matching need such an account, so the app shows them only
/// then.
class AdminAccess extends ChangeNotifier {
  AdminAccess(this._api);

  /// How long to wait before asking again after a check failed.
  static const retryDelays = [
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
  ];

  final EmbyApi _api;
  final _known = <_AccountKey, bool>{};
  final _checks = <_AccountKey, Future<bool>>{};
  final _failures = <_AccountKey, int>{};
  final _retries = <_AccountKey, Timer>{};
  _AccountKey? _followed;
  VoidCallback? _unfollow;
  bool _disposed = false;

  static _AccountKey _key(EmbyAccount account) =>
      (account.serverId, account.userId, account.token);

  /// Whether [account] is known to be an administrator.
  bool allows(EmbyAccount? account) =>
      account != null && _known[_key(account)] == true;

  /// Asks the server whether [account] is an administrator. Answers are
  /// kept; a failed check counts as no until it is made again.
  Future<bool> check(EmbyAccount account) {
    final key = _key(account);
    final known = _known[key];
    if (known != null) return Future.value(known);
    final pending = _checks[key];
    if (pending != null) return pending;
    final check = _check(account, key);
    _checks[key] = check;
    unawaited(
      check.whenComplete(() {
        if (identical(_checks[key], check)) _checks.remove(key);
      }),
    );
    return check;
  }

  Future<bool> _check(EmbyAccount account, _AccountKey key) async {
    try {
      final administrator = await _api.isAdministrator(account);
      if (!_disposed) {
        _failures.remove(key);
        _known[key] = administrator;
        if (administrator) notifyListeners();
      }
      return administrator;
    } catch (_) {
      // The request has logged the failure.
      if (!_disposed) _retry(account, key);
      return false;
    }
  }

  void _retry(EmbyAccount account, _AccountKey key) {
    if (_followed != key) return;
    final failures = _failures[key] = (_failures[key] ?? 0) + 1;
    if (failures > retryDelays.length) return;
    _retries[key]?.cancel();
    _retries[key] = Timer(retryDelays[failures - 1], () {
      _retries.remove(key);
      if (!_disposed && _followed == key) unawaited(check(account));
    });
  }

  /// Checks the account [active] gives each time [source] changes, such as
  /// the app's signed-in account, and tries again later when the server
  /// cannot be reached.
  void follow(Listenable source, EmbyAccount? Function() active) {
    _unfollow?.call();
    void update() {
      final account = active();
      final key = account == null ? null : _key(account);
      if (key == _followed) return;
      _followed = key;
      if (account != null) unawaited(check(account));
    }

    source.addListener(update);
    _unfollow = () => source.removeListener(update);
    update();
  }

  @override
  void dispose() {
    _disposed = true;
    _unfollow?.call();
    _unfollow = null;
    for (final timer in _retries.values) {
      timer.cancel();
    }
    _retries.clear();
    super.dispose();
  }
}
