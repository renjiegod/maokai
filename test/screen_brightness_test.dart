import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/playback/player_panels.dart';
import 'package:maokai/playback/screen_brightness.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('maokai/screen_brightness');

  group('screen brightness', () {
    late List<MethodCall> calls;
    late double system;
    Completer<void>? slow;

    setUp(() {
      calls = [];
      system = 0.4;
      slow = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'system') return system;
            if (call.method == 'set') await slow?.future;
            return null;
          });
    });

    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    testWidgets('starts from the system brightness and reads it again when '
        'the app returns', (tester) async {
      final brightness = ScreenBrightness();
      brightness.start();
      await tester.pump();
      expect(brightness.value, 0.4);

      // Changed in quick settings while the shade covered the app.
      system = 0.7;
      await _lifecycle(tester, AppLifecycleState.inactive);
      await _lifecycle(tester, AppLifecycleState.resumed);
      await tester.pump();
      expect(brightness.value, 0.7);

      // Once the player sets its own brightness, the system's no longer
      // applies to this window.
      brightness.set(0.3);
      await tester.pump();
      system = 0.9;
      await _lifecycle(tester, AppLifecycleState.inactive);
      await _lifecycle(tester, AppLifecycleState.resumed);
      await tester.pump();
      expect(brightness.value, 0.3);

      await brightness.dispose();
      expect(calls.last.method, 'restore');
    });

    testWidgets('sends only the latest of quick changes and restores the '
        'system brightness once', (tester) async {
      final brightness = ScreenBrightness();
      slow = Completer<void>();
      brightness
        ..set(0.5)
        ..set(0.6)
        ..set(1.4);
      expect(brightness.value, 1.0);
      await tester.pump();
      slow!.complete();
      await tester.pump();
      expect(
        [
          for (final call in calls)
            if (call.method == 'set') call.arguments,
        ],
        [0.5, 1.0],
      );

      await brightness.dispose();
      await brightness.dispose();
      expect(calls.where((call) => call.method == 'restore'), hasLength(1));

      // A player that never changed the brightness leaves the window alone.
      calls.clear();
      await ScreenBrightness().dispose();
      expect(calls, isEmpty);
    });
  });

  testWidgets('a swipe on the left half sets the screen brightness', (
    tester,
  ) async {
    final brightness = <double>[];
    final volumes = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 900,
          height: 400,
          child: PlayerGestureLayer(
            onTap: () {},
            position: () => Duration.zero,
            duration: () => const Duration(minutes: 30),
            canSeek: () => true,
            volume: () => 0.5,
            onSeek: (_) {},
            onTogglePlay: () {},
            onBoost: (_) {},
            onVolume: volumes.add,
            brightness: () => 0.3,
            onBrightness: brightness.add,
          ),
        ),
      ),
    );
    final box = tester.getRect(find.byType(PlayerGestureLayer));

    final swipe = await tester.startGesture(
      Offset(box.left + box.width * 0.2, box.center.dy + 100),
    );
    for (var step = 0; step < 4; step++) {
      await swipe.moveBy(const Offset(0, -35));
      await tester.pump();
    }
    expect(brightness, isNotEmpty);
    expect(brightness.last, greaterThan(0.3));
    expect(volumes, isEmpty);
    expect(find.text('亮度 ${(brightness.last * 100).round()}%'), findsOneWidget);
    expect(find.byIcon(Icons.brightness_medium_rounded), findsOneWidget);
    await swipe.up();
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('亮度'), findsNothing);

    // Down to the darkest, and the right half still sets the volume.
    await tester.dragFrom(
      Offset(box.left + box.width * 0.2, box.top + 20),
      const Offset(0, 360),
    );
    await tester.pump();
    expect(brightness.last, 0);
    expect(find.text('亮度 0%'), findsOneWidget);
    await tester.dragFrom(
      Offset(box.left + box.width * 0.8, box.center.dy + 100),
      const Offset(0, -140),
    );
    await tester.pump();
    expect(volumes.last, greaterThan(0.5));
    expect(find.textContaining('亮度'), findsNothing);
    expect(find.textContaining('音量'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });
}

Future<void> _lifecycle(WidgetTester tester, AppLifecycleState state) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/lifecycle',
      const StringCodec().encodeMessage(state.toString()),
      (_) {},
    );
