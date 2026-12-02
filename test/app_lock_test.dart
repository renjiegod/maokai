import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/security/app_lock.dart';
import 'package:maokai/security/lock_credential.dart';
import 'package:maokai/ui/app_lock_view.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:material_ui/material_ui.dart';

String _hex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

class _FailingStore implements PreferenceStore {
  @override
  Future<String?> read(String key) async =>
      throw PlatformException(code: 'keystore');

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

class _Clock {
  DateTime now = DateTime(2026, 11, 30, 20);

  DateTime call() => now;

  void advance(Duration duration) => now = now.add(duration);
}

AppLockController _controller(
  _Clock clock, {
  PreferenceStore? settings,
  PreferenceStore? secrets,
  bool observe = false,
  Future<void> Function()? onLock,
  Future<void> Function()? leaveApp,
}) => AppLockController(
  settingsStore: settings ?? MemoryPreferenceStore(),
  secretStore: secrets ?? MemoryPreferenceStore(),
  derive: deriveInline,
  iterations: 64,
  clock: clock.call,
  observeLifecycle: observe,
  onLock: onLock,
  leaveApp: leaveApp ?? () async {},
);

/// A controller with the PIN 2468 that is locked, as after a cold start.
Future<AppLockController> _lockedPin(
  _Clock clock, {
  bool autoUnlock = true,
  bool observe = false,
  Future<void> Function()? leaveApp,
}) async {
  final settings = MemoryPreferenceStore();
  final secrets = MemoryPreferenceStore();
  final setup = _controller(clock, settings: settings, secrets: secrets);
  await setup.load();
  await setup.enable(LockMethod.pin, '2468');
  if (!autoUnlock) await setup.setAutoUnlock(false);
  setup.dispose();
  final lock = _controller(
    clock,
    settings: settings,
    secrets: secrets,
    observe: observe,
    leaveApp: leaveApp,
  );
  await lock.load();
  return lock;
}

Future<void> _pumpGate(
  WidgetTester tester,
  AppLockController lock, {
  bool television = false,
  Widget? home,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select):
            const ActivateIntent(),
      },
      builder: (context, child) =>
          AppLockGate(controller: lock, television: television, child: child!),
      home:
          home ??
          Scaffold(
            body: Center(
              child: TextButton(onPressed: () {}, child: const Text('应用内容')),
            ),
          ),
    ),
  );
  await tester.pump();
}

