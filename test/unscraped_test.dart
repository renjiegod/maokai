import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/downloads/download_manager.dart';
import 'package:maokai/downloads/download_repository.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:maokai/ui/navigation.dart';
import 'package:maokai/ui/theme.dart';
import 'package:maokai/ui/unscraped_page.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

final _account = EmbyAccount(
  serverId: 'server',
  userId: 'admin',
  serverName: '家庭媒体库',
  userName: 'admin',
  token: 'token',
  deviceId: 'device',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example.com/emby/')),
);

const _movies = EmbyItem(
  id: 'lib-movies',
  name: '电影',
  type: 'CollectionFolder',
  collectionType: 'movies',
);

/// A 1×1 PNG, so posters decode like real artwork.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

EmbyItem _title(
  String id,
  String name, {
  String type = 'Movie',
  bool matched = true,
  bool overview = true,
  bool poster = true,
  int? year,
}) => EmbyItem(
  id: id,
  name: name,
  type: type,
  productionYear: year,
  providerIds: matched ? const {'tmdb': '27205'} : const {},
  overview: overview ? '一段简介。' : null,
  primaryImageTag: poster ? 'poster-$id' : null,
  path: '/media/电影/$name ($year)/$name.mkv',
);

const _inception = EmbyRemoteMatch({
  'Name': 'Inception',
  'ProductionYear': 2010,
  'ProviderIds': {'Tmdb': '27205', 'Imdb': 'tt1375666'},
  'ImageUrl': 'https://image.tmdb.org/t/p/original/inception.jpg',
  'SearchProviderName': 'TheMovieDb',
  'Overview': '造梦师潜入他人梦境。',
});

const _remake = EmbyRemoteMatch({
  'Name': 'Inception: The Cobol Job',
  'PremiereDate': '2010-12-07T00:00:00.0000000Z',
  'ProviderIds': {'Tmdb': '64956'},
  'SearchProviderName': 'TheMovieDb',
});

class _Api extends EmbyApi {
  _Api(List<EmbyItem> titles) : super(diagnostics: DiagnosticLog()) {
    for (final title in titles) {
      server[title.id] = title;
    }
    order.addAll(titles.map((title) => title.id));
  }

  /// What the server has now, by id.
  final server = <String, EmbyItem>{};
  final order = <String>[];
  final pages = <int>[];
  final reads = <List<String>>[];
  final refreshed = <String>[];
  final searches = <({String id, String name, int? year})>[];
  final applied = <({String id, Map<String, dynamic> json, bool images})>[];
  final images = <String?>[];
  Completer<void>? pageGate;
  Completer<void>? refreshGate;
  Object? applyError;
  List<EmbyRemoteMatch> matches = const [_inception, _remake];

  /// What a refresh or match turns an item into on the server.
  final fixes = <String, EmbyItem>{};

  @override
  Future<bool> isAdministrator(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) async => true;

  @override
  Future<EmbyPage> metadataPage(
    EmbyAccount account, {
    required String parentId,
    required List<String> includeTypes,
    int startIndex = 0,
    int limit = 200,
    CancelToken? cancelToken,
  }) async {
    expect(parentId, _movies.id);
    expect(includeTypes, ['Movie']);
    pages.add(startIndex);
    if (startIndex > 0) await pageGate?.future;
    return EmbyPage([
      for (final id in order.skip(startIndex).take(limit)) server[id]!,
    ], total: order.length);
  }

  @override
  Future<List<EmbyItem>> metadataItems(
    EmbyAccount account,
    List<String> ids, {
    CancelToken? cancelToken,
  }) async {
    reads.add(ids);
    return [for (final id in ids) ?server[id]];
  }

  @override
  Future<void> refreshItem(
    EmbyAccount account,
    String itemId,
    EmbyRefresh refresh, {
    CancelToken? cancelToken,
  }) async {
    expect(refresh, EmbyRefresh.missing);
    await refreshGate?.future;
    refreshed.add(itemId);
    if (fixes.remove(itemId) case final fixed?) server[itemId] = fixed;
  }

  @override
  Future<List<EmbyRemoteMatch>> remoteSearch(
    EmbyAccount account,
    EmbyItem item, {
    required String name,
    int? year,
    CancelToken? cancelToken,
  }) async {
    searches.add((id: item.id, name: name, year: year));
    return matches;
  }

