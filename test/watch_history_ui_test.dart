import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/media_detail.dart';
import 'package:maokai/ui/watch_history_page.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

class _Store extends LibraryStore {
  final history = <WatchEntry>[];

  @override
  Future<List<String>> watchDays(EmbyAccount account) async =>
      history.map((e) => e.day).toSet().toList()
        ..sort((a, b) => b.compareTo(a));

  @override
  Future<List<WatchEntry>> watchHistory(
    EmbyAccount account, {
    required String from,
    required String through,
  }) async => [
    for (final entry in history)
      if (entry.day.compareTo(from) >= 0 && entry.day.compareTo(through) <= 0)
        entry,
  ];

  @override
  Future<void> removeWatchHistory(
    EmbyAccount account, {
    WatchEntry? entry,
  }) async {
    history.removeWhere((e) => entry == null || e == entry);
  }

  @override
  Future<int> importWatchHistory(
    EmbyAccount account,
    List<EmbyItem> items,
  ) async {
    history.addAll(serverWatchEntries(items, DateTime.now()));
    return history.length;
  }
}

WatchEntry _watch(EmbyItem item, DateTime date, {bool finished = false}) =>
    WatchEntry(
      item: item,
      watchedAt: date,
      finished: finished,
      positionTicks: 1200000000,
      runtimeTicks: 36000000000,
    );

