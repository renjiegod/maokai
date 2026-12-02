import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/library_display.dart';
import 'package:maokai/ui/library_preferences.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:maokai/ui/media_widgets.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

final _movies = fakeLibrary('lib-movies', '电影', 'movies');
final _shows = fakeLibrary('lib-shows', '电视剧', 'tvshows');

final _friend = EmbyAccount(
  serverId: 'server',
  userId: 'friend',
  serverName: '家庭媒体库',
  userName: 'Friend',
  token: 'token-2',
  deviceId: 'device',
  route: libraryAccount.route,
);

void _setup(LibraryApi api) => api.onBrowse = (_) => EmbyPage([
  EmbyItem(
    id: 'm1',
    name: '沙丘',
    type: 'Movie',
    productionYear: 2021,
    communityRating: 8.1,
    overview: '保罗来到了沙漠星球。',
  ),
  fakeMovie('m2', '星际穿越'),
], total: 2);

Future<LibraryApi> _library(
  WidgetTester tester,
  ClientPreferences preferences, {
  EmbyItem? library,
  bool television = false,
  Size? size,
}) async {
  // A fresh page, as when the library is opened again.
  await tester.pumpWidget(const SizedBox());
  return pumpScope(
    tester,
    (scope) => LibraryPage(scope: scope, library: library ?? _movies),
    television: television,
    size: size,
    setup: _setup,
    preferences: preferences,
  );
}

