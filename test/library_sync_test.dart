import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/cloud_api.dart';
import 'package:maokai/cloud/cloud_sync.dart';
import 'package:maokai/cloud/library_sync.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/favorites_view.dart';
import 'package:maokai/ui/media_detail.dart';
import 'package:maokai/ui/navigation.dart';
import 'package:maokai/ui/playlists_view.dart';
import 'package:material_ui/material_ui.dart';

import 'library_fakes.dart';

class _Cloud extends Fake implements CloudApi {
  CloudDoc? current;
  int conflicts = 0;
  bool offline = false;

  @override
  Future<CloudDoc> putDoc(
    String token,
    String key,
    int baseVersion,
    Object? data,
  ) async {
    if (offline) throw const CloudException('network', 'offline');
    if ((current?.version ?? 0) != baseVersion) {
      conflicts++;
      throw CloudConflict(current!);
    }
    return current = CloudDoc(key: key, version: baseVersion + 1, data: data);
  }
}

class _PagedApi extends LibraryApi {
  final edits = <bool>[];

  @override
  Future<void> setFavorite(
    EmbyAccount account,
    String itemId,
    bool favorite,
  ) async {
    edits.add(favorite);
  }

  @override
  Future<EmbyPage> browse(
    EmbyAccount account,
    EmbyQuery query, {
    int startIndex = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) async {
    browsed.add((query: query, startIndex: startIndex, limit: limit));
    final rows = onBrowse(query).items;
    return EmbyPage(rows.skip(startIndex).take(2).toList(), total: rows.length);
  }
}

void main() {
  final cipher = EmbyAccountCipher(List.filled(32, 7));
  tearDownAll(cipher.dispose);
  final account = libraryAccount.key;

  Future<int> sync(
    _Cloud api,
    LibraryActivity activity, {
    bool stale = false,
  }) => syncLibrary(
    api: api,
    token: 't',
    cipher: cipher,
    owner: 1,
    accounts: {account: activity},
    doc: stale ? null : api.current,
  );

  LibraryActivity device([MemoryPreferenceStore? store]) {
    final activity = LibraryActivity(
      store ?? MemoryPreferenceStore(),
      account,
      () => 1,
      () {},
    );
    addTearDown(activity.dispose);
    return activity;
  }

  test('concurrent changes merge after a conflict without leaking IDs or rewriting a clean document', () async {
    final api = _Cloud();
    final phone = device();
    final tv = device();
    await phone.edit(() async {}, itemId: 'private-title');
    await tv.edit(() async {}, itemId: 'second-title');
    await phone.edit(() async {});
    expect(await sync(api, phone), 1);
    expect(api.current!.key, libraryDocKey);
    expect(jsonEncode(api.current!.data), isNot(contains('private-title')));
    await expectLater(cipher.open(api.current), throwsA(isA<CloudException>()));
    expect(await sync(api, tv, stale: true), 2);
    expect(api.conflicts, 1);
    expect(tv.playlistsChanged.value, 1);
    expect(tv.favoritesChanged.value, 1);
    expect(await sync(api, phone), 2);
    expect(
      (await phone.favoriteTimes()).keys,
      unorderedEquals(['private-title', 'second-title']),
    );
    expect(await tv.favoriteTimes(), await phone.favoriteTimes());
    expect(await sync(api, tv), 2);
    expect(tv.playlistsChanged.value, 1);
    expect(tv.favoritesChanged.value, 1);
  });

  test('offline changes persist, failed edits are ignored and a stale ack cannot clear a newer edit', () async {
    final store = MemoryPreferenceStore();
    final phone = device(store);
    final api = _Cloud()..offline = true;
    await expectLater(
      phone.edit(() async => throw StateError('failed')),
      throwsStateError,
    );
    expect(store.values, isEmpty);
    await phone.edit(() async {});
    await phone.edit(() async {}, itemId: 'film');
    await expectLater(sync(api, phone), throwsA(isA<CloudException>()));
    final restarted = device(store);
    final previous = await restarted.snapshot(1);
    expect(previous.playlists, isNotNull);
    await restarted.edit(() async {});
    await restarted.edit(() async {}, itemId: 'film', favorite: false);
    await restarted.apply(1, previous);
    final pending = await restarted.snapshot(1);
    expect(pending.playlists, isNotNull);
    expect(pending.playlists, isNot(previous.playlists));
    expect(pending.favorites['film'], lessThan(0));
    api.offline = false;
    await sync(api, restarted);
    expect((await restarted.snapshot(1)).playlists, isNull);
    final other = device();
    await other.apply(1, previous);
    await sync(api, other);
    expect(await other.favoriteTimes(), pending.favorites);
    await other.edit(() async {}, itemId: 'film');
    expect(
      (await other.favoriteTimes())['film'],
      greaterThan(pending.favorites['film']!.abs()),
    );
  });

  test('edits stay with their original Maokai and Emby owners', () async {
    final store = MemoryPreferenceStore();
    int? owner;
    final activity = LibraryActivity(store, account, () => owner, () {});
    addTearDown(activity.dispose);
    await activity.edit(() async {}, itemId: 'local');
    owner = 1;
    expect((await activity.snapshot(1)).favorites.keys, ['local']);
    final request = Completer<void>();
    final pending = activity.edit(() => request.future, itemId: 'first');
    owner = 2;
    request.complete();
    await pending;
    expect((await activity.snapshot(2)).favorites, isEmpty);
    expect(await activity.favoriteTimes(), isEmpty);
    owner = 1;
    expect((await activity.favoriteTimes()).keys, ['local', 'first']);
    final other = LibraryActivity(store, 'other', () => owner, () {});
    addTearDown(other.dispose);
    expect((await other.snapshot(1)).favorites, isEmpty);
  });

  test('favorite order uses action times, server dates, then library dates and stable ties', () {
    final a = EmbyItem.fromJson({
      'Id': 'a',
      'Type': 'Movie',
      'DateCreated': '2024-02-01',
    });
    final b = EmbyItem.fromJson({
      'Id': 'b',
      'Type': 'Movie',
      'DateCreated': '2021-01-01',
      'UserData': {'DateFavorited': '2025-01-01'},
    });
    final c = fakeMovie('c', '同名');
    final d = fakeMovie('d', '同名');
    final times = {'a': DateTime.utc(2026).millisecondsSinceEpoch};
    expect(itemIds(orderFavorites([d, b, a, c, a], times)), [
      'a',
      'b',
      'c',
      'd',
    ]);
    expect(itemIds(orderFavorites([d, b, a, c, a], {})), ['b', 'a', 'c', 'd']);
    expect(itemIds(orderFavorites([d, b, a, c, a], times, descending: false)), [
      'b',
      'a',
      'c',
      'd',
    ]);
    expect(
      itemIds(uniqueFavorites([fakeEpisode('e1', 1), fakeEpisode('e2', 2)])),
      ['e1', 'e2'],
    );
  });

  testWidgets(
    'a successful favorite, removal and re-add persist through the detail button',
    (tester) async {
      sizeView(tester, television: true);
      final film = fakeMovie('m1', '沙丘');
      final api = _PagedApi()..details[film.id] = film;
      final controller = libraryController(api);
      final activity = controller.activityFor(account);
      await pumpLibraryApp(
        tester,
        controller,
        MediaDetailPage(
          controller: controller,
          account: libraryAccount,
          item: film,
          television: true,
          onChanged: () {},
        ),
        television: true,
      );
      Future<int> press(String label) async {
        final button = find.widgetWithText(OutlinedButton, label);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        return (await activity.favoriteTimes())[film.id]!;
      }

      final first = await press('收藏');
      expect(first, greaterThan(0));
      expect(await press('已收藏'), lessThan(-first));
      expect(await press('收藏'), greaterThan(first));
      expect(api.edits, [true, false, true]);
      expect(await activity.favoriteTimes(), hasLength(1));
    },
  );

  testWidgets(
    'favorites merge copies across pages and move a new favorite ahead of older rows',
    (tester) async {
      sizeView(tester);
      final api = _PagedApi()
        ..onBrowse = (_) => EmbyPage([
          const EmbyItem(
            id: 'old',
            name: '原版',
            type: 'Movie',
            providerIds: {'tmdb': '1'},
          ),
          fakeMovie('b', '影片乙'),
          fakeMovie('b', '影片乙'),
          const EmbyItem(
            id: 'new',
            name: '新版',
            type: 'Movie',
            providerIds: {'tmdb': '1'},
          ),
        ]);
      final controller = libraryController(api)..cloudUserId = 1;
      final scope = BrowseScope(
        controller: controller,
        account: libraryAccount,
        television: false,
      );
      await scope.activity.apply(
        1,
        const LibraryState(favorites: {'old': 1, 'b': 2, 'new': 3}),
      );
      await pumpLibraryApp(
        tester,
        controller,
        Scaffold(body: FavoritesView(scope: scope, revision: 0)),
      );
      expect(api.browsed.map((c) => c.startIndex), [0, 2]);
      expect(api.browsed.first.query.descending, isTrue);
      expect(find.text('加入时间'), findsOneWidget);
      expect(find.textContaining('共 2 '), findsOneWidget);
      expect(find.text('原版'), findsNothing);
      expect(find.text('影片乙'), findsOneWidget);
      expect(
        tester.getCenter(find.text('新版')).dx,
        lessThan(tester.getCenter(find.text('影片乙')).dx),
      );
      await scope.activity.apply(1, const LibraryState(favorites: {'b': 4}));
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(find.text('新版')).dx,
        greaterThan(tester.getCenter(find.text('影片乙')).dx),
      );
    },
  );

