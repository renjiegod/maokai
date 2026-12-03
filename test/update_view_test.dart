import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:maokai/ui/update_view.dart';
import 'package:maokai/updates/release.dart';
import 'package:maokai/updates/update_controller.dart';

final _manifest = Uri.parse('https://updates.example.test/maokai/latest.json');
const _asset = 'app-arm64-v8a-tv-release.apk';
final _lines = [
  for (var i = 1; i <= 14; i++)
    '- 第 $i 条更新说明：详情页新增豆瓣和 IMDb 评分，显示评分、评价人数和榜单名次，'
        '没有编号时按片名和年份查找。',
];

class _RecordingUpdateController extends UpdateController {
  _RecordingUpdateController() : super(UpdateClient(_manifest.toString()));

  bool saveRequested = false;

  @override
  Future<void> saveApk() async => saveRequested = true;
}

_RecordingUpdateController _controller() {
  final updates = _RecordingUpdateController()
    ..version = '0.5.2'
    ..release = selectUpdate(
      {
        'schema': 1,
        'version': '0.6.0',
        'build': 9,
        'notes': _lines.join('\n\n'),
        'assets': [
          {'name': _asset, 'size': 4, 'sha256': '0' * 64},
        ],
      },
      manifestUri: _manifest,
      installedVersion: '0.5.2',
      assetName: _asset,
    );
  return updates;
}

String _focusedText() {
  final texts = <String>[];
  void visit(Element element) {
    final widget = element.widget;
    if (widget is Text && widget.data != null) texts.add(widget.data!);
    element.visitChildren(visit);
  }

  (FocusManager.instance.primaryFocus!.context! as Element).visitChildren(
    visit,
  );
  return texts.join(' ');
}

void main() {
  testWidgets('a remote sees the focused button and can read long notes', (
    tester,
  ) async {
    // A 1080p television at 2x.
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final updates = _controller();
    addTearDown(updates.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [updateControllerProvider.overrideWithValue(updates)],
        child: const MaterialApp(
          home: Scaffold(body: UpdateEntry(television: true)),
        ),
      ),
    );
    await tester.tap(find.text('新版 0.6.0'));
    await tester.pumpAndSettle();
    final screen = Offset.zero & const Size(960, 540);

    // The page opens on a button the viewer can see.
    expect(_focusedText(), '检查更新');
    expect(screen.contains(tester.getRect(find.text('检查更新')).center), isTrue);
    expect(screen.contains(tester.getRect(find.text('下载并安装')).center), isTrue);
    expect(screen.contains(tester.getRect(find.text('保存 APK')).center), isTrue);
    expect(
      tester.getRect(find.text(_lines.last)).top,
      greaterThan(540),
      reason: 'the notes must be long enough to need scrolling',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(_focusedText(), '下载并安装');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(_focusedText(), '保存 APK');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(updates.saveRequested, isTrue);

    // Down walks through the notes and scrolls the last line into view.
    for (var i = 0; i < _lines.length; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(_focusedText(), _lines.last);
    final last = tester.getRect(find.text(_lines.last));
    expect(last.top >= 0 && last.bottom <= 540, isTrue, reason: '$last');

    for (var i = 0; i < _lines.length; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
    }
    expect(_focusedText(), anyOf('检查更新', '下载并安装', '保存 APK'));
    expect(screen.contains(tester.getRect(find.text('检查更新')).center), isTrue);
  });
}
