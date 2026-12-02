import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/home_widget/continue_watching.dart';
import 'package:maokai/security/app_lock.dart';
import 'package:maokai/security/lock_credential.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:path/path.dart' as p;

final _home = EmbyAccount(
  serverId: 'home',
  userId: 'user',
  serverName: '家庭影院',
  userName: 'user',
  token: 'token',
  deviceId: 'device',
  route: EmbyRoute(baseUri: Uri.parse('https://home.example.com/emby/')),
);

const _movie = EmbyItem(
  id: 'm1',
  name: '盗梦空间',
  type: 'Movie',
  runtimeTicks: 72000000000,
  primaryImageTag: 'movie-tag',
  userData: EmbyUserData(positionTicks: 36000000000),
);

const _episode = EmbyItem(
  id: 'e3',
  name: '第三集',
  type: 'Episode',
  seriesId: 's1',
  seriesName: '黑镜',
  seasonNumber: 1,
  episodeNumber: 3,
  runtimeTicks: 36000000000,
  seriesPrimaryImageTag: 'series-tag',
  userData: EmbyUserData(positionTicks: 24000000000),
);

const _lockedSnapshot = {'version': 1, 'locked': true};

class _Api extends EmbyApi {
  _Api() : super(diagnostics: DiagnosticLog());

  final images = <String>[];

  /// Holds poster downloads back while set.
  Completer<void>? gate;

  @override
  Future<void> close() async {}

  @override
  Future<Uint8List?> image(
    EmbyAccount account,
    EmbyItem item, {
    String type = 'Primary',
    int width = 320,
    CancelToken? cancelToken,
  }) async {
    images.add(item.id);
    await gate?.future;
    return Uint8List.fromList(utf8.encode('jpeg ${item.id}'));
  }
}

class _Store extends Fake implements EmbyStore {
  List<EmbyAccount> all = [_home];
  EmbyAccount? active = _home;

  @override
  Future<List<EmbyAccount>> accounts() async => all;

  @override
  Future<EmbyAccount?> activeAccount() async => active;

  @override
  Future<void> close() async {}
}

/// Records the snapshot the widget drew at each redraw, or null for none.
class _Host implements HomeWidgetHost {
  _Host(this.path);

  final String path;
  final drawn = <Map<String, dynamic>?>[];

  @override
  Future<String> directory() async => path;

  @override
  Future<void> refresh() async {
    final file = File(p.join(path, widgetSnapshotFile));
    drawn.add(
      file.existsSync()
          ? jsonDecode(file.readAsStringSync()) as Map<String, dynamic>
          : null,
    );
  }

  @override
  Future<Map<Object?, Object?>?> takeLaunch() async => null;

  @override
  set onLaunch(VoidCallback? callback) {}
}

