import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/danmaku/danmaku_settings.dart';
import 'package:maokai/danmaku/danmaku_settings_page.dart';
import 'package:maokai/playback/player_extras.dart';
import 'package:maokai/subtitles/subtitle_library.dart';
import 'package:maokai/subtitles/subtitle_settings.dart';
import 'package:maokai/subtitles/subtitle_style.dart';
import 'package:maokai/subtitles/subtitle_style_page.dart';
import 'package:maokai/subtitles/web_client.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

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
      // Left and right stay on a row and step through it in reading order.
      await remote.go(LogicalKeyboardKey.arrowRight, '字幕下移');
      await remote.go(LogicalKeyboardKey.arrowRight, '字幕上移');
      await remote.select();
      expect(store.style.lift, 2);
      await remote.go(LogicalKeyboardKey.arrowRight, '字幕上移');
      await remote.go(LogicalKeyboardKey.arrowLeft, '字幕下移');
      await remote.go(LogicalKeyboardKey.arrowLeft, '放大字幕');
      await remote.go(LogicalKeyboardKey.arrowLeft, '缩小字幕');
      await remote.select();
      expect(store.style.size, 100);
      await remote.go(LogicalKeyboardKey.arrowLeft, '缩小字幕');

      await remote.go(LogicalKeyboardKey.arrowDown, '字幕下移');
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
      await remote.go(LogicalKeyboardKey.arrowDown, '恢复默认');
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

class _Web implements WebClient {
  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async => WebResponse(statusCode: 404, url: url, body: Uint8List(0));
}
