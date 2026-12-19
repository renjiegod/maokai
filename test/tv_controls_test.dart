import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/remote.dart';
import 'package:maokai/danmaku/danmaku_settings.dart';
import 'package:maokai/danmaku/danmaku_settings_page.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/cast_controls.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/detail_widgets.dart';
import 'package:maokai/ui/media_info.dart';
import 'package:maokai/ui/theme.dart';
import 'package:maokai/ui/tv_controls.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

const _screen = Size(960, 540);
const _up = LogicalKeyboardKey.arrowUp;
const _down = LogicalKeyboardKey.arrowDown;
const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;
const _ok = LogicalKeyboardKey.select;

FocusNode get _focus => FocusManager.instance.primaryFocus!;

bool _focusedText(String text) => find
    .text(text)
    .evaluate()
    .any((e) => Focus.maybeOf(e)?.hasPrimaryFocus == true);

Future<void> _press(
  WidgetTester t,
  LogicalKeyboardKey key, [
  int times = 1,
]) async {
  for (var i = 0; i < times; i++) {
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }
}

Future<void> _back(WidgetTester t) async {
  await t.binding.handlePopRoute();
  await t.pumpAndSettle();
}

Future<void> _shell(WidgetTester t, {Size size = _screen}) async {
  sizeView(t, size: size);
  final films = List.generate(30, (i) => fakeMovie('m$i', 'Movie $i'));
  final api = LibraryApi()
    ..libraries = List.generate(
      9,
      (i) => fakeLibrary('l$i', 'Library $i', 'movies'),
    )
    ..resumeItems = films.take(12).toList()
    ..nextUpItems = [fakeEpisode('ep1', 1)]
    ..onBrowse = (_) => EmbyPage(films, total: films.length);
  for (final lib in api.libraries) {
    api.latestByLibrary[lib.id] = films;
  }
  for (final movie in films) {
    api.details[movie.id] = movie;
  }
  final controller = libraryController(api);
  await t.pumpWidget(
    ProviderScope(
      overrides: [appControllerProvider.overrideWithValue(controller)],
      child: const MaokaiApp(television: true),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _page(WidgetTester t, Widget child) async {
  sizeView(t, size: _screen);
  await t.pumpWidget(
    MaterialApp(
      theme: maokaiTheme(television: true),
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(_ok): const ActivateIntent(),
      },
      home: TvDisplayScope(television: true, child: Scaffold(body: child)),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  testWidgets('failed TV sign-in keeps Login and error details in view', (
    tester,
  ) async {
    sizeView(tester, size: _screen);
    final controller = libraryController(LibraryApi())
      ..account = null
      ..accounts = [];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appControllerProvider.overrideWithValue(controller)],
        child: const MaokaiApp(television: true),
      ),
    );
    await tester.pumpAndSettle();
    for (var step = 0; step < 4; step++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('请填写 Emby 服务器地址。'), findsOneWidget);
    final login = Focus.of(tester.element(find.text('登录')));
    expect(login.hasPrimaryFocus, isTrue);
    expect(login.rect.bottom, lessThanOrEqualTo(540));
    expect(tester.getRect(find.text('错误详情')).bottom, lessThan(540));
  });

  for (final size in [const Size(854, 480), _screen, const Size(1280, 720)]) {
    testWidgets('shelves and tab re-entry keep the focus visible at $size', (
      t,
    ) async {
      await _shell(t, size: size);
      await _press(t, _down, 2);
      final y = _focus.rect.center.dy;
      for (var i = 0; i < 5; i++) {
        await _press(t, _right);
        expect(_focus.rect.center.dy, closeTo(y, 1));
      }
      await _press(t, _down, 12);
      for (var i = 0; i < 8; i++) {
        await _press(t, _up);
        expect((Offset.zero & size).contains(_focus.rect.center), isTrue);
      }
      final last = _focus;
      await _back(t);
      await _press(t, _down);
      await _press(t, _right);
      await _back(t);
      await _press(t, _up);
      await _press(t, _right);
      expect(_focus, same(last));
      expect(tvControlVisible(_focus), isTrue);
    });
  }

  testWidgets(
    'pinning the last library brings its button back below the app bar',
    (t) async {
      await _shell(t);
      await _back(t);
      await _press(t, _down);
      await _press(t, _right);
      await _press(t, _ok);
      await _press(t, _down, 8);
      await _press(t, _right, 2);
      final button = _focus;
      expect(isFocused(find.byTooltip('置顶').last), isTrue);
      await _press(t, _ok);
      expect(_focus, same(button));
      expect(isFocused(find.byTooltip('取消置顶')), isTrue);
      expect(
        _focus.rect.top,
        greaterThanOrEqualTo(t.getBottomLeft(find.byType(AppBar)).dy),
      );
    },
  );

  testWidgets('grid edges stop and Page Down changes the movie opened by OK', (
    t,
  ) async {
    await _shell(t);
    await _back(t);
    await _press(t, _down);
    await _press(t, _right);
    await _press(t, _down, 3);
    await _press(t, _ok);
    await _press(t, _down, 2);
    await _press(t, _left);
    expect(_focusedText('Movie 0'), isTrue);
    await _press(t, _right, 5);
    expect(_focusedText('Movie 4'), isTrue);
    await _press(t, LogicalKeyboardKey.pageDown, 2);
    expect(_focusedText('Movie 14'), isTrue);
    await _press(t, LogicalKeyboardKey.pageUp);
    expect(_focusedText('Movie 9'), isTrue);
    expect(tvControlVisible(_focus), isTrue);
    await _press(t, _ok);
    expect(find.text('Movie 9'), findsOneWidget);
    expect(find.text('影片详情'), findsOneWidget);
    await _back(t);
    expect(_focusedText('Movie 9'), isTrue);
  });

  testWidgets(
    'search, favorites and scrolled settings can be navigated from the rail',
    (t) async {
      await _shell(t);
      await _back(t);
      await _press(t, _down, 2);
      await _press(t, _right);
      expect(isFocused(find.byType(TextField)), isTrue);
      await _press(t, _down);
      expect(isFocused(find.byType(ChoiceChip)), isTrue);
      await _back(t);
      await _press(t, _down);
      await _press(t, _right);
      expect(_focusedText('观看历史'), isTrue);
      await _press(t, _down);
      expect(_focusedText('Emby 已看'), isTrue);
      await _press(t, _down);
      expect(_focusedText('剧集'), isTrue);
      await _press(t, _down);
      expect(_focusedText('筛选'), isTrue);
      await _back(t);
      await _press(t, _down);
      await _press(t, _right);
      await _press(t, _down, 24);
      final last = _focus;
      await _back(t);
      await _back(t);
      await _press(t, _right);
      await _back(t);
      await _press(t, _down, 4);
      await _press(t, _right);
      expect(_focus, same(last));
      expect(tvControlVisible(_focus), isTrue);
    },
  );

  testWidgets('short OK plays once and holding OK only opens the menu', (
    t,
  ) async {
    var plays = 0;
    var menus = 0;
    await _page(
      t,
      FocusCard(
        television: true,
        autofocus: true,
        onTap: () => plays++,
        onMenu: () => menus++,
        child: const Text('继续观看'),
      ),
    );
    await _press(t, _ok);
    expect(plays, 1);
    await t.sendKeyDownEvent(_ok);
    await t.pump(const Duration(milliseconds: 600));
    await t.sendKeyRepeatEvent(_ok);
    await t.sendKeyUpEvent(_ok);
    await t.pumpAndSettle();
    expect(plays, 1);
    expect(menus, 1);
    await _press(t, LogicalKeyboardKey.contextMenu);
    expect(menus, 2);
  });

  testWidgets(
    'cast sliders pass vertical keys without seeking or changing volume',
    (t) async {
      final seeks = <Duration>[];
      final volume = <int>[];
      await _page(
        t,
        CastControls(
          state: const RemoteState(
            status: RemoteStatus.paused,
            position: Duration(seconds: 50),
            duration: Duration(seconds: 100),
            volume: 60,
          ),
          onSeek: seeks.add,
          onVolume: volume.add,
          onNext: () {},
          onPrevious: () {},
          onSkip: (_) {},
          onStop: () {},
          onToggle: () {},
        ),
      );
      await _press(t, _down);
      expect(isFocused(find.byType(Slider).first), isTrue);
      await _press(t, _down, 2);
      expect(isFocused(find.byType(Slider).last), isTrue);
      expect(seeks, isEmpty);
      expect(volume, isEmpty);
      await _press(t, _right);
      expect(volume, [61]);
      await _press(t, _down);
      expect(_focusedText('停止播放'), isTrue);
      expect(volume, hasLength(1));
    },
  );

  testWidgets(
    'danmaku settings can pass all editors and sliders without edits',
    (t) async {
      final store = DanmakuStore(
        preferences: MemoryPreferenceStore(),
        secrets: MemorySecretStore(),
      );
      await _page(t, DanmakuSettingsPage(store: store));
      final before = store.settings;
      await _press(t, _down, 3);
      expect(isFocused(find.widgetWithText(TextField, 'AppSecret')), isTrue);
      await _press(t, _down, 4);
      final first = _focus;
      expect(isFocused(find.byType(Slider)), isTrue);
      await _press(t, _down);
      expect(_focus, isNot(same(first)));
      await _press(t, _down, 3);
      expect(isFocused(find.byType(ChoiceChip)), isTrue);
      expect(store.settings, before);
    },
  );

  testWidgets(
    'a long synopsis scrolls by overlapping steps and closes to its opener',
    (t) async {
      await _page(t, ExpandableText('一段很长的故事。' * 800, television: true));
      await _press(t, _down);
      final opener = _focus;
      await _press(t, _ok);
      final scroll = t.state<ScrollableState>(
        find.descendant(
          of: find.byType(TvReadingPane),
          matching: find.byType(Scrollable),
        ),
      );
      await _press(t, _down);
      expect(
        scroll.position.pixels,
        inExclusiveRange(0, scroll.position.viewportDimension),
      );
      await _press(t, _up);
      expect(scroll.position.pixels, 0);
      await _press(t, _ok);
      expect(find.byType(Dialog), findsNothing);
      expect(_focus, same(opener));
    },
  );

  testWidgets('media information scrolls to the last track and releases Down', (
    t,
  ) async {
    await _page(
      t,
      ListView(
        children: [
          TextButton(
            autofocus: true,
            onPressed: () {},
            child: const Text('播放'),
          ),
          MediaInfoCard(
            television: true,
            showPath: false,
            source: EmbyMediaSource(
              id: 's',
              streams: [
                for (var i = 0; i < 40; i++)
                  EmbyMediaStream(
                    index: i,
                    type: 'Subtitle',
                    title: 'Track $i',
                    codec: 'ass',
                  ),
              ],
            ),
          ),
          TextButton(onPressed: () {}, child: const Text('推荐')),
        ],
      ),
    );
    await _press(t, _down);
    final pane = find.byType(TvReadingPane);
    final scroll = t.state<ScrollableState>(
      find.descendant(of: pane, matching: find.byType(Scrollable)),
    );
    expect(isFocused(pane), isTrue);
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    for (var i = 0; i < 20 && scroll.position.extentAfter > 0; i++) {
      await _press(t, _down);
    }
    expect(scroll.position.extentAfter, 0);
    expect(isFocused(pane), isTrue);
    await _press(t, _down);
    expect(_focusedText('推荐'), isTrue);
  });
}
