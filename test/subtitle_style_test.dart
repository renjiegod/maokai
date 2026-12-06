import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/dlna/dlna_player_page.dart';
import 'package:maokai/dlna/renderer_service.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/android_player.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/subtitle_rendering.dart';
import 'package:maokai/subtitles/subtitle_style.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:material_ui/material_ui.dart';

const _key = 'subtitles.style';

const _styled = SubtitleStyle(
  size: 150,
  lift: 10,
  color: SubtitleColor.yellow,
  edge: SubtitleEdge.box,
  bold: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('subtitle style', () {
    test('defaults to the standard white outlined text', () {
      const style = SubtitleStyle();
      expect(style.size, 100);
      expect(style.scale, 1.0);
      expect(style.lift, 0);
      expect(style.color, SubtitleColor.white);
      expect(style.edge, SubtitleEdge.outline);
      expect(style.bold, isFalse);
      expect(style.isDefault, isTrue);
      expect(style.sizeLabel, '100%');
      expect(style.liftLabel, '默认');
      expect(SubtitleStyle.fromJson(const {}), style);
    });

    test('steps size and position within their ranges', () {
      var style = const SubtitleStyle();
      for (var i = 0; i < 20; i++) {
        style = style.larger();
      }
      expect(style.size, 200);
      for (var i = 0; i < 20; i++) {
        style = style.smaller();
      }
      expect(style.size, 50);
      expect(style.sizeLabel, '50%');
      style = style.raised().raised();
      expect(style.lift, 4);
      expect(style.liftLabel, '上移 4%');
      for (var i = 0; i < 30; i++) {
        style = style.raised();
      }
      expect(style.lift, 30);
      for (var i = 0; i < 30; i++) {
        style = style.lowered();
      }
      expect(style.lift, 0);
      expect(style.isDefault, isFalse);
    });

    test('saved values round-trip and broken ones fall back', () {
      expect(SubtitleStyle.fromJson(_styled.toJson()), _styled);
      expect(_styled.toJson(), {
        'size': 150,
        'lift': 10,
        'color': 'yellow',
        'edge': 'box',
        'bold': true,
      });
      final odd = SubtitleStyle.fromJson(const {
        'size': 125,
        'lift': 7,
        'color': 'purple',
        'edge': 'neon',
        'bold': 'yes',
      });
      expect(odd, const SubtitleStyle(size: 130, lift: 8));
      expect(
        SubtitleStyle.fromJson(const {'size': 999, 'lift': -4}),
        const SubtitleStyle(size: 200),
      );
      expect(
        SubtitleStyle.fromJson(const {'size': 'large', 'lift': double.nan}),
        const SubtitleStyle(),
      );
    });
  });

  group('subtitle style store', () {
    test('loads, saves and resets the style on this device', () async {
      final preferences = MemoryPreferenceStore()
        ..values[_key] = jsonEncode(_styled.toJson());
      final store = SubtitleStyleStore(preferences);
      var notified = 0;
      store.addListener(() => notified++);
      await store.load();
      expect(store.style, _styled);
      expect(notified, 1);

      await store.update(_styled.smaller());
      expect(store.style.size, 140);
      expect(jsonDecode(preferences.values[_key]!), {
        ..._styled.toJson(),
        'size': 140,
      });
      expect(notified, 2);
      // The same style again changes nothing.
      await store.update(store.style);
      expect(notified, 2);

      await store.reset();
      expect(store.style, const SubtitleStyle());
      expect(
        SubtitleStyle.fromJson(
          jsonDecode(preferences.values[_key]!) as Map<String, Object?>,
        ),
        const SubtitleStyle(),
      );
      // A second store, as after a restart, reads what was saved.
      final restarted = SubtitleStyleStore(preferences);
      await restarted.load();
      expect(restarted.style, const SubtitleStyle());
    });

    test('broken saved data gives the default style', () async {
      final store = SubtitleStyleStore(
        MemoryPreferenceStore()..values[_key] = '{not json',
      );
      await store.load();
      expect(store.style, const SubtitleStyle());
    });

    test('a change made while loading is kept', () async {
      final read = Completer<String?>();
      final store = SubtitleStyleStore(_SlowPreferences(read.future));
      final loading = store.load();
      await store.update(const SubtitleStyle(size: 120));
      read.complete(jsonEncode(_styled.toJson()));
      await loading;
      expect(store.style, const SubtitleStyle(size: 120));
    });

    test('a failed write keeps the style for this run', () async {
      final store = SubtitleStyleStore(_FailingPreferences());
      await store.load();
      await store.update(const SubtitleStyle(lift: 6));
      expect(store.style.lift, 6);
    });
  });

  group('engines', () {
    test('mpv draws text subtitles in the style and only scales ASS', () {
      expect(mpvSubtitleProperties(const SubtitleStyle()), {
        'sub-ass-override': 'scale',
        'sub-scale': '1.00',
        'sub-pos': '100',
        'sub-color': '#FFFFFFFF',
        'sub-bold': 'no',
        'sub-border-color': '#FF000000',
        'sub-border-size': '3',
        'sub-shadow-color': '#C0000000',
        'sub-shadow-offset': '0',
        'sub-back-color': '#00000000',
      });
      final box = mpvSubtitleProperties(_styled);
      expect(box['sub-scale'], '1.50');
      expect(box['sub-pos'], '90');
      expect(box['sub-color'], '#FFFFE14D');
      expect(box['sub-bold'], 'yes');
      // A visible background colour makes libass draw a box, padded by the
      // shadow offset; no outline around the letters.
      expect(box['sub-back-color'], '#99000000');
      expect(box['sub-shadow-offset'], '5');
      expect(box['sub-border-size'], '0');
      final shadow = mpvSubtitleProperties(
        const SubtitleStyle(size: 50, lift: 30, edge: SubtitleEdge.shadow),
      );
      expect(shadow['sub-scale'], '0.50');
      expect(shadow['sub-pos'], '70');
      expect(shadow['sub-border-size'], '0');
      expect(shadow['sub-shadow-offset'], '2.5');
      expect(shadow['sub-back-color'], '#00000000');

      // Only options that the bundled mpv 0.36 (libmpv-android-video
      // v1.1.7) has: no sub-border-style and no sub-outline-*.
      const available = {
        'sub-ass-override',
        'sub-scale',
        'sub-pos',
        'sub-color',
        'sub-bold',
        'sub-border-color',
        'sub-border-size',
        'sub-shadow-color',
        'sub-shadow-offset',
        'sub-back-color',
      };
      for (final edge in SubtitleEdge.values) {
        expect(
          available.containsAll(
            mpvSubtitleProperties(SubtitleStyle(edge: edge)).keys,
          ),
          isTrue,
        );
      }
    });

    test(
      'the ExoPlayer bridge gets the style with the title and on changes',
      () async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const commands = MethodChannel('maokai/player');
        const events = MethodChannel('maokai/player/events');
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(commands, (call) async {
          calls.add(call);
          return null;
        });
        messenger.setMockMethodCallHandler(events, (_) async => null);
        addTearDown(() {
          messenger.setMockMethodCallHandler(commands, null);
          messenger.setMockMethodCallHandler(events, null);
        });

        final player = AndroidPlayer();
        await player.subtitleStyle(_styled);
        expect(calls, isEmpty, reason: 'no session before the first title');

        await player.open(
          PlayerOpen(
            generation: 1,
            diagnosticId: 'diagnostic',
            url: Uri.parse('https://emby.example/emby/Videos/1/stream'),
            route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
            headers: const {},
            position: Duration.zero,
            subtitles: const [],
          ),
        );
        expect(calls.single.method, 'open');
        expect((calls.single.arguments as Map)['subtitleStyle'], {
          'size': 150,
          'lift': 10,
          'color': 0xFFFFE14D,
          'edge': 'box',
          'bold': true,
        });

        await player.subtitleStyle(const SubtitleStyle(size: 90));
        final change = calls.last;
        expect(change.method, 'subtitleStyle');
        expect((change.arguments as Map)['playerId'], isA<String>());
        expect((change.arguments as Map)['style'], {
          'size': 90,
          'lift': 0,
          'color': 0xFFFFFFFF,
          'edge': 'outline',
          'bold': false,
        });
        await player.dispose();
        expect(calls.last.method, 'close');
      },
    );

    test(
      'a binding gives its engine the saved style and later changes',
      () async {
        final store = SubtitleStyleStore(
          MemoryPreferenceStore()
            ..values[_key] = jsonEncode(
              const SubtitleStyle(size: 130).toJson(),
            ),
        );
        final engine = _Engine();
        final binding = SubtitleStyleBinding(engine, store);
        await pumpEventQueue();
        expect(engine.styles, [const SubtitleStyle(size: 130)]);

        await store.update(store.style.raised());
        expect(engine.styles.last, const SubtitleStyle(size: 130, lift: 2));

        // A second player picks up the loaded style at once.
        final other = _Engine();
        final second = SubtitleStyleBinding(other, store);
        await pumpEventQueue();
        expect(other.styles, [const SubtitleStyle(size: 130, lift: 2)]);

        binding.dispose();
        second.dispose();
        await store.update(store.style.larger());
        expect(engine.styles, hasLength(2));
        expect(other.styles, hasLength(1));
      },
    );
  });

  testWidgets('the DLNA player shows cast videos in the style', (tester) async {
    final store = SubtitleStyleStore(
      MemoryPreferenceStore()..values[_key] = jsonEncode(_styled.toJson()),
    );
    final engine = _Engine();
    await tester.pumpWidget(
      MaterialApp(
        home: DlnaPlayerPage(
          media: DlnaMedia(
            uri: Uri.parse('http://192.168.1.20:8080/video.mp4'),
            metadata: '',
          ),
          engine: engine,
          subtitleStyle: store,
        ),
      ),
    );
    await tester.pump();
    expect(engine.opened, isTrue);
    expect(engine.styles, [_styled]);

    await store.update(_styled.lowered());
    expect(engine.styles.last, _styled.lowered());

    await tester.pumpWidget(const SizedBox());
    await store.reset();
    expect(engine.styles, hasLength(2));
  });

  testWidgets('DLNA playback progress does not postpone hiding controls', (
    tester,
  ) async {
    final engine = _Engine();
    await tester.pumpWidget(
      MaterialApp(
        home: DlnaPlayerPage(
          media: DlnaMedia(
            uri: Uri.parse('http://192.168.1.20:8080/video.mp4'),
            metadata: '',
          ),
          television: true,
          engine: engine,
          subtitleStyle: SubtitleStyleStore(MemoryPreferenceStore()),
        ),
      ),
    );
    final pause = find.byTooltip('暂停');
    engine.emit(EngineState.playing, 0);
    await tester.pump();
    for (var second = 1; second < 10; second++) {
      await tester.pump(const Duration(seconds: 1));
      engine.emit(EngineState.playing, second);
      await tester.pump();
      expect(pause, findsOneWidget);
    }
    await tester.pump(const Duration(seconds: 1));
    expect(pause, findsNothing);
    expect(find.byTooltip('返回'), findsNothing);
    engine.emit(EngineState.playing, 10);
    await tester.pump();
    expect(pause, findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(pause, findsOneWidget);
    expect(
      Focus.of(tester.element(find.byIcon(Icons.pause_rounded)))
          .hasPrimaryFocus,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('without libass, Flutter draws mpv text in the style', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final lines = StreamController<List<String>>.broadcast();
    addTearDown(lines.close);
    final style = ValueNotifier(const SubtitleStyle());
    addTearDown(style.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          lines: lines.stream,
          current: () => const ['', ''],
          style: style,
        ),
      ),
    );
    expect(find.byType(Text), findsNothing);

    // Stream events arrive in a microtask, before the next frame.
    lines.add(const ['  第一行字幕 ', 'Second line', '']);
    await tester.pump(Duration.zero);
    const text = '第一行字幕\nSecond line';
    // The outline is a stroked copy under the text.
    final outlined = tester.widgetList<Text>(find.text(text)).toList();
    expect(outlined, hasLength(2));
    expect(outlined.first.style!.foreground!.style, PaintingStyle.stroke);
    expect(outlined.last.style!.color, SubtitleColor.white.color);
    expect(outlined.last.style!.fontSize, closeTo(720 * 0.0533, 0.01));
    expect(
      tester.getRect(find.text(text).last).bottom,
      closeTo(720 * (1 - 0.06), 0.5),
    );

    style.value = _styled;
    await tester.pump();
    final boxed = tester.widget<Text>(find.text(text));
    final size = 720 * 0.0533 * 1.5;
    expect(boxed.style!.fontSize, closeTo(size, 0.01));
    expect(boxed.style!.color, SubtitleColor.yellow.color);
    expect(boxed.style!.fontWeight, FontWeight.w700);
    expect(
      find.ancestor(of: find.text(text), matching: find.byType(DecoratedBox)),
      findsWidgets,
    );
    // Raised by 10% of the picture height, plus the box padding.
    expect(
      tester.getRect(find.text(text)).bottom,
      closeTo(720 * (1 - 0.06 - 0.10) - size * 0.08, 0.5),
    );

    style.value = const SubtitleStyle(edge: SubtitleEdge.shadow);
    await tester.pump();
    expect(tester.widget<Text>(find.text(text)).style!.shadows, hasLength(1));

    lines.add(const ['', '']);
    await tester.pump(Duration.zero);
    expect(find.byType(Text), findsNothing);

    // On a portrait screen the text follows the 16:9 picture's height.
    tester.view.physicalSize = const Size(400, 800);
    lines.add(const ['竖屏']);
    await tester.pump(Duration.zero);
    expect(
      tester.widgetList<Text>(find.text('竖屏')).last.style!.fontSize,
      closeTo(400 * 9 / 16 * 0.0533, 0.01),
    );
  });
}

class _Engine extends PlayerEngine {
  final _events = StreamController<PlayerSnapshot>.broadcast();
  final styles = <SubtitleStyle>[];
  int? _generation;
  bool get opened => _generation != null;

  void emit(EngineState state, int seconds) => _events.add(
    PlayerSnapshot(
      generation: _generation!,
      state: state,
      position: Duration(seconds: seconds),
      duration: const Duration(minutes: 1),
      seekable: true,
      firstFrame: true,
    ),
  );

  @override
  Future<void> subtitleStyle(SubtitleStyle style) async => styles.add(style);
  @override
  Stream<PlayerSnapshot> get snapshots => _events.stream;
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
  Future<void> dispose() => _events.close();
}

class _SlowPreferences extends MemoryPreferenceStore {
  _SlowPreferences(this._read);

  final Future<String?> _read;

  @override
  Future<String?> read(String key) => _read;
}

class _FailingPreferences extends MemoryPreferenceStore {
  @override
  Future<void> write(String key, String value) async =>
      throw StateError('storage unavailable');
}
