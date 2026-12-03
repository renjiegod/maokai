import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/ui/theme.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  /// The outline [finder]'s Material draws.
  BorderSide outline(WidgetTester tester, Finder finder) {
    final material = tester.widget<Material>(
      find.descendant(of: finder, matching: find.byType(Material)).first,
    );
    return (material.shape! as OutlinedBorder).side;
  }

  Future<void> pump(WidgetTester tester, {required bool television}) =>
      tester.pumpWidget(
        MaterialApp(
          theme: maokaiTheme(television: television),
          home: Scaffold(
            body: Column(
              children: [
                TextButton(
                  autofocus: true,
                  onPressed: () {},
                  child: const Text('取消'),
                ),
                IconButton(
                  tooltip: '恢复默认',
                  onPressed: () {},
                  icon: const Icon(Icons.restart_alt_rounded),
                ),
                ChoiceChip(
                  label: const Text('全部'),
                  selected: true,
                  onSelected: (_) {},
                ),
                FilterChip(
                  label: const Text('动作'),
                  selected: false,
                  onSelected: (_) {},
                ),
              ],
            ),
          ),
        ),
      );

  testWidgets('on TV buttons, icon buttons and chips are outlined while '
      'focused, whatever the highlight mode', (tester) async {
    // Touch mode, as on a TV whose remote keys come from a virtual device.
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTouch;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    await pump(tester, television: true);
    await tester.pumpAndSettle();
    final cancel = find.widgetWithText(TextButton, '取消');
    final reset = find.widgetWithIcon(IconButton, Icons.restart_alt_rounded);
    final all = find.widgetWithText(ChoiceChip, '全部');
    final action = find.widgetWithText(FilterChip, '动作');
    const ring = BorderSide(color: MaokaiColors.accent, width: 2);

    expect(outline(tester, cancel), ring);
    expect(outline(tester, reset).width, 0);
    expect(outline(tester, all), isNot(ring));
    final unselected = outline(tester, action);

    for (final (finder, expected) in [
      (reset, const BorderSide(color: MaokaiColors.foreground, width: 2)),
      (all, ring),
      (action, ring),
    ]) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(outline(tester, finder), expected);
    }
    expect(outline(tester, cancel), isNot(ring));
    expect(outline(tester, all), isNot(ring));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    // Unfocused chips keep their own border.
    expect(outline(tester, action), unselected);
  });

  testWidgets('phones and computers keep Material focus styles', (
    tester,
  ) async {
    await pump(tester, television: false);
    await tester.pumpAndSettle();
    expect(
      outline(tester, find.widgetWithText(TextButton, '取消')),
      BorderSide.none,
    );
  });

  testWidgets('the ends of a row leave only sideways out of the page list', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = FocusNode();
    addTearDown(settings.dispose);
    Widget button(String label, {FocusNode? focusNode}) =>
        TextButton(focusNode: focusNode, onPressed: () {}, child: Text(label));
    await tester.pumpWidget(
      MaterialApp(
        theme: maokaiTheme(television: true),
        home: Scaffold(
          appBar: AppBar(
            actions: [
              IconButton(
                tooltip: '刷新',
                onPressed: () {},
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: Row(
            children: [
              // A navigation rail beside the page's list.
              SizedBox(
                width: 120,
                child: ListView(
                  children: [
                    button('首页'),
                    button('设置', focusNode: settings),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  children: [
                    ControlRow(
                      child: Row(children: [button('播放全部'), button('随机播放')]),
                    ),
                    const SizedBox(height: 40),
                    button('第一行'),
                    const SizedBox(height: 120),
                    ControlRow(leftTarget: settings, child: button('码率')),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    String? focused() {
      final element = FocusManager.instance.primaryFocus?.context;
      String? label;
      element?.visitChildElements((child) {
        void visit(Element e) {
          if (e.widget is Text) label ??= (e.widget as Text).data;
          e.visitChildElements(visit);
        }

        visit(child);
      });
      return label;
    }

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    Focus.of(tester.element(find.text('随机播放'))).requestFocus();
    await tester.pumpAndSettle();
    // Nothing else on this line: no jump down to the list or up to 刷新.
    await press(LogicalKeyboardKey.arrowRight);
    expect(focused(), '随机播放');
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(), '播放全部');
    // The rail beside the list is on the same line.
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(), '首页');

    Focus.of(tester.element(find.text('码率'))).requestFocus();
    await tester.pumpAndSettle();
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(), '设置');
  });

  test('TV focus highlights follow focus alone until restored', () {
    final focus = FocusManager.instance;
    expect(focus.highlightStrategy, FocusHighlightStrategy.automatic);
    final restore = useTelevisionFocusHighlights();
    expect(focus.highlightStrategy, FocusHighlightStrategy.alwaysTraditional);
    expect(focus.highlightMode, FocusHighlightMode.traditional);
    restore();
    expect(focus.highlightStrategy, FocusHighlightStrategy.automatic);
  });
}
