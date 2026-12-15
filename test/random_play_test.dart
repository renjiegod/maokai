import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/favorites_view.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:maokai/ui/media_detail.dart';
import 'package:maokai/ui/navigation.dart';
import 'package:maokai/ui/play_queue.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

final _movies = fakeLibrary('lib-movies', '电影', 'movies');

/// The catalog lists two films; random requests get a mix with a series,
/// a missing episode and a repeat, which the queue leaves out.
EmbyPage _pages(EmbyQuery query) {
  if (query.isRandom && query.isFolder == false) {
    return EmbyPage([
      fakeMovie('m3', '银翼杀手'),
      fakeEpisode('ep4', 4),
      const EmbyItem(id: 's1', name: '黑镜', type: 'Series'),
      const EmbyItem(
        id: 'ep9',
        name: '第 9 集',
        type: 'Episode',
        locationType: 'Virtual',
      ),
      fakeMovie('m3', '银翼杀手'),
      fakeMovie('m1', '沙丘'),
    ], total: 6);
  }
  return EmbyPage([fakeMovie('m1', '沙丘'), fakeMovie('m2', '星际穿越')], total: 2);
}

void main() {
  final played = recordPlayedQueues();

  testWidgets('a library plays random videos that match its filters', (
    tester,
  ) async {
    final api = await pumpScope(
      tester,
      (scope) => LibraryPage(scope: scope, library: _movies),
      setup: (api) => api.onBrowse = _pages,
    );
    expect(find.text('星际穿越'), findsOneWidget);

    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect(played.single.item, 'm3');
    expect(played.single.queue, ['m3', 'ep4', 'm1']);
    expect(api.randomCall.limit, randomPlayLimit);
    final request = api.randomRequest;
    expect(request, containsPair('ParentId', 'lib-movies'));
    expect(request, containsPair('IncludeItemTypes', 'Movie'));
    expect(request, containsPair('SortBy', 'Random'));
    expect(request, containsPair('Recursive', true));
    expect(request, containsPair('IsFolder', false));
    expect(request, containsPair('MediaTypes', 'Video'));
    expect(request['Filters'], isNull);

    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('未看'));
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect(played, hasLength(2));
    expect(api.randomRequest, containsPair('Filters', 'IsUnplayed'));
    expect(api.randomRequest, containsPair('IncludeItemTypes', 'Movie'));

    api.onBrowse = (query) => query.isRandom && query.isFolder == false
        ? const EmbyPage([], total: 0)
        : _pages(query);
    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect(played, hasLength(2));
    expect(find.text('没有可以播放的视频'), findsOneWidget);
  });

  testWidgets('a TV remote reaches 随机播放 beside the filters', (tester) async {
    await pumpScope(
      tester,
      (scope) => LibraryPage(scope: scope, library: _movies),
      television: true,
      setup: (api) => api.onBrowse = _pages,
    );
    Future<void> press(LogicalKeyboardKey key) => pressKey(tester, key);

    expect(isFocused(find.widgetWithText(ChoiceChip, '全部')), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(isFocused(find.widgetWithText(OutlinedButton, '名称')), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(isFocused(find.widgetWithText(OutlinedButton, '筛选')), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(isFocused(find.widgetWithText(OutlinedButton, '显示')), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(isFocused(find.widgetWithText(OutlinedButton, '随机播放')), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(played.single.queue, ['m3', 'ep4', 'm1']);
    expect(isFocused(find.widgetWithText(OutlinedButton, '随机播放')), isTrue);
  });

  testWidgets('a folder plays any random video below it', (tester) async {
    final api = await pumpScope(
      tester,
      (scope) => ItemBrowserPage(
        scope: scope,
        title: '纪录片',
        query: folderQuery('folder-1'),
      ),
      setup: (api) => api.onBrowse = _pages,
    );

    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect(played.single.queue, ['m3', 'ep4', 'm1']);
    final request = api.randomRequest;
    expect(request, containsPair('ParentId', 'folder-1'));
    expect(request['IncludeItemTypes'], isNull);
    expect(request, containsPair('Recursive', true));
    expect(request, containsPair('IsFolder', false));

    api.onBrowse = (query) => query.isRandom && query.isFolder == false
        ? throw const EmbyException(EmbyErrorKind.timeout, '响应超时')
        : _pages(query);
    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect(find.text('响应超时'), findsOneWidget);
    expect(played, hasLength(1));
  });

  testWidgets('favorites play random favorite videos, not series', (
    tester,
  ) async {
    final api = await pumpScope(
      tester,
      (scope) => Scaffold(body: FavoritesView(scope: scope, revision: 0)),
      setup: (api) => api.onBrowse = _pages,
    );

    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect(played, hasLength(1));
    expect(api.randomRequest, containsPair('Filters', 'IsFavorite'));
    expect(
      api.randomRequest,
      containsPair('IncludeItemTypes', 'Movie,Episode'),
    );

    await tester.tap(find.widgetWithText(ChoiceChip, '剧集'));
    await tester.pumpAndSettle();
    expect(find.text('随机播放'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, '单集'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect(played, hasLength(2));
    expect(api.randomRequest, containsPair('IncludeItemTypes', 'Episode'));

    await tester.tap(find.text('Emby 已看'));
    await tester.pumpAndSettle();
    expect(find.text('随机播放'), findsNothing);
  });

  testWidgets('a collection page plays its videos at random', (tester) async {
    const collection = EmbyItem(id: 'set-1', name: '沙丘系列', type: 'BoxSet');
    final api = await pumpScope(
      tester,
      (scope) => MediaDetailPage(
        controller: scope.controller,
        account: scope.account,
        item: collection,
        television: true,
        onChanged: () {},
      ),
      television: true,
      size: const Size(1280, 2400),
      setup: (api) => api
        ..details['set-1'] = collection
        ..onBrowse = _pages,
    );

    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect(played.single.queue, ['m3', 'ep4', 'm1']);
    final request = api.randomRequest;
    expect(request, containsPair('ParentId', 'set-1'));
    expect(request['IncludeItemTypes'], isNull);
    expect(request, containsPair('IsFolder', false));
    expect(request, containsPair('MediaTypes', 'Video'));
    expect(find.text('加入播放列表'), findsOneWidget);
  });
}
