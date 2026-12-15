import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/media_detail.dart';
import 'package:maokai/ui/watch_history_page.dart';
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
        final history = find.text('观看历史');
        if (device == 'tv') {
          Focus.of(tester.element(history)).requestFocus();
          await tester.pumpAndSettle();
          await pressKey(tester, LogicalKeyboardKey.select);
        } else {
          await tester.tap(history);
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
