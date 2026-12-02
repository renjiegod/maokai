import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../emby/emby.dart';

/// String storage behind [ClientPreferences], replaceable in tests.
abstract interface class PreferenceStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SharedPreferenceStore implements PreferenceStore {
  // Created on first use so widget tests without the plugin can build pages
  // that never touch preferences.
  late final _prefs = SharedPreferencesAsync();

  @override
  Future<String?> read(String key) => _prefs.getString(key);

  @override
  Future<void> write(String key, String value) => _prefs.setString(key, value);

  @override
  Future<void> delete(String key) => _prefs.remove(key);
}

class MemoryPreferenceStore implements PreferenceStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// How a library page was last sorted and filtered.
class LibraryView {
  const LibraryView({
    this.sortBy = 'SortName',
    this.descending = false,
    this.tab,
  });

  factory LibraryView.fromJson(Map<String, dynamic> json) => LibraryView(
    sortBy: json['sortBy'] is String ? json['sortBy'] as String : 'SortName',
    descending: json['descending'] == true,
    tab: json['tab'] is String ? json['tab'] as String : null,
  );

  /// Comma-separated Emby sort fields.
  final String sortBy;
  final bool descending;

  /// The selected content tab, such as Movie, Series or BoxSet.
  final String? tab;

  Map<String, Object?> toJson() => {
    'sortBy': sortBy,
    'descending': descending,
    'tab': ?tab,
  };
}

/// Small per-account choices kept on this device: search history and the
/// sort order of each library. Nothing here is synced or sensitive.
class ClientPreferences {
  ClientPreferences([PreferenceStore? store])
    : _store = store ?? SharedPreferenceStore();

  static const searchHistoryLimit = 12;

  final PreferenceStore _store;

  /// For choices kept by other parts of the UI, such as library display
  /// options.
  PreferenceStore get store => _store;

  String _searchKey(EmbyAccount account) => 'search_history.${account.key}';

  String _libraryKey(EmbyAccount account, String libraryId) =>
      'library_view.${embyStorageKey([account.key, libraryId])}';

  Future<List<String>> searchHistory(EmbyAccount account) async {
    final raw = await _store.read(_searchKey(account));
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(raw);
      return decoded is List
          ? decoded.whereType<String>().take(searchHistoryLimit).toList()
          : const [];
    } on FormatException {
      return const [];
    }
  }

  /// Puts [term] first, without duplicates, and returns the new history.
  Future<List<String>> rememberSearch(EmbyAccount account, String term) async {
    final query = term.trim();
    final history = await searchHistory(account);
    if (query.isEmpty) return history;
    final updated = [
      query,
      ...history.where((entry) => entry.toLowerCase() != query.toLowerCase()),
    ].take(searchHistoryLimit).toList();
    await _store.write(_searchKey(account), jsonEncode(updated));
    return updated;
  }

  Future<List<String>> forgetSearch(EmbyAccount account, String term) async {
    final updated = (await searchHistory(account))
        .where((entry) => entry != term)
        .toList();
    await _store.write(_searchKey(account), jsonEncode(updated));
    return updated;
  }

  Future<void> clearSearchHistory(EmbyAccount account) =>
      _store.delete(_searchKey(account));

  Future<LibraryView?> libraryView(
    EmbyAccount account,
    String libraryId,
  ) async {
    final raw = await _store.read(_libraryKey(account, libraryId));
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic>
          ? LibraryView.fromJson(decoded)
          : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> saveLibraryView(
    EmbyAccount account,
    String libraryId,
    LibraryView view,
  ) => _store.write(_libraryKey(account, libraryId), jsonEncode(view.toJson()));
}