  testWidgets(
    'another device creates, appends and removes on open playlist pages',
    (tester) async {
      final cloud = _Cloud();
      final source = device();
      sizeView(tester);
      final api = LibraryApi();
      final controller = libraryController(api)..cloudUserId = 1;
      final scope = BrowseScope(
        controller: controller,
        account: libraryAccount,
        television: false,
      );
      Future<void> change(void Function() mutation) async {
        await source.edit(() async => mutation());
        await sync(cloud, source);
        await sync(cloud, scope.activity);
        await tester.pumpAndSettle();
      }

      await pumpLibraryApp(tester, controller, PlaylistsPage(scope: scope));
      expect(find.text('还没有播放列表'), findsOneWidget);
      await change(() => api.lists = [fakePlaylist('list', '周末')]);
      await tester.tap(find.text('周末'));
      await tester.pumpAndSettle();
      expect(find.text('这个播放列表是空的'), findsOneWidget);
      await change(
        () => api.entries['list'] = [
          EmbyPlaylistEntry(item: fakeMovie('m', '沙丘'), entryId: 'entry'),
        ],
      );
      expect(find.text('沙丘'), findsOneWidget);
      await change(() => api.entries['list'] = []);
      expect(find.text('沙丘'), findsNothing);
      expect(find.text('这个播放列表是空的'), findsOneWidget);
    },
  );

