import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:maokai/ui/media_widgets.dart';
import 'package:maokai/ui/navigation.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

// 1x1 transparent PNG for testing EmbyArtwork rendering.
final _png = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class _RichApi extends LibraryApi {
  final requests = <String, CancelToken>{};
  Completer<void>? pause;
  int calls = 0;

  @override
  Future<Uint8List?> image(
    EmbyAccount account,
    EmbyItem item, {
    String type = 'Primary',
    int width = 320,
    CancelToken? cancelToken,
  }) async {
    calls++;
    if (cancelToken != null) requests[item.id] = cancelToken;
    if (pause != null) await pause!.future;
    return item.primaryImageTag != null ? _png : null;
  }
}

EmbyItem _richMovie(
  String id,
  String name, {
  double? rating,
  int position = 0,
  String? tag,
}) => EmbyItem(
  id: id,
  name: name,
  type: 'Movie',
  productionYear: 2024,
  communityRating: rating,
  overview: '$name 的简介内容。',
  runtimeTicks: 72000000000,
  primaryImageTag: tag,
  userData: EmbyUserData(positionTicks: position),
);

Future<void> _pumpTvApp(WidgetTester tester, LibraryApi api) async {
  sizeView(tester, size: const Size(1280, 720));
  final controller = libraryController(api);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appControllerProvider.overrideWithValue(controller)],
      child: const MaokaiApp(television: true),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _navCard(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byType(FocusCard),
);

