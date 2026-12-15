import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../emby/emby.dart';
import '../ui/client_preferences.dart';
import 'cloud_api.dart';
import 'cloud_sync.dart';

const libraryDocKey = 'emby-library';

/// Emby owns playlist membership, entry IDs and order. Each successful edit
/// changes a nonce so even two simultaneous edits cause a fresh Emby read.
/// A local nonce is an unacknowledged edit, not a copy of the cloud nonce.
class LibraryState {
  const LibraryState({this.playlists, this.favorites = const {}});

  final String? playlists;

  /// Positive UTC milliseconds mark additions, negative ones mark removals.
  /// Keep removals so a device returning after a long absence cannot restore
  /// an obsolete favorite. Signed-in clients use this journal for membership;
  /// the item IDs only have meaning within their source account.
  final Map<String, int> favorites;

  factory LibraryState.decode(Object? data) {
    if (data is! Map || data['favorites'] is! Map) {
      throw const FormatException();
    }
    return LibraryState(
      playlists: data['playlists'] as String?,
      favorites: Map<String, int>.from(data['favorites'] as Map),
    );
  }

  Map<String, Object?> toJson() => {
    'playlists': ?playlists,
    'favorites': favorites,
  };

  LibraryState merge(LibraryState local) {
    final merged = {...favorites};
    for (final MapEntry(:key, :value) in local.favorites.entries) {
      final old = merged[key] ?? 0;
      if (value.abs() > old.abs() ||
          (value.abs() == old.abs() && value < old)) {
        merged[key] = value;
      }
    }
    return LibraryState(
      playlists: local.playlists ?? playlists,
      favorites: merged,
    );
  }

  bool sameAs(LibraryState other) =>
      playlists == other.playlists && mapEquals(favorites, other.favorites);
}

/// A journal per Emby server and user. Serialize only local preference work:
/// an Emby edit never needs to wait for a cloud request to return.
class LibraryActivity {
  LibraryActivity(this._store, this._account, this._owner, this._schedule);

  final PreferenceStore _store;
  final String _account;
  final int? Function() _owner;
  final VoidCallback _schedule;
  final playlistsChanged = ValueNotifier(0);
  final favoritesChanged = ValueNotifier(0);
  Future<void> _queue = Future.value();
  String? _seenPlaylist;
  bool _disposed = false;

  String _key(int? owner) => 'library.${owner ?? "local"}.$_account';

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<LibraryState> _read(int? owner) async {
    final raw = await _store.read(_key(owner));
    return raw == null
        ? const LibraryState()
        : LibraryState.decode(jsonDecode(raw));
  }

  Future<void> _write(int? owner, LibraryState state) =>
      _store.write(_key(owner), jsonEncode(state.toJson()));

  int? get owner => _owner();

  Future<Map<String, int>> favoriteTimes() async {
    final owner = _owner();
    try {
      return await _serial(() async => (await _read(owner)).favorites);
    } catch (error, stack) {
      if (owner != null) rethrow;
      recordFailure(error, stack, operation: '读取收藏时间');
      return const {};
    }
  }

  /// A Maokai favorite belongs to this owner even on a shared Emby login.
  /// A failed local write must not appear to have succeeded.
  Future<int> saveFavorites(
    int owner,
    Iterable<EmbyItem> items, {
    bool remove = false,
    bool importing = false,
  }) => _serial(() async {
    final state = await _read(owner);
    final favorites = {...state.favorites};
    final now = DateTime.now().millisecondsSinceEpoch;
    var count = 0;
    for (final item in items) {
      if (item.id.isEmpty) continue;
      final previous = favorites[item.id] ?? 0;
      if (importing && previous != 0) continue;
      final date = importing
          ? (item.userData.favoritedAt ?? item.dateCreated)
                ?.millisecondsSinceEpoch
          : null;
      final time = date != null && date > 0 ? date : now;
      final at = time > previous.abs() ? time : previous.abs() + 1;
      favorites[item.id] = remove ? -at : at;
      count++;
    }
    if (count > 0) {
      await _write(
        owner,
        LibraryState(playlists: state.playlists, favorites: favorites),
      );
      if (!_disposed && owner == _owner()) {
        favoritesChanged.value++;
        _schedule();
      }
    }
    return count;
  });