  @override
  Future<void> applyRemoteMatch(
    EmbyAccount account,
    String itemId,
    EmbyRemoteMatch match, {
    required bool replaceImages,
    CancelToken? cancelToken,
  }) async {
    applied.add((id: itemId, json: match.json, images: replaceImages));
    if (fixes.remove(itemId) case final fixed?) server[itemId] = fixed;
    if (applyError case final Object error) throw error;
  }

  @override
  Future<Uint8List?> remoteMatchImage(
    EmbyAccount account,
    EmbyRemoteMatch match, {
    CancelToken? cancelToken,
  }) async {
    images.add(match.previewUrl);
    return match.imageUrl == null ? null : _png;
  }

  @override
  Future<Uint8List?> image(
    EmbyAccount account,
    EmbyItem item, {
    String type = 'Primary',
    int width = 320,
    CancelToken? cancelToken,
  }) async => null;

  @override
  Future<EmbyPage> browse(
    EmbyAccount account,
    EmbyQuery query, {
    int startIndex = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) async => const EmbyPage([], total: 0);
}

class _Store extends Fake implements EmbyStore {
  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> close() async {}
}

/// Answers like an Emby server and records what was asked.
class _Transport implements EmbyTransport {
  final requests = <({String method, Uri uri, Object? body})>[];

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    requests.add((
      method: method,
      uri: uri,
      body: body == null ? null : jsonDecode(utf8.decode(body)),
    ));
    EmbyTransportResponse json(Object value) => EmbyTransportResponse(
      statusCode: 200,
      headers: const {
        'Content-Type': ['application/json'],
      },
      body: utf8.encode(jsonEncode(value)),
    );
    final path = uri.path;
    if (path.endsWith('/Users/admin/Items')) {
      return json({
        'Items': [
          {
            'Id': 'm1',
            'Name': 'Inception',
            'Type': 'Movie',
            'ProviderIds': {'Tmdb': ''},
          },
        ],
        'TotalRecordCount': 450,
      });
    }
    if (path.contains('/Items/RemoteSearch/Image')) {
      return EmbyTransportResponse(
        statusCode: 200,
        headers: const {
          'Content-Type': ['image/png'],
        },
        body: _png,
      );
    }
    if (path.endsWith('/Items/RemoteSearch/Movie')) {
      return json([_inception.json, _remake.json]);
    }
    if (path.endsWith('/Items/RemoteSearch/Series')) return json(const []);
    return EmbyTransportResponse(
      statusCode: 204,
      headers: const {},
      body: Uint8List(0),
    );
  }

  @override
  void close() {}
}

