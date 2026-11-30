import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/home_widget/continue_watching.dart';
import 'package:maokai/security/app_lock.dart';
import 'package:maokai/security/lock_credential.dart';
import 'package:maokai/ui/app.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/media_detail.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

EmbyAccount _account(String server) => EmbyAccount(
  serverId: server,
  userId: 'user',
  serverName: server == 'home' ? '家庭影院' : '朋友的服务器',
  userName: 'user',
  token: 'token-$server',
  deviceId: 'device',
  route: EmbyRoute(baseUri: Uri.parse('https://$server.example.com/emby/')),
);

final home = _account('home');
final friend = _account('friend');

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
  primaryImageTag: 'still-tag',
  seriesPrimaryImageTag: 'series-tag',
  userData: EmbyUserData(positionTicks: 24000000000),
);

class _Api extends EmbyApi {
  _Api() : super(diagnostics: DiagnosticLog());

  final images = <({EmbyAccount account, String id})>[];
  final details = <({EmbyAccount account, String id})>[];
  final failingImages = <String>{};
  List<EmbyItem> resumeItems = const [];

  @override
  Future<void> close() async {}

  @override
  Future<void> logout(EmbyAccount account) async {}

  @override
  Future<List<EmbyItem>> resume(
    EmbyAccount account, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => resumeItems;

  @override
  Future<List<EmbyItem>> latest(
    EmbyAccount account, {
    String? parentId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<List<EmbyItem>> nextUp(
    EmbyAccount account, {
    String? seriesId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<List<EmbyItem>> views(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<EmbyPage> browse(
    EmbyAccount account,
    EmbyQuery query, {
    int startIndex = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) async => const EmbyPage([], total: 0);

  @override
  Future<EmbyItem> detail(
    EmbyAccount account,
    String itemId, {
    CancelToken? cancelToken,
  }) async {
    details.add((account: account, id: itemId));
    return EmbyItem(id: itemId, name: '详情 $itemId', type: 'Movie');
  }

  @override
  Future<List<EmbyItem>> similar(
    EmbyAccount account,
    String itemId, {
    int limit = 16,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<Uint8List?> image(
    EmbyAccount account,
    EmbyItem item, {
    String type = 'Primary',
    int width = 320,
    CancelToken? cancelToken,
  }) async {
    images.add((account: account, id: item.id));
    if (failingImages.contains(item.id)) {
      throw const EmbyException(EmbyErrorKind.timeout, '响应超时');
    }
    return Uint8List.fromList(utf8.encode('jpeg ${item.id} $width'));
  }
}

class _Store extends Fake implements EmbyStore {
  _Store(this.all);

  final List<EmbyAccount> all;
  EmbyAccount? active;

  @override
  Future<List<EmbyAccount>> accounts() async => all;

  @override
  Future<void> setActive(EmbyAccount account) async => active = account;

  @override
  Future<EmbyAccount?> activeAccount() async => active;

  @override
  Future<void> removeAccount(EmbyAccount account) async {
    all.remove(account);
    if (active == account) active = null;
  }

  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => const [];

  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> close() async {}
}

class _Host implements HomeWidgetHost {
  _Host(this.path);

  final String path;
  int refreshes = 0;
  Map<Object?, Object?>? launch;
  VoidCallback? listener;

  @override
  Future<String> directory() async => path;

  @override
  Future<void> refresh() async => refreshes++;

  @override
  Future<Map<Object?, Object?>?> takeLaunch() async {
    final value = launch;
    launch = null;
    return value;
  }

  @override
  set onLaunch(VoidCallback? callback) => listener = callback;
}

void main() {
  test('the snapshot lists up to three titles with labels and progress', () {
    final snapshot = continueWatchingSnapshot(
      home,
      [
        _movie,
        _episode,
        const EmbyItem(id: 'v1', name: '家庭录像', type: 'Video'),
        const EmbyItem(id: 'm4', name: '第四部', type: 'Movie'),
      ],
      posters: const {'m1': 'poster-a.jpg'},
    );
    expect(jsonDecode(jsonEncode(snapshot)), {
      'version': 1,
      'accountKey': home.key,
      'serverName': '家庭影院',
      'items': [
        {
          'id': 'm1',
          'type': 'Movie',
          'title': '盗梦空间',
          'subtitle': '剩余 1 小时',
          'progress': 0.5,
          'poster': 'poster-a.jpg',
        },
        {
          'id': 'e3',
          'type': 'Episode',
          'title': '黑镜',
          'subtitle': 'S1E3 · 剩余 20 分钟',
          'progress': 0.667,
        },
        {'id': 'v1', 'type': 'Video', 'title': '家庭录像', 'progress': 0.0},
      ],
    });
    expect(widgetPosterItem(_episode).id, 's1');
    expect(widgetPosterItem(_movie), same(_movie));
    expect(
      WidgetLink.fromMap({'accountKey': home.key, 'itemId': 'e3'})?.itemId,
      'e3',
    );
    expect(WidgetLink.fromMap({'itemId': 'e3'}), isNull);
  });

  group('snapshot files', () {
    late Directory directory;
    late _Host host;
    late _Api api;
    late ContinueWatchingWidget widget;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('maokai-widget');
      host = _Host(p.join(directory.path, 'continue_watching'));
      api = _Api();
      widget = ContinueWatchingWidget(host: host, supported: true);
    });

    tearDown(() => directory.delete(recursive: true));

    List<String> files() =>
        Directory(host.path)
            .listSync()
            .map((entry) => p.basename(entry.path))
            .toList()
          ..sort();

    Map<String, dynamic> snapshot() => jsonDecode(
      File(p.join(host.path, widgetSnapshotFile)).readAsStringSync(),
    ) as Map<String, dynamic>;

    test('writes posters and the snapshot, then redraws once', () async {
      expect(widget.share(api, home, [_movie, _episode]), [_movie, _episode]);
      await widget.idle;
      expect(host.refreshes, 1);
      // An episode shows its series poster.
      expect(api.images.map((image) => image.id), ['m1', 's1']);
      final items = snapshot()['items'] as List;
      final posters = [for (final item in items) item['poster'] as String];
      expect(files(), [...posters..sort(), widgetSnapshotFile]);
      expect(
        File(p.join(host.path, items.first['poster'] as String))
            .readAsStringSync(),
        'jpeg m1 $widgetPosterWidth',
      );

      // Nothing changed: no download and no redraw.
      await widget.publish(api, home, [_movie, _episode]);
      expect(api.images, hasLength(2));
      expect(host.refreshes, 1);

      // Titles that left the row take their posters with them; a poster
      // that fails to load leaves the title without one.
      const next = EmbyItem(
        id: 'm2',
        name: '星际穿越',
        type: 'Movie',
        primaryImageTag: 'm2-tag',
      );
      api.failingImages.add('m2');
      await widget.publish(api, home, [next]);
      expect(host.refreshes, 2);
      expect(files(), [widgetSnapshotFile]);
      expect((snapshot()['items'] as List).single, {
        'id': 'm2',
        'type': 'Movie',
        'title': '星际穿越',
        'progress': 0.0,
      });

      await widget.clear();
      expect(files(), isEmpty);
      expect(host.refreshes, 3);
    });

    test('an unsupported device writes nothing', () async {
      final tv = ContinueWatchingWidget(host: host, supported: false);
      tv.share(api, home, [_movie]);
      await tv.idle;
      expect(Directory(host.path).existsSync(), isFalse);
      expect(host.refreshes, 0);
    });

    test('signing out of every account empties the widget', () async {
      final store = _Store([home])..active = home;
      final controller = AppController(
        api,
        store,
        preferences: ClientPreferences(MemoryPreferenceStore()),
      );
      addTearDown(controller.dispose);
      widget.follow(controller);
      await widget.publish(api, home, [_movie]);
      // Reading playback settings fails without the plugin, after the
      // accounts were read.
      await controller.load();
      await widget.idle;
      expect(controller.account, home);
      expect(File(p.join(host.path, widgetSnapshotFile)).existsSync(), isTrue);

      await controller.signOut(home);
      await widget.idle;
      expect(controller.account, isNull);
      expect(files(), isEmpty);
    });
  });

  group('widget taps', () {
    late _Api api;
    late _Store store;
    late AppController controller;

    setUp(() {
      api = _Api();
      store = _Store([home, friend]);
      controller =
          AppController(
              api,
              store,
              preferences: ClientPreferences(MemoryPreferenceStore()),
            )
            ..loading = false
            ..account = home
            ..accounts = [home, friend];
    });

    tearDown(HomeWidgetLinks.instance.take);

    Future<void> pumpApp(WidgetTester tester, {AppLockController? lock}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appControllerProvider.overrideWithValue(controller),
            if (lock != null) appLockProvider.overrideWithValue(lock),
          ],
          child: const MaokaiApp(television: false),
        ),
      );
      await tester.pumpAndSettle();
    }

    MediaDetailPage? detailPage(WidgetTester tester) {
      final pages = find.byType(MediaDetailPage);
      return pages.evaluate().isEmpty
          ? null
          : tester.widget<MediaDetailPage>(pages.last);
    }

    testWidgets('a title of the current account opens its detail page', (
      tester,
    ) async {
      final host = _Host('unused')
        ..launch = {
          'accountKey': home.key,
          'itemId': 'm1',
          'type': 'Movie',
          'title': '盗梦空间',
        };
      final links = HomeWidgetLinks()..listen(host);
      await tester.pump();
      expect(links.pending?.itemId, 'm1');

      await pumpApp(tester);
      HomeWidgetLinks.instance.deliver(links.pending!);
      await tester.pumpAndSettle();
      expect(detailPage(tester)?.item.id, 'm1');
      expect(detailPage(tester)?.account.key, home.key);
      expect(api.details.last, (account: home, id: 'm1'));
      expect(HomeWidgetLinks.instance.pending, isNull);

      // A later tap replaces the page instead of stacking another one.
      host.launch = {'accountKey': home.key, 'itemId': 'e3', 'type': 'Episode'};
      host.listener!();
      await tester.pumpAndSettle();
      HomeWidgetLinks.instance.deliver(links.pending!);
      await tester.pumpAndSettle();
      expect(find.byType(MediaDetailPage), findsOneWidget);
      expect(detailPage(tester)?.item.id, 'e3');
    });

    testWidgets('a title of another account switches to it first', (
      tester,
    ) async {
      await pumpApp(tester);
      HomeWidgetLinks.instance.deliver(
        WidgetLink(accountKey: friend.key, itemId: 'f7', type: 'Movie'),
      );
      await tester.pumpAndSettle();
      expect(store.active, friend);
      expect(controller.account, friend);
      expect(detailPage(tester)?.item.id, 'f7');
      expect(api.details.last, (account: friend, id: 'f7'));
    });

    testWidgets('a title of a removed account is ignored', (tester) async {
      await pumpApp(tester);
      HomeWidgetLinks.instance.deliver(
        const WidgetLink(accountKey: 'gone', itemId: 'x1'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MediaDetailPage), findsNothing);
      expect(controller.account, home);
      expect(HomeWidgetLinks.instance.pending, isNull);
    });

    testWidgets('the lock covers the app and the title opened behind it', (
      tester,
    ) async {
      final secrets = MemoryPreferenceStore();
      final settings = MemoryPreferenceStore();
      AppLockController lockWith() => AppLockController(
        settingsStore: settings,
        secretStore: secrets,
        derive: deriveInline,
        iterations: 64,
        leaveApp: () async {},
      );
      final setup = lockWith();
      await setup.load();
      await setup.enable(LockMethod.pin, '2468');
      setup.dispose();
      final lock = lockWith();
      addTearDown(lock.dispose);
      await lock.load();

      await pumpApp(tester, lock: lock);
      expect(find.text('Maokai 已锁定'), findsOneWidget);
      HomeWidgetLinks.instance.deliver(
        WidgetLink(accountKey: home.key, itemId: 'm1', type: 'Movie'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Maokai 已锁定'), findsOneWidget);

      for (final digit in '2468'.split('')) {
        await tester.tap(find.byKey(ValueKey('lock-key-$digit')));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text('Maokai 已锁定'), findsNothing);
      expect(detailPage(tester)?.item.id, 'm1');
    });
  });
}
