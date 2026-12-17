import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/cloud_api.dart';
import 'package:maokai/cloud/diagnostic_reports.dart';
import 'package:maokai/cloud/remote.dart';
import 'package:maokai/cloud/remote_settings.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/network/global_proxy.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  test(
    'TV previous exit respects the reporting window and is sent once',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final directory = await Directory.systemTemp.createTemp('maokai-exit-');
      addTearDown(() => directory.delete(recursive: true));
      final api = _DiagnosticApi()..unreachable = false;
      addTearDown(api.close);
      final log = DiagnosticLog(supportDirectory: () async => directory);
      final preferences = SharedPreferencesAsync();
      final reporter = DiagnosticReporter(api, preferences, log: log);
      addTearDown(reporter.dispose);
      const channel = MethodChannel('maokai/diagnostics');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var reads = 0;
      var stamp = DateTime.now().subtract(const Duration(minutes: 10));
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'previousExit');
        reads++;
        return {
          'reason': 'low_memory',
          'status': 0,
          'timestamp': stamp.millisecondsSinceEpoch,
          'description': 'private system text',
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await reporter.initialize();
      await reporter.checkPreviousExit();
      expect(reads, 0);
      await reporter.bind(1, 'device-session');
      await reporter.checkPreviousExit();
      expect(await reporter.uploadNow(), 1);
      final event = api.attempts.single.single;
      expect(event['code'], 'android_previous_exit');
      final details = event['context'] as Map;
      expect(
        details.keys,
        unorderedEquals(['reason', 'exitStatus', 'elapsedMs']),
      );
      expect(details['reason'], 'low_memory');
      expect(details['exitStatus'], 0);
      expect(details['elapsedMs'], greaterThanOrEqualTo(600000));
      expect(jsonEncode(event), isNot(contains('private system text')));
      await reporter.checkPreviousExit();
      expect(await reporter.uploadNow(), 0);
      await reporter.setEnabled(false);
      await reporter.checkPreviousExit();
      expect(reads, 2);
      stamp = DateTime.now().subtract(const Duration(minutes: 5));
      await reporter.setEnabled(true);
      await reporter.checkPreviousExit();
      expect(await reporter.uploadNow(), 0);
      await reporter.bind(2, 'other-session', newSession: true);
      await reporter.checkPreviousExit();
      expect(await reporter.uploadNow(), 0);
    },
  );

  test(
    'diagnostics retry persisted events with the same IDs and omit local data',
    () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final directory = await Directory.systemTemp.createTemp(
        'maokai-reports-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final api = _DiagnosticApi();
      addTearDown(api.close);
      final log = DiagnosticLog(supportDirectory: () async => directory);
      final preferences = SharedPreferencesAsync();
      final reporter = DiagnosticReporter(api, preferences, log: log);
      await reporter.initialize();
      await reporter.bind(1, 'device-session', newSession: true);
      final error = log.record(
        operation: '播放媒体',
        code: 'http_404',
        message:
            'local message with https://movie.invalid/?token=fixture-token',
        statusCode: 404,
        context: {
          'stage': 'engine_event',
          'engine': 'AndroidPlayer',
          'positionMs': 32000,
          'mediaPath': '/sdcard/private.mp4',
          'server': 'https://movie.invalid',
          'proxyPassword': 'fixture-proxy-secret',
          'nativeCause': 'https://movie.invalid/?token=fixture-token',
        },
        stackTrace: StackTrace.fromString(
          '#0      Player.open (package:maokai/playback/player.dart:12:7)\n'
          '#1      Player.open (file:///sdcard/private.dart:1:2)',
        ),
      );
      await expectLater(reporter.uploadNow(), throwsA(isA<CloudException>()));
      reporter.dispose();

      final restarted = DiagnosticReporter(api, preferences, log: log);
      addTearDown(restarted.dispose);
      await restarted.initialize();
      await restarted.bind(1, 'device-session');
      api.unreachable = false;
      expect(await restarted.uploadNow(), 1);
      expect(api.attempts.last, api.attempts.first);
      expect(await restarted.uploadNow(), 0);
      final event = api.attempts.last.single;
      expect(event['id'], error.eventId);
      expect(event['diagnosticId'], error.id);
      expect(event['stack'], ['playback/player.dart:12:7']);
      expect(event['context'], {
        'stage': 'engine_event',
        'engine': 'AndroidPlayer',
        'positionMs': 32000,
      });
      expect(
        jsonEncode(event),
        isNot(matches(r'fixture-|movie\.invalid|sdcard')),
      );

      await restarted.setEnabled(false);
      log.event(
        operation: '播放媒体',
        code: 'playback_closed',
        level: AppLogLevel.info,
      );
      expect(await restarted.uploadNow(), 0);
      await restarted.setEnabled(true);
      expect(await restarted.uploadNow(), 0);
      log.event(
        operation: '播放媒体',
        code: 'playback_start',
        level: AppLogLevel.info,
      );
      restarted.unbind();
      await restarted.bind(2, 'other-session', newSession: true);
      expect(await restarted.uploadNow(), 0);
      expect(api.attempts, hasLength(2));
    },
  );

  test('remote edits affect the target settings and reject stale or unsaved routes', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final proxy = GlobalProxySettings();
    addTearDown(proxy.dispose);
    final store = EmbyStore(executor: NativeDatabase.memory());
    final app = AppController(EmbyApi(), store);
    addTearDown(() async {
      app.dispose();
      await store.close();
    });
    final playback = RemotePlayback();
    addTearDown(playback.dispose);
    final host = DeviceSettingsHost(app, playback, proxy: proxy);
    final original = EmbyRoute(
      baseUri: Uri.parse('http://original.invalid/emby/'),
    );
    final alternate = EmbyRoute(
      baseUri: Uri.parse('https://alternate.invalid/prefix/'),
      proxy: const EmbyProxy(
        host: 'route-proxy.invalid',
        port: 7890,
        username: 'route-username',
        password: 'route-password',
      ),
    );
    final account = EmbyAccount(
      serverId: 'server',
      serverName: 'Sample Emby',
      userId: 'user',
      userName: 'viewer',
      token: 'emby-token',
      route: original,
      deviceId: 'device',
    );
    await store.saveAccount(account);
    await store.saveRoute(
      account,
      EmbyServer(
        route: alternate,
        id: account.serverId,
        name: account.serverName,
        version: '',
      ),
    );
    await app.select(account);
    await proxy.save(
      const EmbyProxy(
        host: 'proxy.invalid',
        port: 8080,
        username: 'global-username',
        password: 'global-password',
      ),
      enabled: false,
    );

    final wire = await host.execute(
      DeviceSettingsCommand.getDeviceSettings,
      {},
    );
    expect(jsonEncode(wire), isNot(matches(r'username|password|emby-token')));
    final read = RemoteDeviceSettings.fromJson(wire);
    expect(read.activeRoute, original.key);
    expect(
      read.routes.map((route) => route.id),
      containsAll([original.key, alternate.key]),
    );
    expect(read.proxy.hasCredentials, isTrue);

    final switchRoute = {
      'account': read.account,
      'fromRoute': read.activeRoute,
      'route': alternate.key,
    };
    await expectLater(
      host.execute(DeviceSettingsCommand.setDeviceRoute, {
        ...switchRoute,
        'route': 'not-saved',
      }),
      throwsA(isA<RemoteFailure>()),
    );
    expect(
      (await host.execute(
        DeviceSettingsCommand.setDeviceRoute,
        switchRoute,
      ))['activeRoute'],
      alternate.key,
    );
    expect((await store.activeAccount())!.route.key, alternate.key);
    expect(app.account?.route.key, alternate.key);
    await expectLater(
      host.execute(DeviceSettingsCommand.setDeviceRoute, switchRoute),
      throwsA(isA<RemoteFailure>()),
    );

    final enable = {
      'revision': read.proxy.revision,
      'enabled': true,
      'host': 'proxy.invalid',
      'port': 8080,
      'keepCredentials': true,
    };
    await expectLater(
      host.execute(DeviceSettingsCommand.setDeviceProxy, {
        ...enable,
        'host': 'other.invalid',
      }),
      throwsA(isA<RemoteFailure>()),
    );
    final updated = await host.execute(
      DeviceSettingsCommand.setDeviceProxy,
      enable,
    );
    expect(RemoteProxySettings.fromJson(updated['proxy']).enabled, isTrue);
    expect(proxy.active?.password, 'global-password');
    await expectLater(
      host.execute(DeviceSettingsCommand.setDeviceProxy, {
        ...enable,
        'enabled': false,
      }),
      throwsA(isA<RemoteFailure>()),
    );
    final restored = GlobalProxySettings();
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.active?.host, 'proxy.invalid');
  });
}

class _DiagnosticApi extends CloudApi {
  _DiagnosticApi() : super('http://127.0.0.1:1');

  bool unreachable = true;
  final attempts = <List<Map<String, Object?>>>[];

  @override
  Future<void> reportDiagnostics(
    String token,
    List<Map<String, Object?>> events,
  ) async {
    attempts.add(events);
    if (unreachable) throw const CloudException('network', '网络不可达');
  }
}