void main() {
  testWidgets('TV skips queued requests when a busy shelf is hidden', (
    tester,
  ) async {
    final paused = Completer<void>();
    final api = _RichApi()
      ..pause = paused
      ..latestByLibrary[null] = [
        for (var i = 0; i < 12; i++) _richMovie('m$i', '影片$i', tag: 'art$i'),
      ];
    await _pumpTvApp(tester, api);
    expect(find.byType(MediaCard).evaluate().length, greaterThan(3));
    expect(api.calls, 3);
    final started = api.requests.keys.toList();
    expect(started, isNotEmpty);
    await tester.tap(_navCard('媒体库'));
    await tester.pumpAndSettle();
    paused.complete();
    await tester.pumpAndSettle();
    expect(api.calls, 3);
    expect(api.requests.keys, started);
    expect(api.requests.values.every((token) => token.isCancelled), isTrue);
    await tester.tap(_navCard('首页'));
    await tester.pumpAndSettle();
    expect(api.requests.length, greaterThan(3));
  });

  testWidgets(
    'TV loads artwork near the viewport while preserving remote targets',
    (tester) async {
      final api = _RichApi();
      api.libraries = [
        for (var i = 0; i < 12; i++) fakeLibrary('lib$i', '库$i', 'movies'),
      ];
      for (var i = 0; i < 12; i++) {
        api.latestByLibrary['lib$i'] = [
          _richMovie('m$i', '影片$i', tag: 'art$i'),
        ];
      }
      await _pumpTvApp(tester, api);

      Finder poster(String title) => find.widgetWithText(MediaCard, title);
      expect(poster('影片11'), findsOneWidget);
      expect(api.requests, contains('m0'));
      expect(api.requests, isNot(contains('m11')));
      expect(api.requests.length, lessThan(6));
      final first = api.requests['m0']!;
      final image = tester.widget<Image>(
        find.descendant(of: poster('影片0'), matching: find.byType(Image)),
      );
      final resize = image.image as ResizeImage;
      expect(resize.policy, ResizeImagePolicy.fit);
      expect(resize.width, 320);
      expect(resize.height, 640);

      await tester.ensureVisible(poster('影片11'));
      await tester.pumpAndSettle();
      expect(first.isCancelled, isTrue);
      expect(api.requests, contains('m11'));
      final last = api.requests['m11']!;
      await tester.tap(_navCard('媒体库'));
      await tester.pumpAndSettle();
      expect(last.isCancelled, isTrue);
      await tester.tap(_navCard('首页'));
      await tester.pumpAndSettle();
      expect(api.requests['m11'], isNot(same(last)));
      expect(api.requests['m11']!.isCancelled, isFalse);
      expect(api.requests['m0'], same(first));
    },
  );

  testWidgets(
    'TV hero carousel shows metadata, switches slides via remote and returns Left to active nav',
    (tester) async {
      final api = LibraryApi()
        ..resumeItems = [
          _richMovie('m1', '沙丘2', rating: 8.6, position: 18000000000),
        ]
        ..latestByLibrary[null] = [
          _richMovie('m2', '奥本海默', rating: 8.8),
          _richMovie('m3', '星际穿越', rating: 9.1),
        ];
      await _pumpTvApp(tester, api);

      expect(find.text('正在观看'), findsOneWidget);
      expect(find.text('8.6'), findsWidgets);
      expect(find.text('沙丘2'), findsWidgets);

      // Focus the Hero primary CTA and press Left to reach 首页 in the rail.
      final playButton = find.widgetWithText(FilledButton, '继续播放');
      Focus.of(tester.element(playButton)).requestFocus();
      await tester.pumpAndSettle();
      expect(isFocused(playButton), isTrue);

      await pressKey(tester, LogicalKeyboardKey.arrowLeft);
      final homeNav = _navCard('首页');
      expect(isFocused(homeNav), isTrue);

      // Re-enter Hero via Right, then Down/Right to 下一张 and press Select.
      await pressKey(tester, LogicalKeyboardKey.arrowRight);
      expect(isFocused(playButton), isTrue);

      final nextSlide = find.byTooltip('下一张');
      await pressKey(tester, LogicalKeyboardKey.arrowDown);
      if (!isFocused(nextSlide)) {
        await pressKey(tester, LogicalKeyboardKey.arrowRight);
      }
      expect(isFocused(nextSlide), isTrue);
      await pressKey(tester, LogicalKeyboardKey.select);
      expect(find.text('奥本海默'), findsWidgets);
      expect(isFocused(nextSlide), isTrue);

      // Channel up also advances the hero carousel.
      await pressKey(tester, LogicalKeyboardKey.channelUp);
      expect(find.text('星际穿越'), findsWidgets);
    },
  );

  testWidgets(
    'TV rail supports Right-to-enter, Left-to-active-nav from shelf, and layered Back key',
    (tester) async {
      final api = LibraryApi()
        ..libraries = [
          fakeLibrary('lib-movies', '电影', 'movies'),
          fakeLibrary('lib-shows', '电视剧', 'tvshows'),
        ]
        ..latestByLibrary.addAll({
          'lib-movies': [_richMovie('m1', '影片甲', rating: 8.2)],
          'lib-shows': const [
            EmbyItem(id: 's1', name: '剧集甲', type: 'Series'),
          ],
        });
      await _pumpTvApp(tester, api);

      // From first card of a shelf, arrowLeft always returns to 首页 nav item.
      final firstShelfCard = find.descendant(
        of: find.byWidgetPredicate(
          (widget) => widget is FocusCard && widget.label == '影片甲',
        ),
        matching: find.text('影片甲'),
      );
      await tester.ensureVisible(firstShelfCard);
      Focus.of(tester.element(firstShelfCard)).requestFocus();
      await tester.pumpAndSettle();
      await pressKey(tester, LogicalKeyboardKey.arrowLeft);
      final homeNav = _navCard('首页');
      expect(isFocused(homeNav), isTrue);

      // Move down to 媒体库 in the rail and press Right to open and enter it.
      await pressKey(tester, LogicalKeyboardKey.arrowDown);
      final libNav = _navCard('媒体库');
      expect(isFocused(libNav), isTrue);

      await pressKey(tester, LogicalKeyboardKey.arrowRight);
      expect(find.text('快捷入口'), findsOneWidget);
      expect(find.text('我的媒体库'), findsOneWidget);
      expect(isFocused(libNav), isFalse);

      // First Back from content returns focus to the active 媒体库 rail item.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(isFocused(libNav), isTrue);
      expect(find.text('快捷入口'), findsOneWidget);

      // Second Back from non-home rail item returns to 首页.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(isFocused(homeNav), isTrue);
      expect(find.text('快捷入口'), findsNothing);
    },
  );

  testWidgets(
    'LibrariesView unifies quick entry cards and renders library artwork and category icons',
    (tester) async {
      final api = _RichApi()
        ..libraries = const [
          EmbyItem(
            id: 'lib-movies',
            name: '电影',
            type: 'CollectionFolder',
            collectionType: 'movies',
            primaryImageTag: 'tag-movies',
          ),
          EmbyItem(
            id: 'lib-shows',
            name: '电视剧',
            type: 'CollectionFolder',
            collectionType: 'tvshows',
          ),
          EmbyItem(
            id: 'lib-music',
            name: '音乐',
            type: 'CollectionFolder',
            collectionType: 'music',
          ),
        ];
      sizeView(tester, size: const Size(1280, 900));
      final controller = libraryController(api);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appControllerProvider.overrideWithValue(controller)],
          child: MaterialApp(
            home: Scaffold(
              body: LibrariesView(
                api: api,
                account: libraryAccount,
                television: true,
                onLibrary: (_) async {},
                scope: BrowseScope(
                  controller: controller,
                  account: libraryAccount,
                  television: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // All 4 quick entries share LibraryShortcutCard with television=true.
      final shortcuts = tester
          .widgetList<LibraryShortcutCard>(find.byType(LibraryShortcutCard))
          .toList();
      expect(shortcuts, hasLength(4));
      expect(shortcuts.every((card) => card.television), isTrue);

      // Distinct icons per collectionType + artwork for libraries with tags.
      expect(find.byIcon(Icons.movie_outlined), findsWidgets);
      expect(find.byIcon(Icons.tv_rounded), findsWidgets);
      expect(find.byIcon(Icons.music_note_rounded), findsWidgets);
      expect(
        find.descendant(
          of: find.byType(LibraryStrip),
          matching: find.byType(EmbyArtwork),
        ),
        findsOneWidget,
      );

      // Quick manage button opens 首页媒体库.
      await tester.tap(find.byTooltip('管理首页媒体库'));
      await tester.pumpAndSettle();
      expect(find.text('首页媒体库'), findsOneWidget);
    },
  );

  testWidgets(
    'MediaCard shows rating badge and desktop PosterShelf scrolls with hover arrows',
    (tester) async {
      sizeView(tester, size: const Size(900, 600));
      final items = [
        for (var i = 0; i < 12; i++)
          _richMovie('m$i', '影片 $i', rating: i == 0 ? 8.7 : null),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: PosterShelf(
                title: '精选影片',
                items: items,
                api: LibraryApi(),
                account: libraryAccount,
                television: false,
                onOpen: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('8.7'), findsOneWidget);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: tester.getCenter(find.byType(PosterShelf)));
      await tester.pumpAndSettle();

      final rightArrow = find.byTooltip('向右滚动');
      expect(rightArrow, findsOneWidget);

      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(PosterShelf),
          matching: find.byType(Scrollable),
        ),
      );
      expect(scrollable.position.pixels, 0);

      await tester.tap(rightArrow);
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, greaterThan(0));
    },
  );
}
