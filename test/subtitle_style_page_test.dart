import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/danmaku/danmaku_settings.dart';
import 'package:maokai/danmaku/danmaku_settings_page.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/player_extras.dart';
import 'package:maokai/playback/player_page.dart';
import 'package:maokai/subtitles/subtitle_library.dart';
import 'package:maokai/subtitles/subtitle_settings.dart';
import 'package:maokai/subtitles/subtitle_style.dart';
import 'package:maokai/subtitles/subtitle_style_page.dart';
import 'package:maokai/subtitles/subtitle_style_panel.dart';
import 'package:maokai/subtitles/web_client.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

const _key = 'subtitles.style';

void main() {
  group('settings page', () {
    testWidgets('previews, saves and resets the style', (tester) async {
      _screen(tester, const Size(400, 800));
      final preferences = MemoryPreferenceStore();
      final store = SubtitleStyleStore(preferences);
      await tester.pumpWidget(
        MaterialApp(
          theme: maokaiTheme(television: false),
          home: SubtitleStylePage(store: store),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('字幕样式'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('默认'), findsOneWidget);
      expect(find.text('文字颜色 · 白色'), findsOneWidget);

      // Both sample lines, sized for the 16:9 frame around them.
      Text sample() =>
          tester.widgetList<Text>(find.text(subtitlePreviewText)).last;
      final frame = tester.getRect(find.byType(SubtitlePreview));
      expect(frame.width / frame.height, closeTo(16 / 9, 0.01));
      final standard = sample().style!.fontSize!;
      expect(standard, closeTo(frame.height * 0.0533, 0.01));
      expect(sample().style!.color, SubtitleColor.white.color);

      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('放大字幕'));
      await tap(find.byTooltip('放大字幕'));
      expect(find.text('120%'), findsOneWidget);
      expect(sample().style!.fontSize, closeTo(standard * 1.2, 0.01));
      await tap(find.byTooltip('字幕上移'));
      expect(find.text('上移 2%'), findsOneWidget);
      await tap(find.byTooltip('黄色'));
      expect(find.text('文字颜色 · 黄色'), findsOneWidget);
      expect(sample().style!.color, SubtitleColor.yellow.color);
      await tap(find.widgetWithText(ChoiceChip, '半透明背景'));
      await tap(find.widgetWithText(SwitchListTile, '粗体'));
      expect(sample().style!.fontWeight, FontWeight.w700);
      const picked = SubtitleStyle(
        size: 120,
        lift: 2,
        color: SubtitleColor.yellow,
        edge: SubtitleEdge.box,
        bold: true,
      );
      expect(store.style, picked);

      // The next start reads it back.
      final reloaded = SubtitleStyleStore(preferences);
      await reloaded.load();
      expect(reloaded.style, picked);

      await tap(find.text('恢复默认'));
      expect(store.style, const SubtitleStyle());
      expect(find.text('100%'), findsOneWidget);
      expect(sample().style!.color, SubtitleColor.white.color);
      final fresh = SubtitleStyleStore(preferences);
      await fresh.load();
      expect(fresh.style, const SubtitleStyle());
    });

    testWidgets('opens from the 弹幕与字幕 settings', (tester) async {
      final store = SubtitleStyleStore(MemoryPreferenceStore());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DanmakuSubtitleEntries(extras: _extras(store))),
        ),
      );
      expect(find.text('字号、位置、颜色和边框'), findsOneWidget);
      await tester.tap(find.text('字幕样式'));
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleStylePage), findsOneWidget);
      await tester.tap(find.byTooltip('放大字幕'));
      await tester.pump();
      expect(store.style.size, 110);
    });

    testWidgets('a remote reaches and changes every control', (tester) async {
      _screen(tester, const Size(960, 540));
      final store = SubtitleStyleStore(MemoryPreferenceStore());
      await tester.pumpWidget(_tv(SubtitleStylePage(store: store)));
      await tester.pumpAndSettle();
      final remote = _Remote(tester);

      expect(_focused(), '放大字幕');
      await remote.select();
      expect(store.style.size, 110);
      // Left and right stay on a line and stop at its ends. 字号 and 位置
      // wrap onto lines of their own here, so right does not reach 位置.
      await remote.go(LogicalKeyboardKey.arrowRight, '放大字幕');
      await remote.go(LogicalKeyboardKey.arrowLeft, '缩小字幕');
      await remote.select();
      expect(store.style.size, 100);
      await remote.go(LogicalKeyboardKey.arrowLeft, '缩小字幕');
      await remote.go(LogicalKeyboardKey.arrowDown, '字幕下移');
      await remote.go(LogicalKeyboardKey.arrowRight, '字幕上移');
      await remote.select();
      expect(store.style.lift, 2);
      await remote.go(LogicalKeyboardKey.arrowRight, '字幕上移');
      await remote.go(LogicalKeyboardKey.arrowLeft, '字幕下移');
      await remote.go(LogicalKeyboardKey.arrowLeft, '字幕下移');

      await remote.go(LogicalKeyboardKey.arrowDown, '黄色');
      await remote.select();
      expect(store.style.color, SubtitleColor.yellow);
      await remote.go(LogicalKeyboardKey.arrowLeft, '白色');
      // The focused swatch has a white ring.
      expect(
        find.descendant(
          of: find.byTooltip('白色'),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Container &&
                widget.decoration ==
                    BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                    ),
          ),
        ),
        findsOneWidget,
      );
      for (final color in ['黄色', '浅灰', '青色', '绿色', '橙色', '橙色']) {
        await remote.go(LogicalKeyboardKey.arrowRight, color);
      }

      await remote.go(LogicalKeyboardKey.arrowDown, '半透明背景');
      await remote.select();
      expect(store.style.edge, SubtitleEdge.box);
      await remote.go(LogicalKeyboardKey.arrowLeft, '阴影');
      await remote.go(LogicalKeyboardKey.arrowLeft, '描边');
      await remote.go(LogicalKeyboardKey.arrowLeft, '描边');

      await remote.go(LogicalKeyboardKey.arrowDown, '粗体');
      await remote.select();
      expect(store.style.bold, isTrue);
      // Nothing sits beside these rows; the app bar's back button is not
      // to their left.
      await remote.go(LogicalKeyboardKey.arrowLeft, '粗体');
      await remote.go(LogicalKeyboardKey.arrowRight, '粗体');
      await remote.go(LogicalKeyboardKey.arrowDown, '恢复默认');
      await remote.go(LogicalKeyboardKey.arrowLeft, '恢复默认');
      await remote.select();
      expect(store.style, const SubtitleStyle());
      // Focus stays put after resetting.
      expect(_focused(), '恢复默认');

      // Up leads back to the first row.
      for (var i = 0; i < 6; i++) {
        await remote.press(LogicalKeyboardKey.arrowUp);
      }
      expect(_focused(), anyOf('缩小字幕', '放大字幕'));
    });
  });

  group('in the player', () {
    testWidgets('ten idle seconds hide playback controls and desktop cursor', (
      tester,
    ) async {
      final engine = await _openPlayer(
        tester,
        _extras(SubtitleStyleStore(MemoryPreferenceStore())),
      );
      final mouse = await tester.createGesture(
        pointer: 1,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: const Offset(640, 360));
      final pause = find.byTooltip('暂停');
      MouseCursor? cursor() =>
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);
      final idleCursor = Platform.isMacOS || Platform.isWindows
          ? SystemMouseCursors.none
          : SystemMouseCursors.basic;

      await tester.pump(const Duration(seconds: 11));
      expect(find.byTooltip('播放'), findsOneWidget);
      expect(cursor(), SystemMouseCursors.basic);

      engine.emit(EngineState.playing);
      await tester.pump();
      await tester.pump(const Duration(seconds: 9, milliseconds: 999));
      expect(pause, findsOneWidget);
      expect(cursor(), SystemMouseCursors.basic);
      await tester.pump(const Duration(milliseconds: 1));
      expect(pause, findsNothing);
      expect(find.byTooltip('返回'), findsNothing);
      expect(cursor(), idleCursor);

      await mouse.moveTo(const Offset(641, 360));
      await tester.pump();
      expect(pause, findsOneWidget);
      expect(cursor(), SystemMouseCursors.basic);
      await tester.pump(const Duration(seconds: 9));
      await mouse.moveTo(const Offset(642, 360));
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      expect(pause, findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(pause, findsNothing);
      expect(cursor(), idleCursor);

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(pause, findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      expect(pause, findsNothing);

      engine.emit(EngineState.paused);
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      expect(find.byTooltip('播放'), findsOneWidget);
      expect(cursor(), SystemMouseCursors.basic);

      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('settings and a held seek keep playback controls available', (
      tester,
    ) async {
      final engine = await _openPlayer(
        tester,
        _extras(SubtitleStyleStore(MemoryPreferenceStore())),
      );
      engine.emit(EngineState.playing);
      await tester.pump();
      final pause = find.byTooltip('暂停');

      await tester.tap(find.text('1.0×'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 11));
      expect(find.text('播放速度'), findsOneWidget);
      expect(pause, findsOneWidget);
      await tester.tap(find.text('1.0×').last);
      await tester.pumpAndSettle();

      final slider = find.byType(Slider);
      final seek = await tester.startGesture(tester.getCenter(slider));
      await seek.moveBy(const Offset(40, 0));
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      expect(pause, findsOneWidget);
      await seek.up();
      await tester.pump();
      await tester.pump(const Duration(seconds: 9, milliseconds: 999));
      expect(pause, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(pause, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('up and down stay on the visible controls', (tester) async {
      await _openPlayer(
        tester,
        _extras(SubtitleStyleStore(MemoryPreferenceStore())),
      );
      await tester.pumpAndSettle();
      final screen = tester.getRect(find.byType(PlayerPage));
      Focus.of(tester.element(find.byIcon(Icons.play_arrow_rounded)))
          .requestFocus();
      await tester.pumpAndSettle();
      for (final key in [
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowDown,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
        // Never the player's key handler or the picture, which cover the
        // screen and show no focus.
        final focused = FocusManager.instance.primaryFocus!.rect;
        expect(focused.size, isNot(screen.size), reason: '$key');
      }
    });

    testWidgets('Android Back takes one step at a time', (tester) async {
      _screen(tester, const Size(1280, 720));
      final store = SubtitleStyleStore(MemoryPreferenceStore());
      final engine = _Engine();
      final app = AppController(EmbyApi(transport: _Transport()), _Store())
        ..account = _account
        ..accounts = [_account];
      addTearDown(app.dispose);
      // The player opens from a page that is not the first one, as from a
      // detail page, so that a second pop would show.
      Widget page(String name, Widget Function() next) => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => next())),
              child: Text(name),
            ),
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: page(
            '首页',
            () => page(
              '影片详情',
              () => PlayerPage(
                controller: app,
                account: _account,
                item: _episode,
                queue: [_episode],
                originalOnly: true,
                resume: false,
                engine: engine,
                extras: _extras(store),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('首页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('影片详情'));
      await tester.pump();
      engine.emit(EngineState.paused);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('字幕'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('字幕样式…'));
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleStylePanel), findsOneWidget);

      // Android delivers the key and also asks the navigator to pop.
      Future<void> back() async {
        // Android's key map has no physical Back key; any key will do.
        await tester.sendKeyEvent(
          LogicalKeyboardKey.goBack,
          platform: 'android',
          physicalKey: PhysicalKeyboardKey.escape,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      await back();
      expect(find.byType(SubtitleStylePanel), findsNothing);
      expect(find.byType(PlayerPage), findsOneWidget);
      await back();
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.text('影片详情'), findsOneWidget, reason: 'one page back');
    });

    testWidgets('the subtitle menu adjusts size and position at once', (
      tester,
    ) async {
      final store = SubtitleStyleStore(
        MemoryPreferenceStore()
          ..values[_key] = jsonEncode(
            const SubtitleStyle(color: SubtitleColor.yellow).toJson(),
          ),
      );
      final engine = await _openPlayer(tester, _extras(store));
      await tester.pumpAndSettle();
      expect(engine.styles, [const SubtitleStyle(color: SubtitleColor.yellow)]);

      await tester.tap(find.byTooltip('字幕'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('字幕样式…'));
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleStylePanel), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      await tester.tap(find.byTooltip('放大字幕'));
      await tester.pump();
      expect(engine.styles.last.size, 110);
      await tester.tap(find.byTooltip('字幕上移'));
      await tester.tap(find.byTooltip('字幕上移'));
      await tester.pump();
      expect(find.text('上移 4%'), findsOneWidget);
      expect(
        engine.styles.last,
        const SubtitleStyle(size: 110, lift: 4, color: SubtitleColor.yellow),
      );

      // Resetting here keeps the colour and edge from the settings.
      await tester.tap(find.text('恢复默认大小和位置'));
      await tester.pump();
      expect(
        engine.styles.last,
        const SubtitleStyle(color: SubtitleColor.yellow),
      );

      // Back closes the panel before it leaves the player.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleStylePanel), findsNothing);
      expect(find.byType(PlayerPage), findsOneWidget);

      // A tap outside the panel closes it too.
      await tester.tap(find.byTooltip('字幕'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('字幕样式…'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(640, 600));
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleStylePanel), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a remote steps size and position in the panel', (
      tester,
    ) async {
      _screen(tester, const Size(960, 540));
      final store = SubtitleStyleStore(MemoryPreferenceStore());
      var closed = 0;
      await tester.pumpWidget(
        _tv(
          Scaffold(
            body: SubtitleStylePanel(
              store: store,
              television: true,
              onClose: () => closed++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final remote = _Remote(tester);

      expect(_focused(), '放大字幕');
      await remote.select();
      await remote.select();
      expect(store.style.size, 120);
      await remote.go(LogicalKeyboardKey.arrowRight, '字幕下移');
      await remote.go(LogicalKeyboardKey.arrowRight, '字幕上移');
      await remote.select();
      expect(store.style.lift, 2);
      await remote.go(LogicalKeyboardKey.arrowDown, '恢复默认大小和位置');
      await remote.select();
      expect(store.style, const SubtitleStyle());
      // Up returns to the step it came from, then reaches 关闭.
      await remote.go(LogicalKeyboardKey.arrowUp, '字幕上移');
      await remote.go(LogicalKeyboardKey.arrowUp, '关闭');
      await remote.select();
      expect(closed, 1);
    });
  });
}

/// A TV remote's D-pad and select key.
class _Remote {
  _Remote(this.tester);

  final WidgetTester tester;

  Future<void> press(LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  Future<void> select() => press(LogicalKeyboardKey.select);

  /// Presses [key] and expects the focus on [label] after it.
  Future<void> go(LogicalKeyboardKey key, Object label) async {
    await press(key);
    expect(_focused(), label, reason: 'after ${key.keyLabel}');
  }
}

/// The focused control: its tooltip, or the text inside it.
String? _focused() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return null;
  String? tooltip;
  context.visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is Tooltip) tooltip = widget.message;
    return tooltip == null && widget is! Material;
  });
  if (tooltip != null) return tooltip;
  final texts = <String>[];
  void visit(Element element) {
    final widget = element.widget;
    if (widget is Text && widget.data != null) texts.add(widget.data!);
    element.visitChildren(visit);
  }

  (context as Element).visitChildren(visit);
  return texts.join(' ');
}

void _screen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Like the TV app: its theme, and the remote's select key activates.
Widget _tv(Widget home) => MaterialApp(
  theme: maokaiTheme(television: true),
  shortcuts: {
    ...WidgetsApp.defaultShortcuts,
    const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
  },
  home: home,
);

PlayerExtras _extras(SubtitleStyleStore store) => PlayerExtras(
  danmaku: DanmakuStore(
    preferences: MemoryPreferenceStore(),
    secrets: MemorySecretStore(),
  ),
  subtitleSettings: OnlineSubtitleSettingsStore(MemoryPreferenceStore()),
  subtitleStyle: store,
  // Without a library folder, saved subtitles never load.
  library: OnlineSubtitleLibrary(root: () => Completer<Directory>().future),
  web: _Web(),
  subtitleProviders: (_) => const [],
  autoDelay: Duration.zero,
);

final _account = EmbyAccount(
  serverId: 'test-server',
  userId: 'user',
  serverName: 'Emby Test',
  userName: 'Viewer',
  token: 'test-only-token',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
  deviceId: 'test-device',
);

final _episode = EmbyItem(
  id: 'episode-1',
  name: '第1集',
  type: 'Episode',
  seriesId: 'series',
  seriesName: '测试动画',
  seasonNumber: 1,
  episodeNumber: 1,
  runtimeTicks: 24 * 600000000,
);

Future<_Engine> _openPlayer(WidgetTester tester, PlayerExtras extras) async {
  _screen(tester, const Size(1280, 720));
  final engine = _Engine();
  final app = AppController(EmbyApi(transport: _Transport()), _Store())
    ..account = _account
    ..accounts = [_account];
  addTearDown(app.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: PlayerPage(
        controller: app,
        account: _account,
        item: _episode,
        queue: [_episode],
        originalOnly: true,
        resume: false,
        engine: engine,
        extras: extras,
      ),
    ),
  );
  await tester.pump();
  engine.emit(EngineState.paused);
  await tester.pump();
  return engine;
}

class _Engine extends PlayerEngine {
  final events = StreamController<PlayerSnapshot>.broadcast();
  final styles = <SubtitleStyle>[];
  int _generation = 0;

  void emit(EngineState state) => events.add(
    PlayerSnapshot(
      generation: _generation,
      state: state,
      position: const Duration(seconds: 5),
      duration: const Duration(minutes: 24),
      seekable: true,
      firstFrame: true,
    ),
  );

  @override
  Future<void> subtitleStyle(SubtitleStyle style) async => styles.add(style);
  @override
  Stream<PlayerSnapshot> get snapshots => events.stream;
  @override
  Widget surface() => const SizedBox.expand();
  @override
  Future<Map<String, Object?>> capabilities() async => const {};
  @override
  Future<void> open(PlayerOpen request) async =>
      _generation = request.generation;
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<bool> seek(Duration position) async => true;
  @override
  Future<void> speed(double value) async {}
  @override
  Future<void> selectAudio(String id) async {}
  @override
  Future<void> selectSubtitle(String? id) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async => events.close();
}

class _Transport implements EmbyTransport {
  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    if (uri.path.endsWith('/PlaybackInfo')) {
      return EmbyTransportResponse(
        statusCode: 200,
        headers: const {
          'Content-Type': ['application/json'],
        },
        body: Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'PlaySessionId': 'session',
              'MediaSources': [
                {'Id': 'source', 'SupportsDirectPlay': true},
              ],
            }),
          ),
        ),
      );
    }
    return EmbyTransportResponse(
      statusCode: 204,
      headers: const {},
      body: Uint8List(0),
    );
  }

  @override
  void close() {}
}

class _Store extends Fake implements EmbyStore {
  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;
  @override
  Future<void> saveResumePoint(
    EmbyAccount account,
    String itemId,
    int positionTicks,
  ) async {}
  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => const [];
  @override
  Future<void> close() async {}
}

class _Web implements WebClient {
  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async => WebResponse(statusCode: 404, url: url, body: Uint8List(0));
}
