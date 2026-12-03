import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/home_libraries.dart';
import 'package:maokai/ui/home_view.dart';
import 'package:maokai/ui/library_preferences.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

final _films = fakeLibrary('lib-films', '电影', 'movies');
final _shows = fakeLibrary('lib-shows', '电视剧', 'tvshows');
final _docs = fakeLibrary('lib-docs', '纪录片', 'movies');
final _music = fakeLibrary('lib-music', '音乐', 'music');

EmbyItem _added(String id, String name, String type, int day) => EmbyItem(
  id: id,
  name: name,
  type: type,
  dateCreated: DateTime.utc(2026, 11, day),
);

void _setup(LibraryApi api) {
  api.libraries = [_films, _shows, _docs, _music];
  final dune = _added('m1', '沙丘', 'Movie', 1);
  final mirror = _added('s1', '黑镜', 'Series', 20);
  final planet = _added('d1', '地球脉动', 'Movie', 10);
  api.latestByLibrary.addAll({
    null: [mirror, planet, dune],
    'lib-films': [dune],
    'lib-shows': [mirror],
    'lib-docs': [planet],
  });
}

/// The library cards of the 媒体库 row, top to bottom and left to right.
List<String> _strip(WidgetTester tester) {
  final cards = find.descendant(
    of: find.byType(LibraryStrip),
    matching: find.byType(Text),
  );
  return [
    for (final element in cards.evaluate()) (element.widget as Text).data ?? '',
  ];
}