void main() {
  late Directory directory;
  late _Host host;
  late _Api api;
  late ContinueWatchingWidget widget;
  late MemoryPreferenceStore settings;
  late MemoryPreferenceStore secrets;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('maokai-widget-lock');
    host = _Host(p.join(directory.path, 'continue_watching'));
    api = _Api();
    widget = ContinueWatchingWidget(host: host, supported: true);
    settings = MemoryPreferenceStore();
    secrets = MemoryPreferenceStore();
  });

  tearDown(() => directory.delete(recursive: true));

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

  /// Turns the lock on as if in an earlier session.
  Future<void> lockSetUpBefore() async {
    final setup = lockWith();
    await setup.load();
    await setup.enable(LockMethod.pin, '2468');
  }

  List<String> files() =>
      Directory(host.path)
          .listSync()
          .map((entry) => p.basename(entry.path))
          .toList()
        ..sort();

  Map<String, dynamic>? snapshot() {
    final file = File(p.join(host.path, widgetSnapshotFile));
    return file.existsSync()
        ? jsonDecode(file.readAsStringSync()) as Map<String, dynamic>
        : null;
  }

  List<String> titles(Map<String, dynamic>? drawn) => [
    for (final item in (drawn?['items'] as List?) ?? const [])
      (item as Map)['title'] as String,
  ];

  bool showsTitles(Map<String, dynamic>? drawn) => titles(drawn).isNotEmpty;

  test('turning the lock on replaces the titles and posters, and turning '
      'it off brings them back', () async {
    final lock = lockWith();
    widget.followLock(lock);
    // Shared before the lock settings are read: held back until they are.
    widget.share(api, _home, [_movie]);
    await widget.idle;
    expect(Directory(host.path).existsSync(), isFalse);

    await lock.load();
    await widget.idle;
    expect(titles(snapshot()), ['盗梦空间']);
    expect(files(), hasLength(2));

    await lock.enable(LockMethod.pin, '2468');
    await widget.idle;
    expect(snapshot(), _lockedSnapshot);
    // The posters are gone too, not just left out of the snapshot.
    expect(files(), [widgetSnapshotFile]);
    expect(host.drawn.last, _lockedSnapshot);

    // The home page loading again behind the lock reaches nothing.
    final draws = host.drawn.length;
    widget.share(api, _home, [_movie, _episode]);
    await widget.publish(api, _home, [_movie, _episode]);
    await widget.clear();
    await widget.idle;
    expect(snapshot(), _lockedSnapshot);
    expect(files(), [widgetSnapshotFile]);
    expect(api.images, ['m1']);
    expect(host.drawn, hasLength(draws));

    // Unlocking the app leaves the widget locked; turning the lock off
    // shows the latest row.
    lock.lockNow();
    await lock.unlock('2468');
    await widget.idle;
    expect(snapshot(), _lockedSnapshot);
    await lock.disable();
    await widget.idle;
    expect(titles(snapshot()), ['盗梦空间', '黑镜']);
    expect(files(), hasLength(3));
    expect(titles(host.drawn.last), ['盗梦空间', '黑镜']);
  });

  test(
    'a lock that is on at start covers what the widget drew before',
    () async {
      await lockSetUpBefore();
      // Drawn by an earlier session.
      await ContinueWatchingWidget(
        host: host,
        supported: true,
      ).publish(api, _home, [_movie]);
      expect(files(), hasLength(2));

      final lock = lockWith();
      widget.followLock(lock);
      widget.share(api, _home, [_movie]);
      await lock.load();
      await widget.idle;
      expect(lock.locked, isTrue);
      expect(snapshot(), _lockedSnapshot);
      expect(files(), [widgetSnapshotFile]);
      expect(host.drawn.last, _lockedSnapshot);
    },
  );

  test('a lock turned on while posters load never shows the titles', () async {
    final lock = lockWith();
    await lock.load();
    widget.followLock(lock);
    api.gate = Completer<void>();
    widget.share(api, _home, [_movie]);
    // The poster request follows real file I/O, which pumpEventQueue does
    // not wait for when the whole suite runs in parallel.
    for (var i = 0; i < 200 && api.images.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(api.images, ['m1']);

    await lock.enable(LockMethod.pin, '2468');
    api.gate!.complete();
    await widget.idle;
    expect(snapshot(), _lockedSnapshot);
    expect(files(), [widgetSnapshotFile]);
    expect(host.drawn, [_lockedSnapshot]);
  });

  test('signing out behind the lock forgets the titles', () async {
    await lockSetUpBefore();
    final store = _Store();
    final controller =
        AppController(
            api,
            store,
            preferences: ClientPreferences(MemoryPreferenceStore()),
          )
          ..loading = false
          ..account = _home
          ..accounts = [_home];
    addTearDown(controller.dispose);
    final lock = lockWith();
    widget
      ..follow(controller)
      ..followLock(lock);
    await lock.load();
    widget.share(api, _home, [_movie]);
    await widget.idle;
    expect(snapshot(), _lockedSnapshot);

    store
      ..all = []
      ..active = null;
    await controller.refreshAccounts();
    await widget.idle;
    expect(controller.account, isNull);
    expect(snapshot(), _lockedSnapshot);

    // Turning the lock off then shows the signed-out widget, not the
    // titles of the account that left.
    await lock.unlock('2468');
    await lock.disable();
    await widget.idle;
    expect(files(), isEmpty);
    expect(host.drawn.last, isNull);
    expect(host.drawn.where(showsTitles), isEmpty);
    expect(api.images, isEmpty);
  });
}