  /// Capture the owner before starting the Emby request, including when a
  /// user switches Maokai accounts while the request is in flight.
  Future<T> edit<T>(
    Future<T> Function() request, {
    String? itemId,
    bool favorite = true,
  }) async {
    final owner = _owner();
    final result = await request();
    try {
      await _serial(() async {
        final state = await _read(owner);
        if (itemId == null) {
          await _write(
            owner,
            LibraryState(
              playlists: const Uuid().v4(),
              favorites: state.favorites,
            ),
          );
        } else {
          final now = DateTime.now().millisecondsSinceEpoch;
          final previous = state.favorites[itemId]?.abs() ?? 0;
          final at = now > previous ? now : previous + 1;
          await _write(
            owner,
            LibraryState(
              playlists: state.playlists,
              favorites: {...state.favorites, itemId: favorite ? at : -at},
            ),
          );
        }
      });
      if (!_disposed) _schedule();
    } catch (error, stack) {
      // The write already succeeded on Emby. Never ask the user to append
      // the item again just because local storage was unavailable.
      recordFailure(error, stack, operation: '保存媒体库同步记录');
    }
    return result;
  }

  /// Only a Maokai account that owns this Emby login may claim local edits.
  Future<LibraryState> snapshot(int owner, {bool claimLocal = true}) =>
      _serial(() async {
        final state = await _read(owner);
        if (!claimLocal) return LibraryState(favorites: state.favorites);
        final local = await _read(null);
        if (local.playlists == null && local.favorites.isEmpty) return state;
        final claimed = state.merge(local);
        await _write(owner, claimed);
        await _store.delete(_key(null));
        if (!_disposed &&
            owner == _owner() &&
            !mapEquals(state.favorites, claimed.favorites)) {
          favoritesChanged.value++;
        }
        return claimed;
      });

  Future<void> apply(int owner, LibraryState remote) => _serial(() async {
    final current = await _read(owner);
    final next = LibraryState(
      playlists: current.playlists == remote.playlists
          ? null
          : current.playlists,
      favorites: remote.merge(current).favorites,
    );
    if (!next.sameAs(current)) await _write(owner, next);
    if (_disposed || owner != _owner()) return;
    if (!mapEquals(current.favorites, next.favorites)) favoritesChanged.value++;
    if (remote.playlists != _seenPlaylist) {
      _seenPlaylist = remote.playlists;
      playlistsChanged.value++;
    }
  });

  void reset() {
    _seenPlaylist = null;
    favoritesChanged.value++;
  }

  void dispose() {
    _disposed = true;
    playlistsChanged.dispose();
    favoritesChanged.dispose();
  }
}

Future<int> syncLibrary({
  required CloudApi api,
  required String token,
  required EmbyAccountCipher cipher,
  required int owner,
  required Map<String, LibraryActivity> accounts,
  required CloudDoc? doc,
  Set<String>? ownedAccounts,
}) async {
  final local = {
    for (final entry in accounts.entries)
      entry.key: await entry.value.snapshot(
        owner,
        claimLocal: ownedAccounts?.contains(entry.key) ?? true,
      ),
  };
  for (var attempt = 0; attempt < 4; attempt++) {
    final data = await cipher.openLibrary(doc);
    final merged = {...data};
    var dirty = false;
    for (final entry in local.entries) {
      final cloud = data.containsKey(entry.key)
          ? LibraryState.decode(data[entry.key])
          : const LibraryState();
      final next = cloud.merge(entry.value);
      if (!next.sameAs(cloud)) {
        merged[entry.key] = next.toJson();
        dirty = true;
      }
    }
    if (dirty) {
      try {
        final encrypted = await cipher.sealLibrary(merged);
        // The wire envelope is ASCII. Never truncate the document or discard
        // older removal records to fit the server's per-document limit.
        if (jsonEncode(encrypted).length > 256 * 1024) {
          throw const CloudException('library_too_large', '媒体库同步记录超过服务器大小限制。');
        }
        doc = await api.putDoc(
          token,
          libraryDocKey,
          doc?.version ?? 0,
          encrypted,
        );
      } on CloudConflict catch (conflict) {
        doc = conflict.current;
        continue;
      }
    }
    for (final entry in accounts.entries) {
      if (merged.containsKey(entry.key)) {
        await entry.value.apply(owner, LibraryState.decode(merged[entry.key]));
      }
    }
    return doc?.version ?? 0;
  }
  throw const CloudException('conflict', '媒体库同步冲突，请稍后重试。');
}
