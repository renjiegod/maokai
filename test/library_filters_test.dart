import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

final _movies = fakeLibrary('lib-movies', '电影', 'movies');

void _setup(LibraryApi api) => api
  ..onBrowse = ((_) => EmbyPage([fakeMovie('m1', '沙丘')], total: 1))
  ..tagNames = const ['漫威', '4K修复', '经典']
  ..ratingNames = const ['PG-13', 'R'];

/// The query of the last list request, not of 随机播放.
Map<String, Object?> _listed(LibraryApi api) =>
    api.browsed.last.query.parameters(startIndex: 0, limit: 0, fields: '');

void main() {
  testWidgets('subtitle, rating and tag filters stay a draft until 确定', (
    tester,
  ) async {
    final api = await pumpScope(
      tester,
      (scope) => LibraryPage(scope: scope, library: _movies),
      setup: _setup,
    );
    final requests = api.browsed.length;

    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    expect(api.tagQueries.single.parentId, 'lib-movies');
    expect(api.tagQueries.single.includeTypes, ['Movie']);
    await tester.tap(find.text('有字幕'));
    await tester.tap(find.text('R'));
    await tester.ensureVisible(find.text('经典'));
    await tester.tap(find.text('漫威'));
    await tester.tap(find.text('经典'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '漫威')).selected,
      isTrue,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(api.browsed, hasLength(requests), reason: 'nothing applied');
    expect(find.text('筛选'), findsOneWidget);

    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '漫威')).selected,
      isFalse,
      reason: 'the cancelled draft is gone',
    );
    await tester.tap(find.text('无字幕'));
    await tester.tap(find.text('PG-13'));
    await tester.ensureVisible(find.text('经典'));
    await tester.tap(find.text('漫威'));
    await tester.tap(find.text('经典'));
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('筛选 · 3'), findsOneWidget);
    final filtered = _listed(api);
    expect(filtered, containsPair('HasSubtitles', false));
    expect(filtered, containsPair('OfficialRatings', 'PG-13'));
    expect(filtered, containsPair('Tags', '漫威|经典'));
    expect(filtered, containsPair('ParentId', 'lib-movies'));

    // Tags the server stops listing stay visible, so they can be cleared.
    api.tagNames = const ['4K修复'];
    await tester.tap(find.text('筛选 · 3'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '无字幕'))
          .selected,
      isTrue,
    );
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '经典')).selected,
      isTrue,
    );
    await tester.tap(find.text('恢复默认'));
    await tester.pumpAndSettle();
    expect(find.text('经典'), findsNothing);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('筛选'), findsOneWidget);
    final cleared = _listed(api);
    expect(cleared['HasSubtitles'], isNull);
    expect(cleared['OfficialRatings'], isNull);
    expect(cleared['Tags'], isNull);
  });

  testWidgets('genres and years still show when tags fail to load', (
    tester,
  ) async {
    await pumpScope(
      tester,
      (scope) => LibraryPage(scope: scope, library: _movies),
      setup: (api) => _setup(
        api..tagError = const EmbyException(EmbyErrorKind.timeout, '响应超时'),
      ),
    );

    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    expect(find.text('分级和标签暂时无法载入。'), findsOneWidget);
    expect(find.text('科幻'), findsOneWidget);
    expect(find.text('有字幕'), findsOneWidget);
  });

  testWidgets('on TV the remote reaches the new filters and Back drops the '
      'draft', (tester) async {
    final api = await pumpScope(
      tester,
      (scope) => LibraryPage(scope: scope, library: _movies),
      television: true,
      setup: _setup,
    );
    Future<void> press(LogicalKeyboardKey key) => pressKey(tester, key);
    // Presses [key] until [target] has the focus, as a remote user would.
    Future<void> reach(
      Finder target, [
      LogicalKeyboardKey key = LogicalKeyboardKey.arrowDown,
    ]) async {
      for (var i = 0; i < 8 && !isFocused(target); i++) {
        await press(key);
      }
      expect(isFocused(target), isTrue);
    }

    final requests = api.browsed.length;

    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowRight);
    expect(isFocused(find.widgetWithText(OutlinedButton, '筛选')), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(isFocused(find.widgetWithText(ChoiceChip, '全部')), isTrue);
    await reach(find.widgetWithText(ChoiceChip, '不限').last);
    await press(LogicalKeyboardKey.arrowRight);
    expect(isFocused(find.widgetWithText(ChoiceChip, '有字幕')), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '有字幕'))
          .selected,
      isTrue,
    );
    // Down goes line by line, to the chip nearest the focused one.
    bool onLine(List<String> labels) => labels.any(
      (label) => isFocused(find.widgetWithText(FilterChip, label)),
    );
    const ratings = ['PG-13', 'R'];
    const tags = ['漫威', '4K修复', '经典'];
    for (var i = 0; i < 8 && !onLine(ratings); i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    await reach(
      find.widgetWithText(FilterChip, 'PG-13'),
      LogicalKeyboardKey.arrowLeft,
    );
    await press(LogicalKeyboardKey.select);
    await press(LogicalKeyboardKey.arrowDown);
    expect(onLine(tags), isTrue);
    await reach(
      find.widgetWithText(FilterChip, '漫威'),
      LogicalKeyboardKey.arrowLeft,
    );
    await press(LogicalKeyboardKey.select);
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '漫威')).selected,
      isTrue,
    );

    // Up from the buttons comes back the same way, past no row of chips.
    await press(LogicalKeyboardKey.arrowDown);
    expect(isFocused(find.widgetWithText(TextButton, '恢复默认')), isTrue);
    await press(LogicalKeyboardKey.arrowUp);
    expect(onLine(tags), isTrue);
    await press(LogicalKeyboardKey.arrowUp);
    expect(onLine(ratings), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('电影'), findsOneWidget, reason: 'still in the library');
    expect(api.browsed, hasLength(requests));
    expect(find.text('筛选'), findsOneWidget);
    expect(isFocused(find.widgetWithText(OutlinedButton, '筛选')), isTrue);
  });
}