void main() {
  group('saved choices', () {
    test('display options are kept per account and library', () async {
      final store = MemoryPreferenceStore();
      final preferences = ClientPreferences(store);
      const display = LibraryDisplay(
        list: true,
        columns: 4,
        size: CardSize.large,
        wide: true,
        titles: false,
      );

      expect(
        await preferences.libraryDisplay(libraryAccount, 'lib-movies'),
        const LibraryDisplay(),
      );
      await preferences.saveLibraryDisplay(
        libraryAccount,
        'lib-movies',
        display,
      );

      expect(
        await preferences.libraryDisplay(libraryAccount, 'lib-movies'),
        display,
      );
      expect(
        await ClientPreferences(store)
            .libraryDisplay(libraryAccount, 'lib-movies'),
        display,
        reason: 'read back after a restart',
      );
      expect(
        await preferences.libraryDisplay(libraryAccount, 'lib-shows'),
        const LibraryDisplay(),
      );
      expect(
        await preferences.libraryDisplay(_friend, 'lib-movies'),
        const LibraryDisplay(),
      );
      expect(
        store.values.keys.where((key) => key.startsWith('library_display.')),
        hasLength(1),
      );

      // Damaged or out-of-range values fall back to the defaults.
      expect(
        LibraryDisplay.fromJson(const {'columns': 9, 'size': 'huge'}),
        const LibraryDisplay(),
      );
      store.values[store.values.keys.single] = 'not json';
      expect(
        await preferences.libraryDisplay(libraryAccount, 'lib-movies'),
        const LibraryDisplay(),
      );
    });

    test('home libraries are ordered, pinned and hidden per account', () async {
      final store = MemoryPreferenceStore();
      final preferences = ClientPreferences(store);
      final libraries = [
        fakeLibrary('a', '电影', 'movies'),
        fakeLibrary('b', '电视剧', 'tvshows'),
        fakeLibrary('c', '纪录片', 'movies'),
        fakeLibrary('d', '动画', 'tvshows'),
      ];
      List<String> names(List<EmbyItem> items) => [
        for (final item in items) item.name,
      ];
      var home = const HomeLibraries();
      expect(names(home.arrange(libraries)), ['电影', '电视剧', '纪录片', '动画']);

      home = home.move(libraries, libraries[2], -1);
      expect(names(home.arrange(libraries)), ['电影', '纪录片', '电视剧', '动画']);
      home = home.pin(libraries, libraries[3], true);
      expect(names(home.arrange(libraries)), ['动画', '电影', '纪录片', '电视剧']);
      expect(
        home.move(libraries, libraries[0], -1),
        home,
        reason: 'unpinned ones stay below the pinned',
      );
      expect(home.move(libraries, libraries[3], -1), home, reason: 'first');
      home = home.hide(libraries[1], true);
      expect(names(home.visible(libraries)), ['动画', '电影', '纪录片']);

      final changes = <int>[];
      preferences.homeLibraryChanges.addListener(
        () => changes.add(preferences.homeLibraryChanges.value),
      );
      await preferences.saveHomeLibraries(libraryAccount, home);
      expect(changes, [1]);
      final saved = await ClientPreferences(store)
          .homeLibraries(libraryAccount);
      expect(saved, home);
      expect(await preferences.homeLibraries(_friend), const HomeLibraries());

      // A library added on the server later comes after the arranged ones.
      final added = [...libraries, fakeLibrary('e', '演唱会', 'musicvideos')];
      expect(names(saved.visible(added)), ['动画', '电影', '纪录片', '演唱会']);
      final unpinned = saved.pin(added, libraries[3], false);
      expect(names(unpinned.arrange(added)), ['动画', '电影', '纪录片', '电视剧', '演唱会']);
      expect(unpinned.pinned, isEmpty);
    });
  });

  testWidgets('the standard display keeps the old grid', (tester) async {
    sizeView(tester);
    late CatalogLayout layout;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            layout = CatalogLayout.of(
              context,
              const LibraryDisplay(),
              width: 1212,
              television: false,
            );
            return const SizedBox();
          },
        ),
      ),
    );
    expect(layout.columns, (1212 / 151).floor());
  });

  testWidgets('a library remembers list rows, and wide cards without titles', (
    tester,
  ) async {
    final preferences = ClientPreferences(MemoryPreferenceStore());
    await _library(tester, preferences);
    expect(find.byType(MediaCard), findsNWidgets(2));

    await tester.tap(find.text('显示'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('列表'));
    await tester.pumpAndSettle();
    expect(find.text('标题'), findsNothing, reason: 'rows always show names');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(MediaCard), findsNWidgets(2), reason: 'only a draft');

    await tester.tap(find.text('显示'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('列表'));
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.byType(MediaCard), findsNothing);
    expect(find.text('保罗来到了沙漠星球。'), findsOneWidget);
    expect(find.text('2021 · 电影 · ★ 8.1'), findsOneWidget);
    expect(
      await preferences.libraryDisplay(libraryAccount, 'lib-movies'),
      const LibraryDisplay(list: true),
    );

    // Another library keeps its own choice.
    await _library(tester, preferences, library: _shows);
    expect(find.byType(MediaCard), findsNWidgets(2));
    await _library(tester, preferences);
    expect(find.text('保罗来到了沙漠星球。'), findsOneWidget);

    await tester.tap(find.text('显示'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('网格'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('横图'));
    await tester.tap(find.text('大'));
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.byType(LandscapeCard), findsNWidgets(2));

    await tester.tap(find.text('显示'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐藏'));
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.byType(LandscapeCard), findsNothing);
    expect(find.text('星际穿越'), findsNothing);
    expect(find.bySemanticsLabel('星际穿越'), findsOneWidget);
    expect(
      await preferences.libraryDisplay(libraryAccount, 'lib-movies'),
      const LibraryDisplay(size: CardSize.large, wide: true, titles: false),
    );

    await tester.tap(find.text('显示'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复默认'));
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.byType(MediaCard), findsNWidgets(2));
  });

  testWidgets('phones pick two to four columns', (tester) async {
    final preferences = ClientPreferences(MemoryPreferenceStore());
    await _library(tester, preferences, size: const Size(400, 900));
    double cardWidth() => tester.getSize(find.byType(MediaCard).first).width;
    // Two columns between the 18 px gutters, as before.
    expect(cardWidth(), closeTo((364 - 12) / 2, 0.5));

    await tester.tap(find.text('显示'));
    await tester.pumpAndSettle();
    expect(find.text('大'), findsNothing);
    await tester.tap(find.text('4 个'));
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(cardWidth(), closeTo((364 - 36) / 4, 0.5));
    expect(
      (await preferences.libraryDisplay(libraryAccount, 'lib-movies')).columns,
      4,
    );

    // Landscape cards come one fewer per row, and the choices say so.
    await tester.tap(find.text('显示'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('横图'));
    await tester.pumpAndSettle();
    expect(find.text('4 个'), findsNothing);
    final chips = tester.widgetList<ChoiceChip>(
      find.ancestor(
        of: find.textContaining(' 个'),
        matching: find.byType(ChoiceChip),
      ),
    );
    expect(
      [for (final chip in chips) ((chip.label as Text).data, chip.selected)],
      [('1 个', false), ('2 个', false), ('3 个', true)],
    );
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(LandscapeCard).first).width,
      closeTo((364 - 24) / 3, 0.5),
    );
  });

  testWidgets('on TV the remote changes the display, and Back drops the '
      'draft', (tester) async {
    final preferences = ClientPreferences(MemoryPreferenceStore());
    await _library(tester, preferences, television: true);
    Future<void> press(LogicalKeyboardKey key) => pressKey(tester, key);
    Future<void> reach(Finder target, LogicalKeyboardKey key) async {
      for (var i = 0; i < 8 && !isFocused(target); i++) {
        await press(key);
      }
      expect(isFocused(target), isTrue);
    }

    final button = find.widgetWithText(OutlinedButton, '显示');
    await press(LogicalKeyboardKey.arrowDown);
    await reach(button, LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect(isFocused(find.widgetWithText(ChoiceChip, '网格')), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(MediaCard), findsNWidgets(2));
    expect(isFocused(button), isTrue);

    await press(LogicalKeyboardKey.select);
    await press(LogicalKeyboardKey.arrowRight);
    expect(isFocused(find.widgetWithText(ChoiceChip, '列表')), isTrue);
    await press(LogicalKeyboardKey.select);
    // Down leads out of the choices to the buttons, then right to 确定.
    await reach(
      find.widgetWithText(TextButton, '恢复默认'),
      LogicalKeyboardKey.arrowDown,
    );
    await reach(
      find.widgetWithText(FilledButton, '确定'),
      LogicalKeyboardKey.arrowRight,
    );
    await press(LogicalKeyboardKey.select);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(MediaCard), findsNothing);
    expect(find.text('保罗来到了沙漠星球。'), findsOneWidget);
    expect(isFocused(button), isTrue);
    expect(
      (await preferences.libraryDisplay(libraryAccount, 'lib-movies')).list,
      isTrue,
    );
    expect(find.byType(FocusCard), findsWidgets);
  });
}