Future<_Api> _open(
  WidgetTester tester,
  List<EmbyItem> titles, {
  bool television = false,
  void Function(_Api api)? setup,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = television
      ? const Size(1280, 720)
      : const Size(1280, 1000);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final api = _Api(titles);
  setup?.call(api);
  final controller =
      AppController(
          api,
          _Store(),
          preferences: ClientPreferences(MemoryPreferenceStore()),
          downloads: DownloadManager(
            api: api,
            repository: MemoryDownloadRepository(),
            accountFor: (_) => _account,
            observeLifecycle: false,
          ),
        )
        ..loading = false
        ..account = _account
        ..accounts = [_account]
        ..externalRatings = false;
  addTearDown(controller.dispose);
  await controller.administrators.check(_account);
  final scope = BrowseScope(
    controller: controller,
    account: _account,
    television: television,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appControllerProvider.overrideWithValue(controller)],
      child: MaterialApp(
        theme: maokaiTheme(television: television),
        // The remote's centre key, as the app maps it.
        shortcuts: {
          ...WidgetsApp.defaultShortcuts,
          const SingleActivator(LogicalKeyboardKey.select):
              const ActivateIntent(),
        },
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => LibraryPage(scope: scope, library: _movies),
                  ),
                ),
                child: const Text('打开媒体库'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开媒体库'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('媒体库管理'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('未刮削条目'));
  await tester.pumpAndSettle();
  return api;
}

Finder _row(String name) => find.byWidgetPredicate(
  (widget) => widget is FocusCard && widget.label == name,
);

Finder _inRow(String name, String text) => find.descendant(
  of: find.ancestor(
    of: _row(name),
    matching: find.byWidgetPredicate(
      (widget) => widget is Focus && widget.key is ObjectKey,
    ),
  ),
  matching: find.text(text),
);

Finder _snack(String text) =>
    find.descendant(of: find.byType(SnackBar), matching: find.text(text));

Future<void> _dismissMessage(WidgetTester tester) async {
  tester
      .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
      .removeCurrentSnackBar();
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

bool _focused(WidgetTester tester, Finder finder) =>
    Focus.of(tester.element(finder)).hasPrimaryFocus;

/// Waits through [rounds] reads of the items Emby is working on. Rows
/// that are still busy show a spinner, so this cannot wait to settle.
Future<void> _poll(WidgetTester tester, {int rounds = 1}) async {
  for (var round = 0; round < rounds; round++) {
    await tester.pump(UnscrapedPage.pollInterval);
  }
  await tester.pump(const Duration(milliseconds: 400));
}

/// Lets routes and dialogs finish moving while a spinner runs, frame by
/// frame like a device would.
Future<void> _step(WidgetTester tester) async {
  for (var frame = 0; frame < 30; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  test('an item lacks a match, an overview or a poster', () {
    expect(
      MissingMetadata.of(
        const EmbyItem(
          id: 'a',
          name: 'A',
          type: 'Movie',
          providerIds: {'Tvdb': '81189'},
          overview: '简介',
          primaryImageTag: 'p',
        ),
      ),
      isEmpty,
    );
    expect(
      MissingMetadata.of(
        const EmbyItem(
          id: 'b',
          name: 'B',
          type: 'Series',
          providerIds: {'imdb': 'tt0903747'},
          overview: '简介',
        ),
      ),
      {MissingMetadata.poster},
    );
    final bare = EmbyItem.fromJson({
      'Id': 'c',
      'Name': 'C',
      'Type': 'Movie',
      'Overview': '  ',
      'ProviderIds': {'Tmdb': '', 'Douban': '1292052'},
      'ImageTags': {'Thumb': 't'},
    });
    expect(MissingMetadata.of(bare).toList(), [
      MissingMetadata.match,
      MissingMetadata.overview,
      MissingMetadata.poster,
    ]);
    expect(MissingMetadata.of(bare).map((missing) => missing.label), [
      '未匹配',
      '无简介',
      '无海报',
    ]);
  });

  test('remote matches read years and poster sizes', () {
    expect(_inception.name, 'Inception');
    expect(_inception.year, 2010);
    expect(_remake.year, 2010);
    expect(_inception.provider, 'TheMovieDb');
    expect(
      _inception.previewUrl,
      'https://image.tmdb.org/t/p/w342/inception.jpg',
    );
    const other = EmbyRemoteMatch({'ImageUrl': 'https://img.example/x.jpg'});
    expect(other.previewUrl, 'https://img.example/x.jpg');
    expect(other.name, '未命名');
    expect(_remake.previewUrl, isNull);
  });

  test('metadata reads, searches and matches send Emby requests', () async {
    final transport = _Transport();
    final api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());

    final page = await api.metadataPage(
      _account,
      parentId: 'lib-movies',
      includeTypes: const ['Movie', 'Series'],
      startIndex: 200,
    );
    expect(page.total, 450);
    expect(MissingMetadata.of(page.items.single), MissingMetadata.values);
    final read = transport.requests.single;
    expect(read.method, 'GET');
    expect(read.uri.path, '/emby/Users/admin/Items');
    expect(read.uri.queryParameters, {
      'ParentId': 'lib-movies',
      'IncludeItemTypes': 'Movie,Series',
      'Recursive': 'true',
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'StartIndex': '200',
      'Limit': '200',
      'EnableTotalRecordCount': 'true',
      'Fields': 'Overview,ProviderIds,ProductionYear,PremiereDate,Path',
      'EnableImageTypes': 'Primary',
      'ImageTypeLimit': '1',
      'EnableUserData': 'false',
    });

    transport.requests.clear();
    await api.metadataItems(_account, const ['m1', 'm2']);
    expect(transport.requests.single.uri.queryParameters['Ids'], 'm1,m2');
    expect(
      transport.requests.single.uri.queryParameters['Fields'],
      'Overview,ProviderIds,ProductionYear,PremiereDate,Path',
    );

    transport.requests.clear();
    final film = _title('m1', '盗梦空间', matched: false, year: 2010);
    final found = await api.remoteSearch(
      _account,
      film,
      name: '盗梦空间',
      year: 2010,
    );
    expect(found.map((match) => match.name), [
      'Inception',
      'Inception: The Cobol Job',
    ]);
    final search = transport.requests.single;
    expect(search.method, 'POST');
    expect(search.uri.path, '/emby/Items/RemoteSearch/Movie');
    expect(search.body, {
      'SearchInfo': {'Name': '盗梦空间', 'Year': 2010, 'ProviderIds': {}},
      'ItemId': 'm1',
    });

    transport.requests.clear();
    await api.remoteSearch(
      _account,
      const EmbyItem(id: 's1', name: '绝命毒师', type: 'Series'),
      name: '绝命毒师',
    );
    expect(
      transport.requests.single.uri.path,
      '/emby/Items/RemoteSearch/Series',
    );
    expect(transport.requests.single.body, {
      'SearchInfo': {'Name': '绝命毒师', 'ProviderIds': {}},
      'ItemId': 's1',
    });

    transport.requests.clear();
    await api.applyRemoteMatch(
      _account,
      'm1',
      found.first,
      replaceImages: true,
    );
    final apply = transport.requests.single;
    expect(apply.method, 'POST');
    expect(apply.uri.path, '/emby/Items/RemoteSearch/Apply/m1');
    expect(apply.uri.queryParameters, {'ReplaceAllImages': 'true'});
    expect(apply.body, _inception.json);

    transport.requests.clear();
    expect(await api.remoteMatchImage(_account, found.first), _png);
    final image = transport.requests.single;
    expect(image.method, 'GET');
    expect(image.uri.path, '/emby/Items/RemoteSearch/Image');
    expect(image.uri.queryParameters, {
      'ImageUrl': 'https://image.tmdb.org/t/p/w342/inception.jpg',
      'ProviderName': 'TheMovieDb',
    });
    transport.requests.clear();
    expect(await api.remoteMatchImage(_account, _remake), isNull);
    expect(transport.requests, isEmpty);
  });

  testWidgets('the page reads the library in pages and lists what is missing', (
    tester,
  ) async {
    final titles = [
      for (var index = 0; index < 450; index++)
        _title('m$index', '影片 $index', year: 2000),
    ];
    titles[3] = _title('m3', '无名影片', matched: false, year: 2001);
    titles[250] = _title('m250', '没有海报', poster: false, year: 2002);
    titles[420] = _title(
      'm420',
      '什么都没有',
      matched: false,
      overview: false,
      poster: false,
    );
    final gate = Completer<void>();
    await _open(tester, titles, setup: (api) => api.pageGate = gate);

    expect(find.text('未刮削条目'), findsOneWidget);
    expect(find.text('正在检查 200 / 450 部…'), findsOneWidget);
    expect(_row('无名影片'), findsOneWidget);
    expect(_row('没有海报'), findsNothing);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('已检查 450 部，3 部缺少编号、简介或海报'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(_inRow('无名影片', '未匹配'), findsOneWidget);
    expect(_inRow('什么都没有', '无简介'), findsOneWidget);
    expect(_inRow('没有海报', '无海报'), findsOneWidget);
    expect(find.text('电影 · 2001 · 无名影片 (2001)/无名影片.mkv'), findsOneWidget);

    await tester.tap(find.text('无海报 2'));
    await tester.pumpAndSettle();
    expect(_row('无名影片'), findsNothing);
    expect(_row('没有海报'), findsOneWidget);
    expect(_row('什么都没有'), findsOneWidget);
    await tester.tap(find.text('全部 3'));
    await tester.pumpAndSettle();
    expect(_row('无名影片'), findsOneWidget);
  });

  testWidgets('自动刮削 waits for Emby and drops items it fixed', (tester) async {
    final api = await _open(tester, [
      _title('a', '甲', poster: false, year: 2001),
      _title('b', '乙', overview: false, year: 2002),
    ], setup: (api) => api.fixes['a'] = _title('a', '甲', year: 2001));

    await tester.tap(_inRow('甲', '自动刮削'));
    await tester.pump();
    expect(api.refreshed, ['a']);
    expect(_inRow('甲', '正在刮削'), findsOneWidget);
    expect(api.reads, isEmpty);
    await _poll(tester);
    expect(api.reads.single, ['a']);
    expect(_row('甲'), findsNothing);
    expect(_snack('「甲」已补全'), findsOneWidget);
    await _dismissMessage(tester);

    // Nothing changes for 乙, so the row gives up after a while.
    await tester.tap(_inRow('乙', '自动刮削'));
    await tester.pump();
    await _poll(tester, rounds: UnscrapedPage.patience - 1);
    expect(_inRow('乙', '正在刮削'), findsOneWidget);
    await _poll(tester);
    await tester.pumpAndSettle();
    expect(api.reads, hasLength(1 + UnscrapedPage.patience));
    expect(_inRow('乙', '自动刮削'), findsOneWidget);
    expect(find.text('自动刮削未能补全，可以手动匹配'), findsOneWidget);
    expect(_snack('「乙」自动刮削后仍缺少：无简介'), findsOneWidget);
  });

  testWidgets('手动匹配 searches by name and year and applies the choice', (
    tester,
  ) async {
    final api = await _open(tester, [
      _title('a', 'inception.2010.1080p', matched: false, year: 2010),
      _title('b', '乙', poster: false),
    ], setup: (api) => api.fixes['a'] = _title('a', 'Inception', year: 2010));

    await tester.tap(_inRow('inception.2010.1080p', '手动匹配'));
    await tester.pumpAndSettle();
    expect(find.text('手动匹配'), findsOneWidget);
    expect(api.searches.single, (
      id: 'a',
      name: 'inception.2010.1080p',
      year: 2010,
    ));
    expect(find.text('Inception（2010）'), findsOneWidget);
    expect(find.text('造梦师潜入他人梦境。'), findsOneWidget);
    expect(find.text('Inception: The Cobol Job（2010）'), findsOneWidget);
    expect(api.images, ['https://image.tmdb.org/t/p/w342/inception.jpg', null]);

    await tester.enterText(find.widgetWithText(TextField, '名称'), '盗梦空间');
    await tester.enterText(find.widgetWithText(TextField, '年份'), '');
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(api.searches.last, (id: 'a', name: '盗梦空间', year: null));

    // Back from the confirmation keeps the search open.
    await tester.tap(find.text('Inception（2010）'));
    await tester.pumpAndSettle();
    expect(find.text('确认匹配'), findsOneWidget);
    await _back(tester);
    expect(find.text('确认匹配'), findsNothing);
    expect(find.text('Inception（2010）'), findsOneWidget);

    await tester.tap(find.text('Inception（2010）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同时替换图片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('匹配'));
    await tester.pumpAndSettle();
    expect(api.applied.single.id, 'a');
    expect(api.applied.single.json, same(_inception.json));
    expect(api.applied.single.images, isFalse);
    expect(find.text('手动匹配'), findsNWidgets(1));
    expect(_row('inception.2010.1080p'), findsNothing);
    expect(_snack('「Inception」已补全'), findsOneWidget);
    await _dismissMessage(tester);

    // A match that outlasts the request is watched until Emby finishes.
    api
      ..applyError = const EmbyException(EmbyErrorKind.timeout, '超时')
      ..fixes['b'] = _title('b', '乙');
    await tester.tap(_inRow('乙', '手动匹配'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inception（2010）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('匹配'));
    await _step(tester);
    expect(api.applied.last.images, isTrue);
    expect(_snack('Emby 仍在处理「乙」，完成后这里会更新'), findsOneWidget);
    expect(_inRow('乙', '正在刮削'), findsOneWidget);
    await _poll(tester);
    await tester.pumpAndSettle();
    expect(_row('乙'), findsNothing);
    expect(find.text('没有未刮削条目'), findsOneWidget);
  });

  testWidgets('全部自动刮削 shows progress, finishes and stops on Back', (
    tester,
  ) async {
    final gate = Completer<void>();
    final api = await _open(
      tester,
      [
        _title('a', '甲', poster: false),
        _title('b', '乙', poster: false),
        _title('c', '丙', poster: false),
      ],
      setup: (api) => api
        ..refreshGate = gate
        ..fixes['a'] = _title('a', '甲')
        ..fixes['b'] = _title('b', '乙'),
    );

    await tester.tap(find.text('全部自动刮削'));
    await tester.pumpAndSettle();
    expect(find.textContaining('为列表中的 3 部补全'), findsOneWidget);
    await tester.tap(find.text('开始'));
    await _step(tester);
    expect(find.text('正在提交 0 / 3，已补全 0 部'), findsOneWidget);
    expect(find.text('停止全部自动刮削'), findsOneWidget);

    gate.complete();
    await _step(tester);
    expect(api.refreshed, ['a', 'b', 'c']);
    expect(find.text('等待 Emby 完成，还剩 3 部'), findsOneWidget);
    await _poll(tester);
    expect(_row('甲'), findsNothing);
    expect(_row('乙'), findsNothing);
    expect(find.text('等待 Emby 完成，还剩 1 部'), findsOneWidget);
    await _poll(tester, rounds: UnscrapedPage.patience);
    await tester.pumpAndSettle();
    expect(find.text('全部自动刮削'), findsOneWidget);
    expect(_snack('全部自动刮削完成：2 部已补全，1 部仍缺少资料'), findsOneWidget);
    await _dismissMessage(tester);

    // Back stops a running batch before it leaves the page.
    api.refreshGate = Completer<void>();
    await tester.tap(find.text('全部自动刮削'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始'));
    await _step(tester);
    expect(find.text('正在提交 0 / 1，已补全 0 部'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _step(tester);
    expect(find.text('未刮削条目'), findsOneWidget);
    expect(find.text('全部自动刮削'), findsOneWidget);
    expect(_snack('已停止'), findsOneWidget);
    api.refreshGate!.complete();
    await _step(tester);
    await _back(tester);
    expect(find.text('未刮削条目'), findsNothing);
    expect(find.widgetWithText(AppBar, '电影'), findsOneWidget);
  });

  testWidgets('the remote reaches every action and Back closes one layer', (
    tester,
  ) async {
    final api = await _open(
      tester,
      [_title('a', '甲', poster: false), _title('b', '乙', matched: false)],
      television: true,
      setup: (api) => api.fixes['a'] = _title('a', '甲'),
    );
    expect(_focused(tester, find.text('全部 2')), isTrue);
    for (var index = 0; index < MissingMetadata.values.length; index++) {
      await _press(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(_focused(tester, find.text('无海报 1')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('全部自动刮削')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('甲')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focused(tester, _inRow('甲', '自动刮削')), isTrue);

    // A fixed row leaves and the next one takes the focus.
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(api.refreshed, ['a']);
    expect(_focused(tester, _inRow('甲', '正在刮削')), isTrue);
    await _poll(tester);
    await tester.pumpAndSettle();
    expect(_row('甲'), findsNothing);
    expect(_focused(tester, find.text('乙')), isTrue);

    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    final match = _inRow('乙', '手动匹配');
    expect(_focused(tester, match), isTrue);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('Inception（2010）'), findsOneWidget);
    expect(_focused(tester, find.text('Inception（2010）')), isTrue);

    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('确认匹配'), findsOneWidget);
    expect(_focused(tester, find.text('取消')), isTrue);
    await _back(tester);
    expect(find.text('确认匹配'), findsNothing);
    expect(_focused(tester, find.text('Inception（2010）')), isTrue);

    // Up from the first result goes to 名称, where the search line starts.
    // The search fields open an editor instead of the keyboard.
    final name = find.text('名称');
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(_focused(tester, name), isTrue);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.widgetWithText(AlertDialog, '名称'), findsOneWidget);
    // Down leaves the text field for the dialog's buttons, up goes back.
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('取消')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
    await tester.enterText(find.byType(TextField), '盗梦空间');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('盗梦空间'), findsOneWidget);
    expect(_focused(tester, name), isTrue);

    await _back(tester);
    expect(find.widgetWithText(AppBar, '手动匹配'), findsNothing);
    expect(api.applied, isEmpty);
    expect(_focused(tester, match), isTrue);
    await _back(tester);
    expect(find.text('未刮削条目'), findsNothing);
  });
}
