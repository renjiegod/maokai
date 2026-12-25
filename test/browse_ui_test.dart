import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/library_sync.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/favorites_view.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:maokai/ui/navigation.dart';
import 'package:maokai/ui/search_view.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

EmbyAccount _account(String server, {String user = 'user'}) => EmbyAccount(
  serverId: server,
  userId: user,
  serverName: server == 'home' ? '家庭影院' : '朋友的服务器',
  userName: user,
  token: 'token-$server',
  deviceId: 'device',
  route: EmbyRoute(baseUri: Uri.parse('https://$server.example.com/emby/')),
);

final home = _account('home');
final friend = _account('friend');

EmbyItem _movie(
  String id,
  String name, {
  int? year,
  Map<String, String> providers = const {},
  int position = 0,
}) => EmbyItem(
  id: id,
  name: name,
  type: 'Movie',
  productionYear: year,
  runtimeTicks: 72000000000,
  providerIds: providers,
  userData: EmbyUserData(positionTicks: position),
);

class _Api extends EmbyApi {
  _Api() : super(diagnostics: DiagnosticLog());

  final browsed = <({EmbyAccount account, EmbyQuery query, int limit})>[];
  final resumeCalls = <int>[];
  Object? resumeError;
  List<EmbyItem> resumeItems = const [];
  List<EmbyItem> latestItems = const [];
  List<EmbyItem> nextUpItems = const [];
  List<EmbyItem> libraries = const [];
  final latestByLibrary = <String?, List<EmbyItem>>{};
  EmbyPage Function(EmbyAccount account, EmbyQuery query)? onBrowse;
  List<EmbyItem> peopleResults = const [];
  final hidden = <String>[];
  final peopleAccounts = <String>[];
  final detailAccounts = <String>[];
  final embyEdits = <String>[];

  @override
  Future<void> setFavorite(
    EmbyAccount account,
    String itemId,
    bool favorite,
  ) async {
    embyEdits.add(itemId);
  }

  @override
  Future<List<EmbyItem>> resume(
    EmbyAccount account, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    resumeCalls.add(resumeCalls.length);
    if (resumeError case final Object error) throw error;
    return resumeItems;
  }