Future<void> _pump(
  WidgetTester tester,
  _Store store,
  LibraryApi api, {
  bool tv = false,
  bool signedIn = false,
}) async {
  final controller =
      AppController(
          api,
          store,
          preferences: ClientPreferences(MemoryPreferenceStore()),
        )
        ..loading = false
        ..account = libraryAccount
        ..accounts = [libraryAccount]
        ..externalRatings = false;
  if (signedIn) {
    controller.cloudUserId = 1;
    controller.accounts = [
      libraryAccount,
      EmbyAccount(
        serverId: 'second-server',
        userId: 'viewer',
        serverName: '朋友的媒体库',
        userName: 'viewer',
        token: 'mock',
        route: libraryAccount.route,
        deviceId: 'device',
      ),
    ];
  }
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appControllerProvider.overrideWithValue(controller)],
      child: MaokaiApp(television: tv),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final (device, size) in [
    ('phone', const Size(360, 780)),
    ('desktop', const Size(1280, 900)),
    ('tv', const Size(1280, 720)),
  ]) {
    testWidgets(
      '$device opens daily history, filters and returns to the item',
      (tester) async {
        sizeView(tester, size: size);
        final film = fakeMovie('m1', '远山');
        final api = LibraryApi()
          ..resumeItems = [film]
          ..details[film.id] = film;
        final store = _Store()
          ..history.addAll([
            _watch(film, DateTime(2025, 1, 22, 17, 3)),
            _watch(
              fakeEpisode('e1', 7),
              DateTime(2025, 1, 21, 8),
              finished: true,
            ),
          ]);
        await _pump(tester, store, api, tv: device == 'tv');
        expect(find.text('观看历史'), findsNothing);
        final hero = find.byType(PageView);
        final refresh = find.byTooltip('刷新首页');
        expect(
          tester.getBottomLeft(refresh).dy,
          lessThanOrEqualTo(tester.getTopLeft(hero).dy),
        );
        if (device == 'tv') {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          for (var i = 0; i < 3; i++) {
            await pressKey(tester, LogicalKeyboardKey.arrowDown);
          }
          final favoriteNav = find.ancestor(
            of: find.text('收藏'),
            matching: find.byType(FocusCard),
          );
          expect(isFocused(favoriteNav), isTrue);
          await pressKey(tester, LogicalKeyboardKey.arrowRight);
          final history = find.widgetWithText(OutlinedButton, '观看历史');
          for (var i = 0; i < 4 && !isFocused(history); i++) {
            await pressKey(tester, LogicalKeyboardKey.arrowUp);
          }
          expect(isFocused(history), isTrue);
          await pressKey(tester, LogicalKeyboardKey.select);
        } else {
          await tester.tap(find.text('收藏').first);
          await tester.pumpAndSettle();
          expect(find.text('Emby 已看'), findsOneWidget);
          await tester.tap(find.text('观看历史'));
        }
        await tester.pumpAndSettle();
        expect(find.byType(WatchHistoryPage), findsOneWidget);
        expect(find.text('2025-01-22'), findsOneWidget);
        expect(find.text('17:03'), findsOneWidget);
        expect(find.text('看到 02:00'), findsOneWidget);
        expect(find.text('黑镜 · S1E7'), findsOneWidget);
        expect(find.textContaining('已看完'), findsOneWidget);
        await tester.tap(find.byTooltip('按日期查看'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('21'));
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(find.text('2025-01-22'), findsNothing);
        expect(find.text('2025-01-21'), findsOneWidget);
        await tester.tap(find.text('显示全部日期'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('远山'));
        await tester.pumpAndSettle();
        expect(find.byType(MediaDetailPage), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.longPress(find.text('远山'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除'));
        await tester.pumpAndSettle();
        expect(store.history.single.item.id, 'e1');
        expect(find.text('远山'), findsNothing);
      },
    );
  }

  testWidgets(
    'desktop navigation reserves space outside the scrolling home viewport',
    (tester) async {
      sizeView(tester, size: const Size(900, 590));
      final api = LibraryApi()
        ..resumeItems = [fakeMovie('resume', '远山')]
        ..latestByLibrary[null] = [fakeMovie('later', '夜色')];
      await _pump(tester, _Store(), api);
      final home = find.byKey(const PageStorageKey('home-scroll'));
      final nav = find.text('收藏');
      final start = tester.getRect(nav);
      expect(start.bottom, lessThan(tester.getTopLeft(home).dy));
      await tester.drag(home, const Offset(0, -330));
      await tester.pumpAndSettle();
      expect(tester.getRect(nav), start);
      expect(find.text('观看历史'), findsNothing);
      await tester.tap(nav);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Emby 已看'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('观看历史'));
      await tester.pumpAndSettle();
      expect(find.text('还没有观看历史'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Emby 已看'))
            .selected,
        isTrue,
      );
      await tester.tap(find.text('首页'));
      await tester.pumpAndSettle();
      expect(find.text('观看历史'), findsNothing);
    },
  );

  testWidgets(
    'history remains reachable alongside the cloud import and account picker on a small phone',
    (tester) async {
      sizeView(tester, size: const Size(320, 568));
      await _pump(tester, _Store(), LibraryApi(), signedIn: true);
      await tester.tap(find.text('收藏').first);
      await tester.pumpAndSettle();
      expect(find.text('从 Emby 导入'), findsOneWidget);
      expect(find.text('全部 Emby 账号'), findsOneWidget);
      final history = find.text('观看历史');
      expect(
        tester
            .getRect(history)
            .overlaps(tester.getRect(find.text('从 Emby 导入'))),
        isFalse,
      );
      await tester.tap(history);
      await tester.pumpAndSettle();
      expect(find.text('还没有观看历史'), findsOneWidget);
      await tester.binding.handlePopRoute();
      tester.view.physicalSize = const Size(568, 320);
      await tester.pumpAndSettle();
      await tester.tap(history);
      await tester.pumpAndSettle();
      expect(find.text('还没有观看历史'), findsOneWidget);
    },
  );

  testWidgets(
    'import requires confirmation and clear only touches local history',
    (tester) async {
      sizeView(tester, size: const Size(390, 820));
      final store = _Store();
      final api = LibraryApi()
        ..onBrowse = (query) => EmbyPage([
          EmbyItem(
            id: 'f',
            name: '云端电影',
            type: 'Movie',
            userData: EmbyUserData(
              played: true,
              lastPlayedDate: DateTime(2025, 3, 4),
            ),
          ),
        ]);
      await _pump(tester, store, api);
      await tester.tap(find.text('收藏').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('观看历史'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从 Emby 导入'));
      await tester.pumpAndSettle();
      expect(store.history, isEmpty);
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();
      expect(api.browsed.last.query.sortBy, ['DatePlayed']);
      expect(store.history.single.imported, isTrue);
      expect(find.text('2025-03-04'), findsOneWidget);
      await tester.tap(find.byTooltip('管理观看历史'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空观看历史'));
      await tester.pumpAndSettle();
      expect(store.history, hasLength(1));
      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();
      expect(find.text('还没有观看历史'), findsOneWidget);
    },
  );
}