  testWidgets(
    'a personal favorite ignores shared Emby state and reacts to owner changes',
    (tester) async {
      sizeView(tester, television: true);
      const film = EmbyItem(
        id: 'shared',
        name: '共享影片',
        type: 'Movie',
        userData: EmbyUserData(isFavorite: true),
      );
      final api = _PagedApi()..details[film.id] = film;
      final controller = libraryController(api)..cloudUserId = 11;
      final activity = controller.activityFor(account);
      await pumpLibraryApp(
        tester,
        controller,
        MediaDetailPage(
          controller: controller,
          account: libraryAccount,
          item: film,
          television: true,
          onChanged: () {},
        ),
        television: true,
      );
      Finder button(String label) => find.widgetWithText(OutlinedButton, label);
      await tester.ensureVisible(button('收藏'));
      await tester.pumpAndSettle();
      await tester.tap(button('收藏'));
      await tester.pumpAndSettle();
      expect(button('已收藏'), findsOneWidget);
      expect((await activity.favoriteTimes())[film.id], greaterThan(0));
      controller.cloudUserId = 12;
      await tester.pumpAndSettle();
      expect(button('收藏'), findsOneWidget);
      expect(await activity.favoriteTimes(), isEmpty);
      controller.cloudUserId = 11;
      await tester.pumpAndSettle();
      expect(button('已收藏'), findsOneWidget);
      await tester.tap(button('已收藏'));
      await tester.pumpAndSettle();
      expect(button('收藏'), findsOneWidget);
      expect((await activity.favoriteTimes())[film.id], lessThan(0));
      expect(api.edits, isEmpty);
    },
  );

  test('sharing an Emby login does not claim a guest journal or sync its playlists', () async {
    final api = _Cloud();
    int? owner;
    final activity = LibraryActivity(
      MemoryPreferenceStore(),
      account,
      () => owner,
      () {},
    );
    addTearDown(activity.dispose);
    await activity.edit(() async {}, itemId: 'guest');
    owner = 7;
    await activity.edit(() async {});
    await activity.saveFavorites(7, [fakeMovie('mine', '电影')]);
    await syncLibrary(
      api: api,
      token: 't',
      cipher: cipher,
      owner: 7,
      accounts: {account: activity},
      ownedAccounts: {},
      doc: null,
    );
    final cloud = LibraryState.decode(
      (await cipher.openLibrary(api.current))[account],
    );
    expect(cloud.favorites.keys, ['mine']);
    expect(cloud.playlists, isNull);
    expect((await activity.snapshot(1)).favorites.keys, ['guest']);
  });
}