void main() {
  testWidgets('the management page orders, pins and hides libraries', (
    tester,
  ) async {
    final preferences = ClientPreferences(MemoryPreferenceStore());
    await pumpScope(
      tester,
      (scope) => HomeLibrariesPage(
        controller: scope.controller,
        account: scope.account,
        television: false,
      ),
      setup: _setup,
      preferences: preferences,
    );
    Future<HomeLibraries> saved() => preferences.homeLibraries(libraryAccount);
    Finder control(String library, String tooltip) => find.descendant(
      of: find.ancestor(of: find.text(library), matching: find.byType(Row)),
      matching: find.byTooltip(tooltip),
    );

    expect(find.text('电影'), findsOneWidget);
    expect(find.text('在首页显示'), findsNWidgets(4));

    await tester.tap(control('纪录片', '上移').first);
    await tester.pumpAndSettle();
    expect(itemIds((await saved()).arrange(_libraries)), [
      'lib-films',
      'lib-docs',
      'lib-shows',
      'lib-music',
    ]);

    await tester.tap(control('电视剧', '置顶').first);
    await tester.pumpAndSettle();
    expect(find.text('已置顶 · 在首页显示'), findsOneWidget);
    await tester.tap(control('音乐', '在首页隐藏').first);
    await tester.pumpAndSettle();
    expect(find.text('首页已隐藏'), findsOneWidget);
    expect(control('音乐', '在首页显示'), findsOneWidget);
    final arranged = await saved();
    expect(itemIds(arranged.arrange(_libraries)), [
      'lib-shows',
      'lib-films',
      'lib-docs',
      'lib-music',
    ]);
    expect(itemIds(arranged.visible(_libraries)), [
      'lib-shows',
      'lib-films',
      'lib-docs',
    ]);

    // The first library cannot go higher; the button stays usable.
    await tester.tap(control('电视剧', '上移').first);
    await tester.pumpAndSettle();
    expect(await saved(), arranged);

    await tester.tap(find.byTooltip('恢复默认'));
    await tester.pumpAndSettle();
    expect(await saved(), const HomeLibraries());
    expect(find.text('首页已隐藏'), findsNothing);
  });

  testWidgets('home leaves hidden libraries out and follows the order', (
    tester,
  ) async {
    final preferences = ClientPreferences(MemoryPreferenceStore());
    await pumpScope(
      tester,
      (scope) => Scaffold(
        body: HomeView(
          scope: scope,
          revision: 0,
          onPlay: (_) async {},
          onLibrary: (_) async {},
        ),
      ),
      size: const Size(1280, 2600),
      setup: _setup,
      preferences: preferences,
    );
    expect(_strip(tester), ['电影', '电视剧', '纪录片', '音乐']);
    expect(find.text('黑镜'), findsWidgets);
    expect(find.text('电视剧'), findsNWidgets(2), reason: 'card and row');

    await preferences.saveHomeLibraries(
      libraryAccount,
      const HomeLibraries(hidden: {'lib-shows'}, pinned: {'lib-docs'}),
    );
    await tester.pumpAndSettle();
    expect(_strip(tester), ['纪录片', '电影', '音乐']);
    expect(find.text('电视剧'), findsNothing);
    expect(find.text('黑镜'), findsNothing, reason: 'not featured either');
    expect(find.text('地球脉动'), findsWidgets);
    double top(String id) =>
        tester.getTopLeft(find.byKey(ValueKey('latest-$id'))).dy;
    expect(
      top('lib-docs'),
      lessThan(top('lib-films')),
      reason: 'pinned rows come first',
    );

    await preferences.saveHomeLibraries(
      libraryAccount,
      const HomeLibraries(
        hidden: {'lib-films', 'lib-shows', 'lib-docs', 'lib-music'},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LibraryStrip), findsNothing);
    expect(find.text('媒体库都已在首页隐藏，可以在「管理」里重新显示。'), findsOneWidget);
    expect(find.text('沙丘'), findsNothing);

    await tester.tap(find.text('管理'));
    await tester.pumpAndSettle();
    expect(find.text('首页媒体库'), findsOneWidget);
    expect(find.text('首页已隐藏'), findsNWidgets(4));
  });

  testWidgets('on TV Back from 首页媒体库 returns to 管理, in sight', (tester) async {
    final preferences = ClientPreferences(MemoryPreferenceStore());
    await pumpScope(
      tester,
      (scope) => Scaffold(
        body: HomeView(
          scope: scope,
          revision: 0,
          onPlay: (_) async {},
          onLibrary: (_) async {},
        ),
      ),
      television: true,
      setup: (api) {
        _setup(api);
        // Rows above 媒体库, so that it sits well below the first screen.
        api
          ..resumeItems = [_added('r1', '盗梦空间', 'Movie', 3)]
          ..nextUpItems = [_added('n1', '第二集', 'Episode', 4)];
      },
      preferences: preferences,
    );
    final manage = find.widgetWithText(TextButton, '管理');
    await tester.scrollUntilVisible(
      find.text('管理'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    Focus.of(tester.element(find.text('管理'))).requestFocus();
    await tester.pumpAndSettle();

    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(isFocused(manage), isTrue);
    final docs = find.descendant(
      of: find.byType(HomeLibraryStrip),
      matching: find.text('纪录片'),
    );
    Focus.of(tester.element(docs)).requestFocus();
    await tester.pumpAndSettle();
    await pressKey(tester, LogicalKeyboardKey.arrowUp);
    expect(isFocused(manage), isTrue);

    /// 管理 has the focus, shows on the screen, and the remote moves on.
    Future<void> onManage(String reason) async {
      expect(isFocused(manage), isTrue, reason: reason);
      final screen = tester.getRect(find.byType(HomeView));
      expect(screen.contains(tester.getCenter(manage)), isTrue, reason: reason);
      await pressKey(tester, LogicalKeyboardKey.arrowUp);
      expect(isFocused(manage), isFalse, reason: '$reason: up moves on');
      await pressKey(tester, LogicalKeyboardKey.arrowDown);
      if (!isFocused(manage)) {
        Focus.of(tester.element(find.text('管理'))).requestFocus();
        await tester.pumpAndSettle();
      }
    }

    Finder control(String library, String tooltip) => find
        .descendant(
          of: find.ancestor(of: find.text(library), matching: find.byType(Row)),
          matching: find.byTooltip(tooltip),
        )
        .first;

    for (final (change, press) in [
      ('hiding 纪录片', () => control('纪录片', '在首页隐藏')),
      ('showing 纪录片', () => control('纪录片', '在首页显示')),
      ('pinning 电视剧', () => control('电视剧', '置顶')),
      ('hiding 电影', () => control('电影', '在首页隐藏')),
      ('恢复默认', () => find.byTooltip('恢复默认')),
    ]) {
      await pressKey(tester, LogicalKeyboardKey.select);
      expect(find.text('首页媒体库'), findsOneWidget);
      // Each change rebuilds the home rows behind this page.
      await tester.tap(press());
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('首页媒体库'), findsNothing);
      await onManage('after $change');
    }
    expect(_strip(tester), ['电影', '电视剧', '纪录片', '音乐']);
  });

  testWidgets('the 媒体库 tab still lists hidden libraries, marked', (
    tester,
  ) async {
    final preferences = ClientPreferences(MemoryPreferenceStore());
    await preferences.saveHomeLibraries(
      libraryAccount,
      const HomeLibraries(hidden: {'lib-shows'}, pinned: {'lib-music'}),
    );
    await pumpScope(
      tester,
      (scope) => Scaffold(
        body: LibrariesView(
          api: scope.api,
          account: scope.account,
          television: false,
          onLibrary: (_) async {},
          scope: scope,
        ),
      ),
      setup: _setup,
      preferences: preferences,
    );

    expect(_strip(tester), ['音乐', '电影', '电视剧', '纪录片']);
    final marker = find.byIcon(Icons.visibility_off_outlined);
    expect(
      find.descendant(
        of: find.ancestor(of: find.text('电视剧'), matching: find.byType(Row)),
        matching: marker,
      ),
      findsOneWidget,
    );
    expect(marker, findsOneWidget);

    await preferences.saveHomeLibraries(libraryAccount, const HomeLibraries());
    await tester.pumpAndSettle();
    expect(_strip(tester), ['电影', '电视剧', '纪录片', '音乐']);
    expect(marker, findsNothing);
  });

  testWidgets('settings opens the management page', (tester) async {
    sizeView(tester, size: const Size(1280, 2400));
    final api = LibraryApi();
    _setup(api);
    final controller = libraryController(api);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appControllerProvider.overrideWithValue(controller)],
        child: const MaokaiApp(television: false),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    final entry = find.text('首页媒体库');
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('纪录片'), findsOneWidget);
    expect(find.byTooltip('置顶'), findsNWidgets(4));
  });

  testWidgets('on TV every control of a library row is reachable', (
    tester,
  ) async {
    final preferences = ClientPreferences(MemoryPreferenceStore());
    await pumpScope(
      tester,
      (scope) => HomeLibrariesPage(
        controller: scope.controller,
        account: scope.account,
        television: true,
      ),
      television: true,
      setup: _setup,
      preferences: preferences,
    );
    Future<void> press(LogicalKeyboardKey key) => pressKey(tester, key);
    Finder control(String library, String tooltip) => find
        .descendant(
          of: find.ancestor(of: find.text(library), matching: find.byType(Row)),
          matching: find.byTooltip(tooltip),
        )
        .first;

    expect(isFocused(control('电影', '上移')), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(isFocused(control('电影', '下移')), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(isFocused(control('电影', '置顶')), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(isFocused(control('电影', '在首页隐藏')), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(isFocused(control('电影', '在首页显示')), isTrue);
    expect((await preferences.homeLibraries(libraryAccount)).hidden, {
      'lib-films',
    });

    await press(LogicalKeyboardKey.arrowDown);
    expect(isFocused(control('电视剧', '在首页隐藏')), isTrue);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(isFocused(control('电视剧', '上移')), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(
      itemIds(
        (await preferences.homeLibraries(libraryAccount)).arrange(_libraries),
      ),
      ['lib-shows', 'lib-films', 'lib-docs', 'lib-music'],
    );
    expect(
      isFocused(control('电视剧', '上移')),
      isTrue,
      reason: 'the focus moves up with the row',
    );
    final shows = tester.getTopLeft(find.text('电视剧')).dy;
    expect(shows, lessThan(tester.getTopLeft(find.text('电影')).dy));
  });
}

final _libraries = [_films, _shows, _docs, _music];
