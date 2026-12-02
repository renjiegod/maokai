import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/playback/playback_hold.dart';
import 'package:maokai/security/app_lock.dart';
import 'package:maokai/security/lock_credential.dart';
import 'package:maokai/ui/client_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('maokai/playback_hold');
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  test('playback is held while the lock screen shows', () async {
    final settings = MemoryPreferenceStore();
    final secrets = MemoryPreferenceStore();
    AppLockController lockWith() {
      final lock = AppLockController(
        settingsStore: settings,
        secretStore: secrets,
        derive: deriveInline,
        iterations: 64,
        leaveApp: () async {},
        observeLifecycle: false,
      );
      addTearDown(lock.dispose);
      return lock;
    }

    final setup = lockWith();
    await setup.load();
    await setup.enable(LockMethod.pin, '2468');

    final hold = PlaybackHold(android: true);
    final lock = lockWith();
    hold.follow(lock, () => lock.locked);
    expect(hold.held, isFalse);

    // A cold start with the lock on shows the lock screen.
    await lock.load();
    expect(hold.held, isTrue);
    await lock.unlock('2468');
    expect(hold.held, isFalse);

    // Wrong PINs keep it held.
    lock.lockNow();
    await lock.unlock('1357');
    expect(hold.held, isTrue);
    await lock.unlock('2468');
    expect(hold.held, isFalse);

    await pumpEventQueue();
    expect(calls.map((call) => call.method), everyElement('set'));
    expect(calls.map((call) => call.arguments), [true, false, true, false]);
  });

  test('only Android hears of the hold', () async {
    final hold = PlaybackHold(android: false)..held = true;
    await pumpEventQueue();
    expect(hold.held, isTrue);
    expect(calls, isEmpty);
  });
}
