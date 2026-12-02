import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../emby/emby.dart';
import 'client_preferences.dart';

/// Card sizes on TVs and computers. Phones pick a column count instead.
enum CardSize {
  small('小'),
  medium('中'),
  large('大');

  const CardSize(this.label);

  final String label;
}

/// How one library shows its titles, kept per account and library on this
/// device like its sort order.
@immutable
class LibraryDisplay {
  const LibraryDisplay({
    this.list = false,
    this.columns = 2,
    this.size = CardSize.medium,
    this.wide = false,
    this.titles = true,
  });

  factory LibraryDisplay.fromJson(Map<String, dynamic> json) => LibraryDisplay(
    list: json['list'] == true,
    columns: switch (json['columns']) {
      final int value when value >= minColumns && value <= maxColumns => value,
      _ => 2,
    },
    size:
        CardSize.values
            .where((size) => size.name == json['size'])
            .firstOrNull ??
        CardSize.medium,
    wide: json['wide'] == true,
    titles: json['titles'] != false,
  );

  static const minColumns = 2;
  static const maxColumns = 4;

  /// Rows instead of a grid of cards.
  final bool list;

  /// Cards in each row of the grid on phones.
  final int columns;

  /// Card size on TVs and computers.
  final CardSize size;

  /// Landscape artwork instead of posters.
  final bool wide;

  /// Names under the cards of the grid. Rows always show them.
  final bool titles;

  LibraryDisplay copyWith({
    bool? list,
    int? columns,
    CardSize? size,
    bool? wide,
    bool? titles,
  }) => LibraryDisplay(
    list: list ?? this.list,
    columns: columns ?? this.columns,
    size: size ?? this.size,
    wide: wide ?? this.wide,
    titles: titles ?? this.titles,
  );

  Map<String, Object?> toJson() => {
    'list': list,
    'columns': columns,
    'size': size.name,
    'wide': wide,
    'titles': titles,
  };

  @override
  bool operator ==(Object other) =>
      other is LibraryDisplay &&
      other.list == list &&
      other.columns == columns &&
      other.size == size &&
      other.wide == wide &&
      other.titles == titles;

  @override
  int get hashCode => Object.hash(list, columns, size, wide, titles);
}

/// How the home page shows one account's libraries: pinned ones first,
/// the rest in the user's order, and hidden ones left out of the home rows.
/// Libraries the server adds later follow in the server's order.
@immutable
class HomeLibraries {
  const HomeLibraries({
    this.order = const [],
    this.pinned = const {},
    this.hidden = const {},
  });

  factory HomeLibraries.fromJson(Map<String, dynamic> json) {
    List<String> ids(Object? value) =>
        value is List ? value.whereType<String>().toList() : const [];
    return HomeLibraries(
      order: ids(json['order']),
      pinned: ids(json['pinned']).toSet(),
      hidden: ids(json['hidden']).toSet(),
    );
  }

  /// Library IDs in the order the user arranged them.
  final List<String> order;
  final Set<String> pinned;
  final Set<String> hidden;

  bool get arranged => order.isNotEmpty || pinned.isNotEmpty;

  bool isHidden(EmbyItem library) => hidden.contains(library.id);

  /// [libraries] pinned first, then in the user's order, new ones last.
  List<EmbyItem> arrange(List<EmbyItem> libraries) {
    final rank = {for (final (index, id) in order.indexed) id: index};
    int place(EmbyItem library) => rank[library.id] ?? order.length;
    final indexed = libraries.indexed.toList()
      ..sort((a, b) {
        final pin = (pinned.contains(a.$2.id) ? 0 : 1).compareTo(
          pinned.contains(b.$2.id) ? 0 : 1,
        );
        if (pin != 0) return pin;
        final user = place(a.$2).compareTo(place(b.$2));
        return user != 0 ? user : a.$1.compareTo(b.$1);
      });
    return [for (final (_, library) in indexed) library];
  }

