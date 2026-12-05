import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/cloud_api.dart';
import 'package:maokai/cloud/cloud_controller.dart';
import 'package:maokai/cloud/remote.dart';
import 'package:maokai/cloud/remote_catalog.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/remote_catalog_view.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

void main() {
  late LibraryApi api;
  late RemoteCatalogHost host;
  late EmbyAccount? active;
  late bool locked;
  final opened = <(String, bool)>[];

  setUp(() {
    api = LibraryApi();
    addTearDown(api.close);
    active = libraryAccount;
    locked = false;
    opened.clear();
    host = RemoteCatalogHost(
      api: api,
      activeAccount: () => active,
      isLocked: () => locked,
      open: (account, item, {required play, required checkReady}) async {
        checkReady();
        expect(account, same(libraryAccount));
        opened.add((item.id, play));
      },
    );
  });

  Future<RemoteCatalogPage> list([
    Map<String, Object?> args = const {},
  ]) async => RemoteCatalogPage.fromJson(
    (await host.execute(RemoteCatalogCommand.catalogList, args))!,
  );

  test(
    'pages and searches the active TV library and lists series children',
    () async {
      api.onBrowse = (query) => EmbyPage([fakeMovie('m1', '暮色')], total: 3);
      final first = await list();
      expect(first.items.single.name, '暮色');
      expect(first.nextStart, 1);
      expect(api.browsed.single.query.includeTypes, [
        'Movie',
        'Series',
        'Video',
      ]);

      await list({'scope': first.scope, 'start': first.nextStart});
      expect(api.browsed.last.startIndex, 1);

      await list({'term': '  暮色  '});
      final search = api.browsed.last.query;
      expect(search.searchTerm, '暮色');
      expect(search.includeTypes, contains('Episode'));
      expect(search.sortBy, isEmpty);

      api.onBrowse = (_) => const EmbyPage([
        EmbyItem(id: 'season-1', name: '第一季', type: 'Season', seasonNumber: 1),
      ]);
      final seasons = await list({
        'scope': first.scope,
        'parentId': 'series-1',
        'parentType': 'Series',
      });
      expect(seasons.items.single.seasonNumber, 1);
      expect(api.browsed.last.query.parentId, 'series-1');
      expect(api.browsed.last.query.recursive, false);

      api.onBrowse = (_) => EmbyPage([fakeEpisode('episode-1', 1)]);
      final episodes = await list({
        'scope': first.scope,
        'parentId': seasons.items.single.id,
        'parentType': 'Season',
      });
      expect(episodes.items.single.episodeNumber, 1);
      expect(api.browsed.last.query.includeTypes, ['Episode']);
    },
  );

  test(
    'shares display metadata and opens or plays the selected title on TV',
    () async {
      api.details['m1'] = const EmbyItem(
        id: 'm1',
        name: '暮色',
        type: 'Movie',
        overview: '影片简介',
        path: '/private/filename.mp4',
        genres: ['剧情'],
        communityRating: 8.5,
      );
      final args = {'scope': (await list()).scope, 'itemId': 'm1'};
      final detail = (await host.execute(
        RemoteCatalogCommand.catalogDetail,
        args,
      ))!;
      expect(jsonEncode(detail), isNot(contains('/private/')));
      expect(jsonEncode(detail), isNot(contains(libraryAccount.token)));
      final item = readRemoteCatalogItem(detail['item']);
      expect(item.overview, '影片简介');
      expect(item.genres, ['剧情']);
      expect(item.communityRating, 8.5);

      await host.execute(RemoteCatalogCommand.catalogOpen, args);
      await host.execute(RemoteCatalogCommand.catalogPlay, args);
      expect(opened, [('m1', false), ('m1', true)]);

      api.details['m1'] = const EmbyItem(
        id: 'm1',
        name: '未播出',
        type: 'Episode',
        locationType: 'Virtual',
      );
      await expectLater(
        host.execute(RemoteCatalogCommand.catalogPlay, args),
        throwsA(isA<RemoteFailure>()),
      );
      expect(opened, hasLength(2));
    },
  );

  test(
    'rejects stale selections and a lock or account change during read',
    () async {
      final first = await list();
      final args = {'scope': first.scope, 'itemId': 'm1'};
      await expectLater(
        host.execute(RemoteCatalogCommand.catalogPlay, {
          ...args,
          'scope': 'old',
        }),
        throwsA(isA<RemoteFailure>()),
      );
      expect(opened, isEmpty);

      final beforeLock = list();
      locked = true;
      await expectLater(beforeLock, throwsA(isA<RemoteFailure>()));
      locked = false;

      final beforeSwitch = list();
      active = null;
      await expectLater(beforeSwitch, throwsA(isA<RemoteFailure>()));
    },
  );

  testWidgets('the phone waits for the TV library after reconnect', (
    tester,
  ) async {
    final app = AppController(
      EmbyApi(),
      EmbyStore(executor: NativeDatabase.memory()),
    );
    final cloud = _CatalogCloud(app);
    addTearDown(() {
      cloud.dispose();
      app.dispose();
    });
    cloud.setTv(ready: true);
    await tester.pumpWidget(
      MaterialApp(
        home: RemoteCatalogView(
          cloud: cloud,
          deviceId: 'tv',
          showControls: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暮色'), findsOneWidget);
    expect(cloud.requests, 1);

    cloud.setTv();
    await tester.pumpAndSettle();
    expect(find.text('电视已离线'), findsOneWidget);

    cloud.setTv(ready: false);
    await tester.pumpAndSettle();
    expect(find.text('等待电视媒体库'), findsOneWidget);
    expect(cloud.requests, 1);

    cloud.setTv(ready: true);
    await tester.pumpAndSettle();
    expect(find.text('暮色'), findsOneWidget);
    expect(cloud.requests, 2);
  });
}

class _CatalogCloud extends CloudController {
  _CatalogCloud(AppController app) : super(CloudApi('http://127.0.0.1:1'), app);

  int requests = 0;

  void setTv({bool? ready}) {
    peers = {
      if (ready != null)
        'tv': CloudDevice(
          id: 'tv',
          name: '电视',
          kind: 'tv',
          platform: 'android',
          state: RemoteState(
            catalogVersion: remoteCatalogVersion,
            catalogReady: ready,
          ),
        ),
    };
    notifyListeners();
  }

  @override
  Future<Map<String, Object?>> requestCatalog(
    String target,
    RemoteCatalogCommand command,
    Map<String, Object?> args,
  ) async {
    requests++;
    return {
      'scope': 'scope',
      'items': [
        {'Id': 'm1', 'Name': '暮色', 'Type': 'Movie'},
      ],
    };
  }
}