  @override
  Future<List<EmbyItem>> latest(
    EmbyAccount account, {
    String? parentId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => latestByLibrary[parentId] ?? latestItems;

  @override
  Future<List<EmbyItem>> nextUp(
    EmbyAccount account, {
    String? seriesId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => nextUpItems;

  @override
  Future<List<EmbyItem>> views(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) async => libraries;

  @override
  Future<EmbyPage> browse(
    EmbyAccount account,
    EmbyQuery query, {
    int startIndex = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) async {
    browsed.add((account: account, query: query, limit: limit));
    return onBrowse?.call(account, query) ?? const EmbyPage([], total: 0);
  }

  @override
  Future<List<EmbyItem>> people(
    EmbyAccount account, {
    String? searchTerm,
    String? parentId,
    List<String> personTypes = const [],
    bool favoritesOnly = false,
    int startIndex = 0,
    int limit = 24,
    CancelToken? cancelToken,
  }) async {
    peopleAccounts.add(account.key);
    return peopleResults;
  }

  @override
  Future<List<EmbyItem>> genres(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) async => const [
    EmbyItem(id: 'g-scifi', name: '科幻', type: 'Genre'),
    EmbyItem(id: 'g-drama', name: '剧情', type: 'Genre'),
  ];

  @override
  Future<List<int>> years(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) async => const [2024, 2023];

  @override
  Future<void> hideFromResume(EmbyAccount account, String itemId) async =>
      hidden.add(itemId);

  @override
  Future<EmbyItem> detail(
    EmbyAccount account,
    String itemId, {
    CancelToken? cancelToken,
  }) async {
    detailAccounts.add(account.key);
    return itemId.startsWith('p')
        ? EmbyItem(id: itemId, name: '诺兰', type: 'Person')
        : _movie(itemId, '沙丘', year: 2021);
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
  }) async => null;
}

class _Store extends Fake implements EmbyStore {
  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => const [];

  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> close() async {}
}

AppController _controller(
  _Api api, {
  List<EmbyAccount>? accounts,
  ClientPreferences? preferences,
}) {
  final controller =
      AppController(
          api,
          _Store(),
          preferences:
              preferences ?? ClientPreferences(MemoryPreferenceStore()),
        )
        ..loading = false
        ..account = home
        ..accounts = accounts ?? [home];
  return controller;
}

void _desktop(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1280, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> _pumpApp(WidgetTester tester, AppController controller) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appControllerProvider.overrideWithValue(controller)],
      child: const MaokaiApp(television: false),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpPage(
  WidgetTester tester,
  AppController controller,
  Widget Function(BrowseScope scope) page,
) async {
  final scope = BrowseScope(
    controller: controller,
    account: home,
    television: false,
  );
  await tester.pumpWidget(MaterialApp(home: page(scope)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a failing home row shows its own retry while others load', (
    tester,
  ) async {
    _desktop(tester);
    final api = _Api()
      ..resumeError = const EmbyException(EmbyErrorKind.timeout, '响应超时')
      ..latestItems = [_movie('m1', '沙丘'), _movie('m2', '星际穿越')]
      ..nextUpItems = const [
        EmbyItem(
          id: 'e3',
          name: '第三集',
          type: 'Episode',
          seriesName: '黑镜',
          seasonNumber: 1,
          episodeNumber: 3,
        ),
      ];
    final controller = _controller(api);
    addTearDown(controller.dispose);
    await _pumpApp(tester, controller);

    expect(find.text('继续观看 载入失败'), findsOneWidget);
    expect(find.text('接着看'), findsOneWidget);
    // The full-width hero puts the next shelf below the initial viewport.
    await tester.drag(
      find.byKey(const PageStorageKey('home-scroll')),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(find.text('最近添加'), findsOneWidget);
    expect(find.text('星际穿越'), findsWidgets);

    api
      ..resumeError = null
      ..resumeItems = [_movie('m9', '盗梦空间', position: 36000000000)];
    final retry = find.descendant(
      of: find
          .ancestor(
            of: find.text('继续观看 载入失败'),
            matching: find.byType(Container),
          )
          .first,
      matching: find.text('重试'),
    );
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('继续观看 载入失败'), findsNothing);
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.text('剩余 1 小时'), findsOneWidget);
  });

  testWidgets('continue watching can drop a title through its menu', (
    tester,
  ) async {
    _desktop(tester);
    final api = _Api()
      ..resumeItems = [_movie('m9', '盗梦空间', position: 36000000000)];
    final controller = _controller(api);
    addTearDown(controller.dispose);
    await _pumpApp(tester, controller);

    final card = find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == '盗梦空间',
    );
    await tester.longPress(card.last);
    await tester.pumpAndSettle();
    api.resumeItems = const [];
    await tester.tap(find.text('从继续观看中移除'));
    await tester.pumpAndSettle();
    expect(api.hidden, ['m9']);
    expect(find.text('已从继续观看中移除'), findsOneWidget);
  });

  testWidgets('servers with several libraries get one newest row each', (
    tester,
  ) async {
    _desktop(tester);
    final api = _Api()
      ..libraries = const [
        EmbyItem(
          id: 'lib-movies',
          name: '电影',
          type: 'CollectionFolder',
          collectionType: 'movies',
        ),
        EmbyItem(
          id: 'lib-shows',
          name: '电视剧',
          type: 'CollectionFolder',
          collectionType: 'tvshows',
        ),
        EmbyItem(
          id: 'lib-music',
          name: '音乐',
          type: 'CollectionFolder',
          collectionType: 'music',
        ),
      ]
      ..latestByLibrary.addAll({
        'lib-movies': [_movie('m1', '沙丘')],
        'lib-shows': const [EmbyItem(id: 's1', name: '黑镜', type: 'Series')],
      });
    final controller = _controller(api);
    addTearDown(controller.dispose);
    await _pumpApp(tester, controller);

    tester.view.physicalSize = const Size(1280, 2600);
    await tester.pumpAndSettle();
    expect(find.text('最近添加'), findsNWidgets(2));
    expect(find.text('黑镜'), findsWidgets);
    expect(find.text('音乐'), findsOneWidget); // only in the library strip
  });

  testWidgets('library sort is remembered and tabs change the query', (
    tester,
  ) async {
    _desktop(tester);
    final api = _Api()
      ..onBrowse = (_, query) => EmbyPage([_movie('m1', '沙丘')], total: 1);
    final preferences = ClientPreferences(MemoryPreferenceStore());
    final controller = _controller(api, preferences: preferences);
    addTearDown(controller.dispose);
    const library = EmbyItem(
      id: 'lib-movies',
      name: '电影',
      type: 'CollectionFolder',
      collectionType: 'movies',
    );
    await _pumpPage(
      tester,
      controller,
      (scope) => LibraryPage(scope: scope, library: library),
    );

    expect(api.browsed.last.query.includeTypes, ['Movie']);
    expect(api.browsed.last.query.sortBy, ['SortName']);
    expect(find.text('共 1 部'), findsOneWidget);

    await tester.tap(find.text('名称'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入时间'));
    await tester.pumpAndSettle();
    expect(api.browsed.last.query.sortBy, ['DateCreated', 'SortName']);
    expect(api.browsed.last.query.descending, isTrue);
    final saved = await preferences.libraryView(home, 'lib-movies');
    expect(saved?.sortBy, 'DateCreated,SortName');
    expect(saved?.descending, isTrue);

    await tester.tap(find.text('合集'));
    await tester.pumpAndSettle();
    expect(api.browsed.last.query.includeTypes, ['BoxSet']);
    expect(api.browsed.last.query.sortBy, ['DateCreated', 'SortName']);

    await tester.tap(find.text('继续播放'));
    await tester.pumpAndSettle();
    expect(api.browsed.last.query.filters, {'IsResumable'});
    expect(
      (await preferences.libraryView(home, 'lib-movies'))?.tab,
      'resumable',
    );
  });

  testWidgets('refreshing a library keeps its sort and filters', (
    tester,
  ) async {
    _desktop(tester);
    final api = _Api()
      ..onBrowse = (_, query) => EmbyPage([_movie('m1', '沙丘')], total: 1);
    final controller = _controller(api);
    addTearDown(controller.dispose);
    const library = EmbyItem(
      id: 'lib-movies',
      name: '电影',
      type: 'CollectionFolder',
      collectionType: 'movies',
    );
    await _pumpPage(
      tester,
      controller,
      (scope) => LibraryPage(scope: scope, library: library),
    );
    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('未看'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(api.browsed.last.query.filters, {'IsUnplayed'});

    final calls = api.browsed.length;
    await tester.tap(find.byTooltip('刷新媒体库'));
    await tester.pumpAndSettle();
    expect(api.browsed.length, greaterThan(calls));
    expect(api.browsed.last.query.filters, {'IsUnplayed'});
    expect(find.text('筛选 · 1'), findsOneWidget);
  });

  testWidgets('filters stay a draft until confirmed', (tester) async {
    _desktop(tester);
    final api = _Api()
      ..onBrowse = (_, query) => EmbyPage([_movie('m1', '沙丘')], total: 1);
    final controller = _controller(api);
    addTearDown(controller.dispose);
    await _pumpPage(
      tester,
      controller,
      (scope) => ItemBrowserPage(
        scope: scope,
        title: '科幻',
        query: const EmbyQuery(genreIds: ['g-scifi']),
      ),
    );
    final before = api.browsed.length;
    expect(find.text('筛选 · 1'), findsOneWidget);

    await tester.tap(find.text('筛选 · 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('未看'));
    await tester.tap(find.text('4K'));
    await tester.tap(find.text('2023'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(api.browsed, hasLength(before));

    await tester.tap(find.text('筛选 · 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('未看'));
    await tester.tap(find.text('8 分以上'));
    await tester.tap(find.text('2024'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    final query = api.browsed.last.query;
    expect(query.filters, {'IsUnplayed'});
    expect(query.minRating, 8);
    expect(query.years, [2024]);
    expect(query.genreIds, ['g-scifi']);
    expect(find.text('筛选 · 4'), findsOneWidget);
  });

  testWidgets('search groups results, keeps history and opens people', (
    tester,
  ) async {
    _desktop(tester);
    final api = _Api()
      ..peopleResults = const [EmbyItem(id: 'p1', name: '诺兰', type: 'Person')]
      ..onBrowse = (_, query) {
        if (query.searchTerm == null) return const EmbyPage([], total: 0);
        return switch (query.includeTypes.single) {
          'Movie' => EmbyPage([_movie('m2', '星际穿越')], total: 1),
          'Series' => const EmbyPage([], total: 0),
          _ => const EmbyPage([], total: 0),
        };
      };
    final controller = _controller(api);
    addTearDown(controller.dispose);
    await _pumpApp(tester, controller);
    await tester.tap(find.text('搜索').first);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '星际');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('电影'), findsWidgets);
    expect(find.text('共 1 条'), findsOneWidget);
    expect(find.text('星际穿越'), findsOneWidget);
    expect(find.text('诺兰'), findsOneWidget);
    final searched = api.browsed.where((call) => call.query.searchTerm != null);
    expect(searched.map((call) => call.query.includeTypes.single).toSet(), {
      'Movie',
      'Series',
      'BoxSet',
      'Episode',
    });
    expect(await controller.preferences.searchHistory(home), ['星际']);

    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(find.text('搜索历史'), findsOneWidget);
    expect(find.widgetWithText(InputChip, '星际'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, '演员'));
    await tester.tap(find.widgetWithText(InputChip, '星际'));
    await tester.pumpAndSettle();
    expect(find.text('诺兰'), findsOneWidget);
    await tester.tap(find.text('诺兰'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '诺兰'), findsOneWidget);
  });

  test('copies of a title merge by provider ID, then by name and year', () {
    final merged = mergeAcrossServers([
      (
        account: home,
        items: [
          _movie('a1', '沙丘', year: 2021, providers: {'tmdb': '438631'}),
          _movie('a2', 'Heat', year: 1995),
          _movie('a3', '无年份'),
        ],
      ),
      (
        account: friend,
        items: [
          _movie('b1', 'Dune', year: 2021, providers: {'tmdb': '438631'}),
          _movie('b2', 'heat', year: 1995),
          _movie('b3', '无年份'),
        ],
      ),
    ]);
    expect(merged, hasLength(4));
    expect(merged[0].copies.map((copy) => copy.item.id), ['a1', 'b1']);
    expect(merged[1].copies.map((copy) => copy.item.id), ['a2', 'b2']);
    expect(merged.where((entry) => entry.copies.length == 1), hasLength(2));
    expect(
      aggregateKey(
        const EmbyItem(
          id: 'e',
          name: 'Pilot',
          type: 'Episode',
          seriesName: 'The Wire',
          seasonNumber: 1,
          episodeNumber: 1,
        ),
      ),
      'episode:thewire:1:1',
    );
  });

  testWidgets('search across servers merges copies and opens the chosen one', (
    tester,
  ) async {
    _desktop(tester);
    final api = _Api()
      ..onBrowse = (account, query) {
        if (query.searchTerm == null) return const EmbyPage([], total: 0);
        return EmbyPage([
          _movie(
            '${account.serverId}-dune',
            account == home ? '沙丘' : 'Dune',
            year: 2021,
            providers: const {'tmdb': '438631'},
          ),
        ], total: 1);
      };
    final controller = _controller(api, accounts: [home, friend]);
    addTearDown(controller.dispose);
    await _pumpApp(tester, controller);
    await tester.tap(find.text('搜索').first);
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '全部 Emby 账号'))
          .selected,
      isTrue,
    );
    expect(find.text('参与搜索的账号'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '沙丘');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    final accounts = api.browsed
        .where((call) => call.query.searchTerm == '沙丘')
        .map((call) => call.account.serverId)
        .toSet();
    expect(accounts, {'home', 'friend'});
    expect(find.text('2 个服务器'), findsOneWidget);
    expect(find.text('家庭影院 · 1 条'), findsOneWidget);

    await tester.tap(
      find.descendant(of: find.byType(MediaCard), matching: find.text('沙丘')),
    );
    await tester.pumpAndSettle();
    expect(find.text('沙丘 · 2 个服务器'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(SimpleDialog),
        matching: find.text('朋友的服务器'),
      ),
    );
    await tester.pump();
    expect(find.text('在 朋友的服务器 打开'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('影片详情'), findsOneWidget);
  });

  testWidgets('favorites switch between types, people and watch history', (
    tester,
  ) async {
    _desktop(tester);
    final api = _Api();
    final controller = _controller(api);
    addTearDown(controller.dispose);
    await _pumpApp(tester, controller);
    await tester.tap(find.text('收藏').first);
    await tester.pumpAndSettle();

    expect(api.browsed.last.query.filters, {'IsFavorite'});
    expect(api.browsed.last.query.includeTypes, [
      'Movie',
      'Series',
      'Episode',
      'BoxSet',
    ]);
    await tester.tap(find.widgetWithText(ChoiceChip, '剧集'));
    await tester.pumpAndSettle();
    expect(api.browsed.last.query.includeTypes, ['Series']);

    await tester.tap(find.text('Emby 已看'));
    await tester.pumpAndSettle();
    final history = api.browsed.last.query;
    expect(history.filters, {'IsPlayed'});
    expect(history.sortBy, ['DatePlayed']);
    expect(history.descending, isTrue);
  });

  testWidgets(
    'search defaults to both logins on one server and reapplies the picker',
    (tester) async {
      _desktop(tester);
      final other = _account('home', user: 'family');
      final api = _Api()
        ..onBrowse = (a, query) => EmbyPage([
          if (query.searchTerm != null) _movie('7', '匹配 ${a.userName}'),
        ]);
      api.peopleResults = [
        const EmbyItem(id: 'p1', type: 'Person', name: '演员甲'),
      ];
      final controller = _controller(api, accounts: [home, other]);
      addTearDown(controller.dispose);
      await _pumpPage(
        tester,
        controller,
        (scope) => Scaffold(body: SearchView(scope: scope, revision: 0)),
      );
      await tester.enterText(find.byType(TextField), '匹配');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('匹配 user'), findsOneWidget);
      expect(find.text('匹配 family'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, '演员'));
      await tester.pumpAndSettle();
      expect(api.peopleAccounts, unorderedEquals([home.key, other.key]));
      expect(find.text('演员甲'), findsNWidgets(2));
      await tester.tap(find.widgetWithText(ChoiceChip, '电影'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterChip, '家庭影院 · user'));
      await tester.pumpAndSettle();
      expect(find.text('匹配 user'), findsNothing);
      expect(find.text('匹配 family'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilterChip, '全部 Emby 账号'));
      await tester.pumpAndSettle();
      expect(find.text('匹配 user'), findsOneWidget);
      expect(find.text('匹配 family'), findsNothing);
      expect(api.browsed.last.account.key, home.key);
    },
  );

  testWidgets(
    'phone search leaves room for results and can expand the account picker',
    (tester) async {
      _desktop(tester);
      tester.view.physicalSize = const Size(360, 720);
      final api = _Api()
        ..onBrowse = (a, q) =>
            EmbyPage([if (q.searchTerm != null) _movie('1', a.serverName)]);
      final controller = _controller(api, accounts: [home, friend]);
      addTearDown(controller.dispose);
      await _pumpPage(
        tester,
        controller,
        (scope) => Scaffold(body: SearchView(scope: scope, revision: 0)),
      );
      await tester.enterText(find.byType(TextField), '影片');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      final options = find.text('已选 2 个账号 · 匹配优先');
      expect(options, findsOneWidget);
      expect(find.byType(MediaCard), findsNWidgets(2));
      await tester.tap(options);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterChip, '家庭影院'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 个账号 · 匹配优先'), findsOneWidget);
      expect(find.byType(MediaCard), findsOneWidget);
      tester.view.physicalSize = const Size(360, 220);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'search field keeps focus and editable state when the keyboard shrinks the viewport',
    (tester) async {
      for (final scenario in [
        (television: false, size: const Size(390, 760), keyboard: 360.0),
        (television: true, size: const Size(960, 540), keyboard: 240.0),
      ]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = scenario.size;
        tester.view.viewInsets = FakeViewPadding.zero;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetViewInsets);

        final api = _Api();
        final controller = _controller(api, accounts: [home, friend]);
        addTearDown(controller.dispose);
        final scope = BrowseScope(
          controller: controller,
          account: home,
          television: scenario.television,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SearchView(
                key: ValueKey(scenario.television),
                scope: scope,
                revision: 0,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final field = find.byType(TextField);
        await tester.tap(field);
        await tester.pumpAndSettle();
        final editable = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        expect(editable.widget.focusNode.hasFocus, isTrue);

        // Keyboard opens and shrinks height below the 440 compact threshold.
        tester.view.viewInsets = FakeViewPadding(bottom: scenario.keyboard);
        await tester.pumpAndSettle();
        expect(
          tester.state<EditableTextState>(find.byType(EditableText)),
          same(editable),
        );
        expect(editable.widget.focusNode.hasFocus, isTrue);
        tester.testTextInput.enterText('星际');
        await tester.pump();
        expect(find.text('星际'), findsOneWidget);

        // Even an extreme height drop below 180 and dismissing the keyboard
        // keep the same text field instance alive.
        tester.view.viewInsets = FakeViewPadding(
          bottom: scenario.size.height - 160,
        );
        await tester.pumpAndSettle();
        expect(
          tester.state<EditableTextState>(find.byType(EditableText)),
          same(editable),
        );
        expect(editable.widget.focusNode.hasFocus, isTrue);

        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();
        expect(
          tester.state<EditableTextState>(find.byType(EditableText)),
          same(editable),
        );
        expect(editable.widget.focusNode.hasFocus, isTrue);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'personal favorites merge by title, isolate IDs and open with the selected login',
    (tester) async {
      _desktop(tester);
      final api = _Api()
        ..onBrowse = (a, q) => EmbyPage([
          if (q.ids.contains('7')) _movie('7', a == home ? '本地电影' : '朋友电影'),
          if (q.ids.contains('8'))
            _movie('8', '共同收藏', providers: const {'tmdb': '89'}),
          _movie('9', '其他人的收藏'),
        ]);
      final controller = _controller(api, accounts: [home, friend])
        ..cloudUserId = 1;
      addTearDown(controller.dispose);
      final first = controller.activityFor(home.key);
      final second = controller.activityFor(friend.key);
      await first.apply(
        1,
        const LibraryState(favorites: {'7': 1, '8': 3, '9': -5}),
      );
      await second.apply(1, const LibraryState(favorites: {'7': 2, '8': 4}));
      await _pumpPage(
        tester,
        controller,
        (scope) => Scaffold(body: FavoritesView(scope: scope, revision: 0)),
      );
      expect(find.text('共 3 部'), findsOneWidget);
      expect(find.text('共同收藏'), findsOneWidget);
      expect(find.text('其他人的收藏'), findsNothing);
      expect(api.browsed.every((call) => call.query.filters.isEmpty), isTrue);
      expect(
        tester.getCenter(find.text('共同收藏')).dx,
        lessThan(tester.getCenter(find.text('朋友电影')).dx),
      );
      expect(
        tester.getCenter(find.text('朋友电影')).dx,
        lessThan(tester.getCenter(find.text('本地电影')).dx),
      );
      await tester.tap(find.text('共同收藏'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.text('朋友的服务器'),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.detailAccounts.last, friend.key);
      expect(controller.account, home);
      expect(find.widgetWithText(OutlinedButton, '已收藏'), findsOneWidget);
      await tester.tap(find.widgetWithText(OutlinedButton, '已收藏'));
      await tester.pumpAndSettle();
      expect((await second.favoriteTimes())['8'], lessThan(0));
      expect((await first.favoriteTimes())['8'], 3);
      expect(api.embyEdits, isEmpty);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('2 个服务器'), findsNothing);
      expect(find.text('共同收藏'), findsOneWidget);
      controller.cloudUserId = 2;
      await tester.pumpAndSettle();
      expect(find.byType(MediaCard), findsNothing);
      expect(find.text('收藏列表为空'), findsOneWidget);
      controller.cloudUserId = 1;
      await tester.pumpAndSettle();
      expect(find.text('共 3 部'), findsOneWidget);
      await tester.tap(find.text('全部 Emby 账号'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.text('朋友的服务器'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('朋友电影'), findsOneWidget);
      expect(find.text('本地电影'), findsNothing);
      await tester.tap(find.text('Emby 已看'));
      await tester.pumpAndSettle();
      expect(api.browsed.last.account, home);
      expect(api.browsed.last.query.filters, {'IsPlayed'});
    },
  );

  testWidgets(
    'an unavailable source can retry independently and remote removals refresh',
    (tester) async {
      _desktop(tester);
      var offline = true;
      final api = _Api()
        ..onBrowse = (account, query) {
          if (account == friend && offline) {
            throw const EmbyException(EmbyErrorKind.timeout, '响应超时');
          }
          return EmbyPage([_movie('1', '影片 ${account.serverId}')]);
        };
      final controller = _controller(api, accounts: [home, friend])
        ..cloudUserId = 8;
      addTearDown(controller.dispose);
      for (final a in controller.accounts) {
        await controller
            .activityFor(a.key)
            .apply(8, const LibraryState(favorites: {'1': 1}));
      }
      await _pumpPage(
        tester,
        controller,
        (scope) => Scaffold(body: FavoritesView(scope: scope, revision: 0)),
      );
      expect(find.text('影片 home'), findsOneWidget);
      expect(find.text('影片 friend'), findsNothing);
      offline = false;
      await tester.tap(find.textContaining('加载失败，重试'));
      await tester.pumpAndSettle();
      expect(find.text('影片 friend'), findsOneWidget);
      expect(api.browsed.where((call) => call.account == home), hasLength(1));
      await controller
          .activityFor(friend.key)
          .apply(8, const LibraryState(favorites: {'1': -2}));
      await tester.pumpAndSettle();
      expect(find.text('影片 friend'), findsNothing);
      expect(find.text('影片 home'), findsOneWidget);
    },
  );

  testWidgets(
    'import is explicit and never revives removals on a narrow screen',
    (tester) async {
      _desktop(tester);
      tester.view.physicalSize = const Size(360, 740);
      final api = _Api()
        ..onBrowse = (account, query) =>
            EmbyPage([_movie('1', '新收藏'), _movie('2', '已取消')]);
      final controller = _controller(api)..cloudUserId = 1;
      addTearDown(controller.dispose);
      await controller
          .activityFor(home.key)
          .apply(1, const LibraryState(favorites: {'2': -12}));
      await _pumpPage(
        tester,
        controller,
        (scope) => Scaffold(body: FavoritesView(scope: scope, revision: 0)),
      );
      expect(api.browsed, isEmpty);
      await tester.tap(find.text('从 Emby 导入'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('家庭影院'));
      await tester.pumpAndSettle();
      expect(api.browsed.first.query.filters, {'IsFavorite'});
      expect(api.browsed.last.query.ids, ['1']);
      expect(find.text('新收藏'), findsOneWidget);
      expect(find.text('已取消'), findsNothing);
      expect(api.embyEdits, isEmpty);
    },
  );
}