  /// The arranged libraries the home page shows.
  List<EmbyItem> visible(List<EmbyItem> libraries) => [
    for (final library in arrange(libraries))
      if (!hidden.contains(library.id)) library,
  ];

  /// Moves [library] one place up or down among those pinned like it.
  /// Returns this unchanged at either end.
  HomeLibraries move(List<EmbyItem> libraries, EmbyItem library, int delta) {
    final current = arrange(libraries);
    final index = current.indexWhere((entry) => entry.id == library.id);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= current.length) return this;
    final pin = pinned.contains(library.id);
    if (pinned.contains(current[target].id) != pin) return this;
    final ids = [for (final entry in current) entry.id];
    ids[index] = ids[target];
    ids[target] = library.id;
    return HomeLibraries(order: ids, pinned: pinned, hidden: hidden);
  }

  /// Pins or unpins [library]. A newly pinned library goes last among the
  /// pinned ones.
  HomeLibraries pin(List<EmbyItem> libraries, EmbyItem library, bool value) {
    final ids = [
      for (final entry in arrange(libraries))
        if (entry.id != library.id) entry.id,
    ];
    final others = {...pinned}..remove(library.id);
    // Either way it lands between the pinned libraries and the rest.
    ids.insert(ids.lastIndexWhere(others.contains) + 1, library.id);
    return HomeLibraries(
      order: ids,
      pinned: value ? {...others, library.id} : others,
      hidden: hidden,
    );
  }

  HomeLibraries hide(EmbyItem library, bool value) => HomeLibraries(
    order: order,
    pinned: pinned,
    hidden: value ? {...hidden, library.id} : ({...hidden}..remove(library.id)),
  );

  Map<String, Object?> toJson() => {
    'order': order,
    'pinned': pinned.toList(),
    'hidden': hidden.toList(),
  };

  @override
  bool operator ==(Object other) =>
      other is HomeLibraries &&
      listEquals(other.order, order) &&
      setEquals(other.pinned, pinned) &&
      setEquals(other.hidden, hidden);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(order),
    Object.hashAllUnordered(pinned),
    Object.hashAllUnordered(hidden),
  );
}

final _homeChanges = Expando<ValueNotifier<int>>('home libraries');

/// Library display options and the home page's library arrangement, kept
/// with the other per-account choices on this device.
extension LibraryPreferences on ClientPreferences {
  String _displayKey(EmbyAccount account, String libraryId) =>
      'library_display.${embyStorageKey([account.key, libraryId])}';

  String _homeKey(EmbyAccount account) =>
      'home_libraries.${embyStorageKey([account.key])}';

  /// Counts saved home arrangements, so pages showing libraries refresh.
  ValueListenable<int> get homeLibraryChanges =>
      _homeChanges[this] ??= ValueNotifier(0);

  Future<Map<String, dynamic>?> _readObject(String key) async {
    final raw = await store.read(key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  Future<LibraryDisplay> libraryDisplay(
    EmbyAccount account,
    String libraryId,
  ) async {
    final json = await _readObject(_displayKey(account, libraryId));
    return json == null
        ? const LibraryDisplay()
        : LibraryDisplay.fromJson(json);
  }

  Future<void> saveLibraryDisplay(
    EmbyAccount account,
    String libraryId,
    LibraryDisplay display,
  ) => store.write(
    _displayKey(account, libraryId),
    jsonEncode(display.toJson()),
  );

  Future<HomeLibraries> homeLibraries(EmbyAccount account) async {
    final json = await _readObject(_homeKey(account));
    return json == null ? const HomeLibraries() : HomeLibraries.fromJson(json);
  }

  Future<void> saveHomeLibraries(
    EmbyAccount account,
    HomeLibraries libraries,
  ) async {
    await store.write(_homeKey(account), jsonEncode(libraries.toJson()));
    final changes = homeLibraryChanges as ValueNotifier<int>;
    changes.value++;
  }
}