Future<void> _tapPin(WidgetTester tester, String pin) async {
  for (final digit in pin.split('')) {
    await tester.tap(find.byKey(ValueKey('lock-key-$digit')));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

/// Whether the primary focus sits inside the PIN key [id].
bool _keyFocused(String id) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  var found = false;
  context.visitAncestorElements((element) {
    found = element.widget.key == ValueKey('lock-key-$id');
    return !found;
  });
  return found;
}

String? _message(WidgetTester tester) {
  final message = find.byKey(const ValueKey('lock-message'));
  return message.evaluate().isEmpty ? null : tester.widget<Text>(message).data;
}

void main() {
  group('PBKDF2-HMAC-SHA256', () {
    test('matches the published test vectors', () {
      expect(
        _hex(
          pbkdf2HmacSha256(
            utf8.encode('password'),
            utf8.encode('salt'),
            iterations: 1,
          ),
        ),
        '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
      );
      expect(
        _hex(
          pbkdf2HmacSha256(
            utf8.encode('password'),
            utf8.encode('salt'),
            iterations: 4096,
          ),
        ),
        'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a',
      );
      // RFC 7914 section 11: two output blocks.
      expect(
        _hex(
          pbkdf2HmacSha256(
            utf8.encode('passwd'),
            utf8.encode('salt'),
            iterations: 1,
            length: 64,
          ),
        ),
        '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc'
        '49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783',
      );
    });

    test('the production cost stays fast enough for TV boxes', () async {
      final watch = Stopwatch()..start();
      pbkdf2HmacSha256(
        utf8.encode('pin:246813'),
        List.filled(16, 7),
        iterations: lockHashIterations,
      );
      watch.stop();
      // ignore: avoid_print
      print(
        'PBKDF2-HMAC-SHA256 × $lockHashIterations: '
        '${watch.elapsedMilliseconds} ms on this machine',
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      // The background isolate derives the same key.
      expect(
        await deriveInBackground(utf8.encode('pin:1234'), [1, 2, 3], 10),
        pbkdf2HmacSha256(utf8.encode('pin:1234'), [1, 2, 3], iterations: 10),
      );
    });
  });

  test('credentials are salted, survive JSON and check the secret', () async {
    final first = await LockCredential.create(
      LockMethod.pin,
      '2468',
      derive: deriveInline,
      iterations: 100,
    );
    final second = await LockCredential.create(
      LockMethod.pin,
      '2468',
      derive: deriveInline,
      iterations: 100,
    );
    expect(first.salt, isNot(second.salt));
    expect(first.hash, isNot(second.hash));
    final stored = jsonEncode(first.toJson());
    expect(stored, isNot(contains('2468')));
    final restored = LockCredential.fromJson(jsonDecode(stored))!;
    expect(restored.length, 4);
    expect(await restored.verify('2468', derive: deriveInline), isTrue);
    expect(await restored.verify('2469', derive: deriveInline), isFalse);
    expect(LockCredential.fromJson({'version': 99}), isNull);

    expect(isValidPin('123'), isFalse);
    expect(isValidPin('1234'), isTrue);
    expect(isValidPin('123456'), isTrue);
    expect(isValidPin('1234567'), isFalse);
    expect(isValidPin('12a4'), isFalse);
    expect(isValidPattern([0, 1, 2]), isFalse);
    expect(isValidPattern([0, 1, 2, 1]), isFalse);
    expect(isValidPattern([0, 4, 8, 5]), isTrue);
  });

  group('AppLockController', () {
    test('locks on a cold start once enabled', () async {
      final clock = _Clock();
      final unlocked = _controller(clock);
      await unlocked.load();
      expect(unlocked.enabled, isFalse);
      expect(unlocked.locked, isFalse);

      final lock = await _lockedPin(clock);
      expect(lock.enabled, isTrue);
      expect(lock.locked, isTrue);
      expect(lock.pinLength, 4);
      expect(await lock.unlock('2468'), UnlockOutcome.accepted);
      expect(lock.locked, isFalse);
    });

    test(
      'five wrong attempts start a cooldown that survives a restart',
      () async {
        final clock = _Clock();
        final settings = MemoryPreferenceStore();
        final secrets = MemoryPreferenceStore();
        final setup = _controller(clock, settings: settings, secrets: secrets);
        await setup.load();
        await setup.enable(LockMethod.pin, '2468');
        var lock = _controller(clock, settings: settings, secrets: secrets);
        await lock.load();

        for (
          var attempt = 1;
          attempt < AppLockController.maxFailures;
          attempt++
        ) {
          expect(await lock.unlock('0000'), UnlockOutcome.rejected);
          expect(lock.attemptsLeft, AppLockController.maxFailures - attempt);
        }
        expect(await lock.unlock('0000'), UnlockOutcome.rejected);
        expect(lock.cooldownRemaining, AppLockController.cooldown);
        // Even the right PIN waits for the cooldown.
        expect(await lock.unlock('2468'), UnlockOutcome.coolingDown);

        // Restarting the app does not reset the counter.
        clock.advance(const Duration(seconds: 10));
        lock = _controller(clock, settings: settings, secrets: secrets);
        await lock.load();
        expect(lock.locked, isTrue);
        expect(lock.cooldownRemaining, const Duration(seconds: 20));
        expect(lock.cooldownSeconds, 20);

        clock.advance(const Duration(seconds: 20));
        expect(lock.cooldownRemaining, Duration.zero);
        expect(lock.attemptsLeft, AppLockController.maxFailures);
        expect(await lock.unlock('1111'), UnlockOutcome.rejected);
        expect(lock.attemptsLeft, AppLockController.maxFailures - 1);
        expect(await lock.unlock('2468'), UnlockOutcome.accepted);
        expect(lock.attemptsLeft, AppLockController.maxFailures);
        expect(secrets.values.containsKey('maokai_app_lock_attempts'), isFalse);
      },
    );

    test('turning the clock back cannot extend the cooldown', () async {
      final clock = _Clock();
      final lock = await _lockedPin(clock);
      for (
        var attempt = 0;
        attempt < AppLockController.maxFailures;
        attempt++
      ) {
        await lock.unlock('0000');
      }
      clock.advance(const Duration(days: -1));
      expect(lock.cooldownRemaining, AppLockController.cooldown);
      clock.advance(AppLockController.cooldown);
      expect(lock.cooldownRemaining, Duration.zero);
    });

    test(
      'locks again only after the whole app was hidden for the delay',
      () async {
        final clock = _Clock();
        var pauses = 0;
        final settings = MemoryPreferenceStore();
        final secrets = MemoryPreferenceStore();
        final lock = _controller(
          clock,
          settings: settings,
          secrets: secrets,
          onLock: () async => pauses++,
        );
        await lock.load();

        // Without a lock nothing happens.
        lock.handleLifecycle(AppLifecycleState.hidden);
        clock.advance(const Duration(minutes: 10));
        lock.handleLifecycle(AppLifecycleState.resumed);
        expect(lock.locked, isFalse);

        await lock.enable(LockMethod.pin, '2468');
        expect(lock.settings.delay, const Duration(seconds: 30));

        // Losing focus to another window or picture-in-picture is not hiding.
        lock.handleLifecycle(AppLifecycleState.inactive);
        clock.advance(const Duration(minutes: 10));
        lock.handleLifecycle(AppLifecycleState.resumed);
        expect(lock.locked, isFalse);

        lock
          ..handleLifecycle(AppLifecycleState.inactive)
          ..handleLifecycle(AppLifecycleState.hidden)
          ..handleLifecycle(AppLifecycleState.paused);
        clock.advance(const Duration(seconds: 29));
        lock
          ..handleLifecycle(AppLifecycleState.hidden)
          ..handleLifecycle(AppLifecycleState.inactive)
          ..handleLifecycle(AppLifecycleState.resumed);
        expect(lock.locked, isFalse);

        lock.handleLifecycle(AppLifecycleState.hidden);
        clock.advance(const Duration(seconds: 30));
        lock.handleLifecycle(AppLifecycleState.resumed);
        expect(lock.locked, isTrue);
        expect(pauses, 1);
        expect(await lock.unlock('2468'), UnlockOutcome.accepted);

        // 立即 locks as soon as the app is hidden, before it shows again.
        await lock.setDelay(Duration.zero);
        lock.handleLifecycle(AppLifecycleState.hidden);
        expect(lock.locked, isTrue);
        expect(pauses, 2);
        lock.handleLifecycle(AppLifecycleState.resumed);
        expect(await lock.unlock('2468'), UnlockOutcome.accepted);

        await lock.setDelay(const Duration(minutes: 5));
        final restarted = _controller(
          clock,
          settings: settings,
          secrets: secrets,
        );
        await restarted.load();
        expect(restarted.settings.delay, const Duration(minutes: 5));
        lock.handleLifecycle(AppLifecycleState.paused);
        clock.advance(const Duration(minutes: 4));
        lock.handleLifecycle(AppLifecycleState.resumed);
        expect(lock.locked, isFalse);
      },
    );

    test(
      'a missing credential turns the lock off, an unreadable one keeps it',
      () async {
        final clock = _Clock();
        final settings = MemoryPreferenceStore()
          ..values['app_lock.settings'] = jsonEncode(
            const AppLockSettings(enabled: true).toJson(),
          );
        final missing = _controller(clock, settings: settings);
        await missing.load();
        expect(missing.locked, isFalse);
        expect(missing.enabled, isFalse);
        expect(
          jsonDecode(settings.values['app_lock.settings']!)['enabled'],
          isFalse,
        );

        settings.values['app_lock.settings'] = jsonEncode(
          const AppLockSettings(enabled: true).toJson(),
        );
        final unreadable = _controller(
          clock,
          settings: settings,
          secrets: _FailingStore(),
        );
        await unreadable.load();
        expect(unreadable.locked, isTrue);
        expect(unreadable.loadFailure, isNotNull);
        expect(await unreadable.unlock('2468'), UnlockOutcome.rejected);
        expect(unreadable.locked, isTrue);
      },
    );
  });

  test('macOS does not disable an older app lock with no local PIN', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final settings = MemoryPreferenceStore()
      ..values['app_lock.settings'] = jsonEncode(
        const AppLockSettings(enabled: true).toJson(),
      );
    final lock = _controller(_Clock(), settings: settings);
    addTearDown(lock.dispose);

    await lock.load();

    expect(lock.locked, isTrue);
    expect(lock.loadFailure?.message, contains('旧版关闭应用锁后再升级'));
    expect(lock.settings.enabled, isTrue);
    expect(
      jsonDecode(settings.values['app_lock.settings']!)['enabled'],
      isTrue,
    );
  });

  group('lock screen', () {
    testWidgets('covers the app until the PIN is entered', (tester) async {
      final clock = _Clock();
      final lock = await _lockedPin(clock);
      addTearDown(lock.dispose);
      var opened = 0;
      await _pumpGate(
        tester,
        lock,
        home: Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => opened++,
              child: const Text('应用内容'),
            ),
          ),
        ),
      );

      expect(find.text('Maokai 已锁定'), findsOneWidget);
      expect(_message(tester), '输入 PIN 码');
      // The app below ignores taps while locked.
      await tester.tap(find.text('应用内容'), warnIfMissed: false);
      expect(opened, 0);

      await _tapPin(tester, '24');
      await tester.tap(find.byKey(const ValueKey('lock-key-delete')));
      await tester.pump();
      await _tapPin(tester, '468');
      expect(find.text('Maokai 已锁定'), findsNothing);
      await tester.tap(find.text('应用内容'));
      expect(opened, 1);
    });

    testWidgets('wrong PINs shake, count down and then cool down', (
      tester,
    ) async {
      final clock = _Clock();
      final lock = await _lockedPin(clock);
      addTearDown(lock.dispose);
      await _pumpGate(tester, lock);

      await _tapPin(tester, '1111');
      expect(_message(tester), 'PIN 码不正确，还可以尝试 4 次');
      for (var attempt = 0; attempt < 4; attempt++) {
        await _tapPin(tester, '1111');
      }
      expect(_message(tester), '尝试次数过多，请在 30 秒后重试');

      // Keys do nothing during the cooldown.
      await _tapPin(tester, '2468');
      expect(find.text('Maokai 已锁定'), findsOneWidget);

      clock.advance(const Duration(seconds: 12));
      await tester.pump(const Duration(seconds: 1));
      expect(_message(tester), '尝试次数过多，请在 18 秒后重试');

      clock.advance(const Duration(seconds: 18));
      await tester.pump(const Duration(seconds: 1));
      expect(_message(tester), '输入 PIN 码');
      await _tapPin(tester, '2468');
      expect(find.text('Maokai 已锁定'), findsNothing);
    });

    testWidgets('a keyboard enters digits, deletes and confirms', (
      tester,
    ) async {
      final clock = _Clock();
      final lock = await _lockedPin(clock, autoUnlock: false);
      addTearDown(lock.dispose);
      await _pumpGate(tester, lock);
      expect(find.byKey(const ValueKey('lock-key-confirm')), findsOneWidget);

      for (final key in [
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.numpad4,
        LogicalKeyboardKey.digit9,
        LogicalKeyboardKey.backspace,
        LogicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit8,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pump();
      }
      // Without auto-unlock the full PIN waits for Enter.
      expect(find.text('Maokai 已锁定'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Maokai 已锁定'), findsNothing);
    });

    testWidgets('a TV remote moves between keys and restores focus', (
      tester,
    ) async {
      final clock = _Clock();
      final lock = await _lockedPin(clock);
      addTearDown(lock.dispose);
      await lock.unlock('2468');
      await _pumpGate(tester, lock, television: true);
      final appButton = find.text('应用内容');
      Focus.of(tester.element(appButton)).requestFocus();
      await tester.pump();

      lock.lockNow();
      await tester.pumpAndSettle();
      expect(_keyFocused('1'), isTrue);

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.arrowRight);
      expect(_keyFocused('2'), isTrue);
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.arrowLeft);
      expect(_keyFocused('4'), isTrue);
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.arrowLeft);
      expect(_keyFocused('8'), isTrue);
      await press(LogicalKeyboardKey.select);

      expect(find.text('Maokai 已锁定'), findsNothing);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<TextButton>(),
        isNotNull,
      );
    });

    testWidgets('back on the lock screen leaves pages behind it alone', (
      tester,
    ) async {
      final clock = _Clock();
      // Registered before the app's navigator, like the real provider.
      var left = 0;
      final lock = await _lockedPin(
        clock,
        observe: true,
        leaveApp: () async => left++,
      );
      addTearDown(lock.dispose);
      await lock.unlock('2468');
      await _pumpGate(tester, lock);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('播放页')),
        ),
      );
      await tester.pumpAndSettle();

      lock.lockNow();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(left, 1);
      await _tapPin(tester, '2468');
      expect(find.text('播放页'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('播放页'), findsNothing);
      expect(left, 1);
    });
  });

  group('privacy settings', () {
    Future<AppLockController> pumpSettings(
      WidgetTester tester,
      _Clock clock, {
      bool allowPattern = false,
    }) async {
      final lock = _controller(clock);
      addTearDown(lock.dispose);
      await lock.load();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appLockProvider.overrideWithValue(lock)],
          child: MaterialApp(
            builder: (context, child) =>
                AppLockGate(controller: lock, television: false, child: child!),
            home: Scaffold(
              body: ListView(
                children: [
                  AppLockSettingsSection(
                    television: false,
                    allowPattern: allowPattern,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return lock;
    }

    testWidgets('turning the lock on asks for the PIN twice', (tester) async {
      final lock = await pumpSettings(tester, _Clock());
      expect(find.text('锁定延时'), findsNothing);

      await tester.tap(find.text('应用锁'));
      await tester.pumpAndSettle();
      expect(find.text('设置应用锁'), findsOneWidget);
      await _tapPin(tester, '135');
      await tester.tap(find.byKey(const ValueKey('lock-key-confirm')));
      await tester.pumpAndSettle();
      expect(_message(tester), 'PIN 码需要 4 到 6 位数字');

      await _tapPin(tester, '1357');
      await tester.tap(find.byKey(const ValueKey('lock-key-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('再输入一次 PIN 码'), findsOneWidget);
      await _tapPin(tester, '1358');
      expect(_message(tester), '两次输入不一致，请重新设置');
      expect(lock.enabled, isFalse);

      await _tapPin(tester, '1357');
      await tester.tap(find.byKey(const ValueKey('lock-key-confirm')));
      await tester.pumpAndSettle();
      await _tapPin(tester, '1357');
      expect(lock.enabled, isTrue);
      expect(lock.locked, isFalse);
      expect(find.text('应用锁已开启'), findsOneWidget);
      expect(find.text('锁定延时'), findsOneWidget);
      expect(find.text('30 秒'), findsOneWidget);
      expect(await lock.check('1357'), UnlockOutcome.accepted);
    });

    testWidgets('changing and turning off need the current PIN', (
      tester,
    ) async {
      final lock = await pumpSettings(tester, _Clock());
      await lock.enable(LockMethod.pin, '2468');
      await tester.pumpAndSettle();

      await tester.tap(find.text('更改 PIN 码'));
      await tester.pumpAndSettle();
      expect(find.text('验证当前 PIN 码'), findsOneWidget);
      await _tapPin(tester, '1111');
      expect(_message(tester), 'PIN 码不正确，还可以尝试 4 次');
      await _tapPin(tester, '2468');
      expect(find.text('更改应用锁'), findsOneWidget);
      await _tapPin(tester, '97531');
      await tester.tap(find.byKey(const ValueKey('lock-key-confirm')));
      await tester.pumpAndSettle();
      await _tapPin(tester, '97531');
      expect(find.text('应用锁已更新'), findsOneWidget);
      expect(await lock.check('97531'), UnlockOutcome.accepted);

      await tester.tap(find.byKey(const ValueKey('app-lock-delay')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即').last);
      await tester.pumpAndSettle();
      expect(lock.settings.delay, Duration.zero);

      // Turning off without the PIN keeps the lock.
      await tester.tap(find.text('应用锁'));
      await tester.pumpAndSettle();
      expect(find.text('关闭应用锁'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(lock.enabled, isTrue);

      await tester.tap(find.text('应用锁'));
      await tester.pumpAndSettle();
      await _tapPin(tester, '97531');
      expect(lock.enabled, isFalse);
      expect(find.text('锁定延时'), findsNothing);
    });

    testWidgets('turning the lock off keeps the remote on its switch', (
      tester,
    ) async {
      final lock = await pumpSettings(tester, _Clock());
      await lock.enable(LockMethod.pin, '2468');
      await tester.pumpAndSettle();
      FocusNode tile() => Focus.of(tester.element(find.text('应用锁')));
      tile().requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('关闭应用锁'), findsOneWidget);
      await _tapPin(tester, '2468');
      await tester.pumpAndSettle();
      expect(lock.enabled, isFalse);
      expect(tile().hasPrimaryFocus, isTrue);
    });

    testWidgets('a pattern is drawn twice and then unlocks the app', (
      tester,
    ) async {
      final lock = await pumpSettings(tester, _Clock(), allowPattern: true);
      Future<void> draw(List<int> dots) async {
        final pad = tester.getTopLeft(
          find.byKey(const ValueKey('lock-pattern')),
        );
        const cell = 264 / 3;
        Offset center(int dot) =>
            pad + Offset((dot % 3 + 0.5) * cell, (dot ~/ 3 + 0.5) * cell);
        final gesture = await tester.startGesture(center(dots.first));
        for (final dot in dots.skip(1)) {
          await gesture.moveTo(center(dot));
          await tester.pump();
        }
        await gesture.up();
        await tester.pumpAndSettle();
      }

      await tester.tap(find.text('应用锁'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('图案'));
      await tester.pumpAndSettle();
      expect(find.text('连接至少 4 个点'), findsOneWidget);
      await draw([0, 1, 2]);
      expect(_message(tester), '至少连接 4 个点');
      await draw([0, 1, 2, 5]);
      expect(find.text('再绘制一次图案'), findsOneWidget);
      // Passing over dot 1 joins it, so 0 → 2 → 5 is the same pattern.
      await draw([0, 2, 5]);
      expect(lock.enabled, isTrue);
      expect(lock.method, LockMethod.pattern);
      expect(find.text('打开 Maokai 时需要绘制图案'), findsOneWidget);
      expect(find.text('输完 PIN 码自动解锁'), findsNothing);

      lock.lockNow();
      await tester.pumpAndSettle();
      expect(_message(tester), '绘制解锁图案');
      await draw([3, 4, 5, 8]);
      expect(_message(tester), '图案不正确，还可以尝试 4 次');
      await draw([0, 1, 2, 5]);
      expect(find.text('Maokai 已锁定'), findsNothing);
    });
  });
}
