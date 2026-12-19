import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/metadata/ratings.dart';
import 'package:maokai/subtitles/web_client.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/detail_widgets.dart';
import 'package:maokai/ui/external_ratings_view.dart';
import 'package:maokai/ui/media_detail.dart';
import 'package:maokai/ui/media_info.dart';
import 'package:maokai/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'ratings_fakes.dart';

final _account = EmbyAccount(
  serverId: 'server',
  userId: 'user',
  serverName: '家庭媒体库',
  userName: 'Viewer',
  token: 'token',
  deviceId: 'device',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example.com/emby/')),
);

EmbyItem _episode(
  String id,
  int season,
  int number, {
  bool played = false,
  int position = 0,
}) => EmbyItem(
  id: id,
  name: '第 $number 话',
  type: 'Episode',
  seriesId: 'series',
  seriesName: '剧集甲',
  seasonId: 'season-$season',
  seasonNumber: season,
  episodeNumber: number,
  runtimeTicks: 27000000000,
  userData: EmbyUserData(played: played, positionTicks: position),
);

const _film = EmbyItem(
  id: 'film',
  name: '星际旅程',
  type: 'Movie',
  productionYear: 2014,
  runtimeTicks: 101400000000,
  communityRating: 8.6,
  criticRating: 73,
  officialRating: 'PG-13',
  overview: '一段穿越虫洞的旅程。',
  tagline: '我们终将找到答案',
  genreItems: [EmbyReference(id: 'g-scifi', name: '科幻')],
  people: [
    EmbyPerson(id: 'p1', name: '导演甲', type: 'Director'),
    EmbyPerson(id: 'p1', name: '导演甲', type: 'Writer'),
    EmbyPerson(id: 'p2', name: '演员乙', type: 'Actor', role: '库珀'),
  ],
  mediaSources: [
    EmbyMediaSource(
      id: 'source',
      container: 'mkv',
      size: 32212254720,
      bitrate: 52000000,
      streams: [
        EmbyMediaStream(
          index: 0,
          type: 'Video',
          codec: 'hevc',
          width: 3840,
          height: 2160,
          bitDepth: 10,
          videoRange: 'HDR',
          extendedVideoType: 'DolbyVision',
          frameRate: 23.976,
        ),
        EmbyMediaStream(
          index: 1,
          type: 'Audio',
          codec: 'truehd',
          language: 'eng',
          channelLayout: '7.1',
          isDefault: true,
        ),
        EmbyMediaStream(
          index: 2,
          type: 'Subtitle',
          codec: 'ass',
          language: 'chi',
          title: '简体中文',
          isExternal: true,
        ),
      ],
    ),
  ],
);

class _Api extends EmbyApi {
  _Api() : super(diagnostics: DiagnosticLog());

  final details = <String, EmbyItem>{};
  List<EmbyItem> nextUpItems = const [];
  List<EmbyItem> seasonItems = const [];
  List<EmbyItem> episodeItems = const [];
  List<EmbyItem> similarItems = const [];
  final queries = <EmbyQuery>[];
  final played = <(String, bool)>[];
  EmbyPage Function(EmbyQuery query) pages = (_) => const EmbyPage([]);

  @override
  Future<EmbyItem> detail(
    EmbyAccount account,
    String itemId, {
    CancelToken? cancelToken,
  }) async =>
      details[itemId] ??
      (throw const EmbyException(EmbyErrorKind.notFound, 'missing'));

  @override
  Future<List<EmbyItem>> nextUp(
    EmbyAccount account, {
    String? seriesId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => nextUpItems;

  @override
  Future<List<EmbyItem>> seasons(
    EmbyAccount account,
    String seriesId, {
    CancelToken? cancelToken,
  }) async => seasonItems;

  @override
  Future<List<EmbyItem>> episodes(
    EmbyAccount account,
    String seriesId, {
    String? seasonId,
    CancelToken? cancelToken,
  }) async => episodeItems;

  @override
  Future<List<EmbyItem>> similar(
    EmbyAccount account,
    String itemId, {
    int limit = 16,
    CancelToken? cancelToken,
  }) async => similarItems;

  @override
  Future<EmbyPage> browse(
    EmbyAccount account,
    EmbyQuery query, {
    int startIndex = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) async {
    queries.add(query);
    return pages(query);
  }

  @override
  Future<void> setPlayed(
    EmbyAccount account,
    String itemId,
    bool played,
  ) async => this.played.add((itemId, played));

  @override
  Future<Uint8List?> image(
    EmbyAccount account,
    EmbyItem item, {
    String type = 'Primary',
    int width = 320,
    CancelToken? cancelToken,
  }) async => null;
}

/// The Shawshank Redemption as an Emby server with TMDb metadata lists it.
final _rated = EmbyItem(
  id: 'shawshank',
  name: '肖申克的救赎',
  type: 'Movie',
  productionYear: 1994,
  communityRating: 8.7,
  originalTitle: 'The Shawshank Redemption',
  overview: '银行家安迪蒙冤入狱。',
  premiereDate: DateTime.utc(1994, 9, 23),
  dateCreated: DateTime.utc(2026, 11, 2, 8),
  providerIds: const {'imdb': 'tt0111161', 'tmdb': '278'},
  tags: const [EmbyReference(id: 'tag-1', name: '越狱')],
  people: const [
    EmbyPerson(id: 'p1', name: '弗兰克·德拉邦特', type: 'Director'),
    EmbyPerson(id: 'p2', name: '蒂姆·罗宾斯', type: 'Actor', role: '安迪'),
  ],
);

ExternalRatings _ratings(WebClient web) =>
    ExternalRatings(web: web, cache: RatingsCache.memory());

/// Douban and IMDb that answer only when released, like a slow network.
class _LateWeb implements WebClient {
  final _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async {
    await _gate.future;
    return sites(url, headers);
  }
}

class _Launcher extends UrlLauncherPlatform {
  final launched = <String>[];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launched.add(url);
    return true;
  }
}

class _Store extends Fake implements EmbyStore {
  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> saveResumePoint(
    EmbyAccount account,
    String itemId,
    int ticks,
  ) async {}

  @override
  Future<void> close() async {}
}

Future<_Api> _open(
  WidgetTester tester,
  EmbyItem item, {
  void Function(_Api api)? setup,
  ExternalRatings? ratings,
  bool externalRatings = true,
  bool television = true,
  bool keepSize = false,
}) async {
  tester.view.devicePixelRatio = 1;
  if (!keepSize) tester.view.physicalSize = const Size(1280, 3200);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final api = _Api()..details[item.id] = item;
  setup?.call(api);
  final controller =
      AppController(api, _Store(), ratings: ratings ?? _ratings(FakeWeb(sites)))
        ..loading = false
        ..account = _account
        ..accounts = [_account]
        ..externalRatings = externalRatings;
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    // Phones show 投放, which reads the Maokai account from the scope.
    ProviderScope(
      overrides: [appControllerProvider.overrideWithValue(controller)],
      child: MaterialApp(
        theme: maokaiTheme(television: television),
        home: MediaDetailPage(
          controller: controller,
          account: _account,
          item: item,
          television: television,
          onChanged: () {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

void main() {
  testWidgets('film details show facts, credits, similar titles and streams', (
    tester,
  ) async {
    await _open(
      tester,
      _film,
      setup: (api) => api.similarItems = const [
        EmbyItem(id: 'other', name: '火星救援', type: 'Movie'),
        EmbyItem(id: 'film', name: '星际旅程', type: 'Movie'),
      ],
    );

    expect(find.text('影片详情'), findsOneWidget);
    expect(find.text('星际旅程'), findsOneWidget);
    expect(find.text('PG-13'), findsOneWidget);
    expect(find.text('8.6'), findsOneWidget);
    expect(find.text('73%'), findsOneWidget);
    expect(find.text('2 小时 49 分钟'), findsOneWidget);
    expect(find.textContaining('结束'), findsOneWidget);
    expect(find.widgetWithText(MetaPill, '4K'), findsOneWidget);
    expect(find.widgetWithText(MetaPill, '3840×2160'), findsOneWidget);
    expect(find.text('我们终将找到答案'), findsOneWidget);
    expect(find.text('演职员'), findsOneWidget);
    expect(find.text('导演 / 编剧'), findsOneWidget);
    expect(find.text('库珀'), findsOneWidget);
    expect(find.text('相似推荐'), findsOneWidget);
    expect(find.text('火星救援'), findsOneWidget);

    expect(find.text('媒体信息'), findsOneWidget);
    for (final fact in ['4K', 'HEVC', 'Dolby Vision', 'MKV', '30.0 GB']) {
      expect(find.text(fact), findsWidgets, reason: fact);
    }
    expect(find.textContaining('TrueHD · 7.1 · 默认'), findsOneWidget);
    expect(find.textContaining('简体中文 · ASS · 外挂'), findsOneWidget);
    expect(find.text('文件位置'), findsNothing, reason: 'TV hides paths');
    expect(Focus.of(tester.element(find.text('播放'))).hasPrimaryFocus, isTrue);
  });

  testWidgets('a cast card opens the person with a sortable filmography', (
    tester,
  ) async {
    final api = await _open(
      tester,
      _film,
      setup: (api) {
        api.details['p2'] = EmbyItem(
          id: 'p2',
          name: '演员乙',
          type: 'Person',
          overview: '演员乙的生平。',
          premiereDate: DateTime.utc(1969, 11, 4),
          productionLocations: const ['美国得克萨斯州'],
        );
        api.pages = (query) => EmbyPage(
          query.personIds.contains('p2')
              ? const [
                  EmbyItem(id: 'w1', name: '作品一', type: 'Movie'),
                  EmbyItem(id: 'w2', name: '作品二', type: 'Series'),
                ]
              : const [],
          total: 2,
        );
      },
    );

    await tester.tap(find.text('演员乙'));
    await tester.pumpAndSettle();

    expect(find.text('演员乙的生平。'), findsOneWidget);
    expect(find.text('出生于 1969-11-04 · 美国得克萨斯州'), findsOneWidget);
    expect(find.text('作品一'), findsOneWidget);
    expect(find.text('2 部'), findsOneWidget);
    expect(api.queries.last.personIds, ['p2']);
    expect(api.queries.last.sortBy.first, 'ProductionYear');
    expect(api.queries.last.descending, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    final field = tester.state<EditableTextState>(find.byType(EditableText));
    expect(field.widget.focusNode.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(field.widget.focusNode.hasFocus, isFalse);

    await tester.tap(find.widgetWithText(ChoiceChip, '名称'));
    await tester.pumpAndSettle();
    expect(api.queries.last.sortBy, ['SortName']);

    await tester.tap(find.widgetWithText(ChoiceChip, '电影'));
    await tester.pumpAndSettle();
    expect(api.queries.last.includeTypes, ['Movie']);

    await tester.enterText(find.byType(TextField), ' 作品一 ');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(api.queries.last.searchTerm, '作品一');
    expect(api.queries.last.personIds, ['p2']);
  });

  testWidgets('a genre chip opens titles of that genre', (tester) async {
    final api = await _open(
      tester,
      _film,
      setup: (api) => api.pages = (query) => EmbyPage(
        query.genreIds.contains('g-scifi')
            ? const [EmbyItem(id: 'g1', name: '银翼杀手', type: 'Movie')]
            : const [],
      ),
    );

    await tester.tap(find.text('科幻'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(AppBar, '科幻'), findsOneWidget);
    expect(find.text('银翼杀手'), findsOneWidget);
    expect(api.queries.last.genreIds, ['g-scifi']);
  });

  testWidgets('a series offers its next episode and marks episodes played', (
    tester,
  ) async {
    const series = EmbyItem(
      id: 'series',
      name: '剧集甲',
      type: 'Series',
      status: 'Continuing',
      childCount: 2,
    );
    final api = await _open(
      tester,
      series,
      setup: (api) {
        api.seasonItems = const [
          EmbyItem(
            id: 'season-1',
            name: '第 1 季',
            type: 'Season',
            seasonNumber: 1,
          ),
          EmbyItem(
            id: 'season-2',
            name: '第 2 季',
            type: 'Season',
            seasonNumber: 2,
          ),
        ];
        api.episodeItems = [
          _episode('e1', 1, 1, played: true),
          _episode('e2', 1, 2, played: true),
          _episode('e3', 1, 3),
          _episode('e4', 2, 1),
        ];
        api.nextUpItems = [_episode('e3', 1, 3)];
      },
    );

    expect(find.text('剧集详情'), findsOneWidget);
    expect(find.text('连载中'), findsOneWidget);
    expect(find.text('继续观看 S1E3'), findsOneWidget);
    expect(
      Focus.of(tester.element(find.text('继续观看 S1E3'))).hasPrimaryFocus,
      isTrue,
    );
    expect(find.text('2 季 · 共 4 集'), findsOneWidget);
    expect(find.text('S1E3 · 第 3 话'), findsOneWidget);
    expect(find.text('下一集'), findsOneWidget);
    expect(find.text('S2E1 · 第 1 话'), findsNothing);

    await tester.tap(find.text('第 2 季'));
    await tester.pumpAndSettle();
    expect(find.text('S2E1 · 第 1 话'), findsOneWidget);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('S2E1 · 第 1 话'), findsNWidgets(2));
    await tester.tap(
      find.descendant(
        of: find.byType(SimpleDialog),
        matching: find.text('标为已看'),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.played, [('e4', true)]);
  });

  testWidgets(
    'a long season jumps to a range, keeps actions and resets per season',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      final api = await _open(
        tester,
        const EmbyItem(id: 'series', name: '长剧', type: 'Series'),
        television: false,
        keepSize: true,
        setup: (api) {
          api.seasonItems = const [
            EmbyItem(
              id: 'season-1',
              name: '第一季',
              type: 'Season',
              seasonNumber: 1,
            ),
            EmbyItem(
              id: 'season-2',
              name: '第二季',
              type: 'Season',
              seasonNumber: 2,
            ),
          ];
          api.episodeItems = [
            for (var i = 1; i <= 303; i++) _episode('e$i', 1, i),
            _episode('second', 2, 1),
          ];
          api.nextUpItems = [_episode('e208', 1, 208, position: 600000000)];
        },
      );
      expect(find.text('继续观看 S1E208'), findsOneWidget);
      expect(find.text('S1E208 · 第 208 话'), findsOneWidget);
      expect(find.byTooltip('更多操作'), findsNWidgets(20));
      expect(find.text('S1E1 · 第 1 话'), findsNothing);
      final range = find.text('第 201–220 集');
      await tester.ensureVisible(range);
      await tester.pumpAndSettle();
      await tester.tap(range);
      await tester.pumpAndSettle();
      final last = find.text('第 301–303 集');
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(find.byTooltip('更多操作'), findsNWidgets(3));
      expect(find.text('S1E303 · 第 303 话').hitTestable(), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip('下一页'),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byTooltip('更多操作').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.text('标为已看'),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.played, [('e303', true)]);
      expect(last, findsOneWidget);
      await tester.ensureVisible(find.text('第二季'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('第二季'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('下一页'), findsNothing);
      expect(find.text('S2E1 · 第 1 话'), findsOneWidget);
      await tester.tap(find.text('第一季'));
      await tester.pumpAndSettle();
      expect(range, findsOneWidget);
    },
  );

  testWidgets('TV remote can turn the page and focus its first episode', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    await _open(
      tester,
      const EmbyItem(id: 'series', name: '长剧', type: 'Series'),
      keepSize: true,
      setup: (api) {
        api.seasonItems = [
          for (var n = 1; n <= 8; n++)
            EmbyItem(
              id: 'season-$n',
              name: '第 $n 季',
              type: 'Season',
              seasonNumber: n,
            ),
        ];
        api.episodeItems = [
          for (var i = 1; i <= 41; i++) _episode('e$i', 1, i),
        ];
      },
    );
    Future<void> key(LogicalKeyboardKey code) async {
      await tester.sendKeyEvent(code);
      await tester.pumpAndSettle();
    }

    final range = find.text('第 1–20 集');
    // The first season sits well to the left of the centered page controls.
    Focus.of(tester.element(find.text('第 1 季'))).requestFocus();
    await tester.pumpAndSettle();
    await key(LogicalKeyboardKey.arrowDown);
    expect(Focus.of(tester.element(range)).hasPrimaryFocus, isTrue);
    await key(LogicalKeyboardKey.enter);
    expect(find.byType(AlertDialog), findsOneWidget);
    await key(LogicalKeyboardKey.arrowRight);
    await key(LogicalKeyboardKey.enter);
    expect(find.text('第 21–40 集'), findsOneWidget);
    await key(LogicalKeyboardKey.arrowRight);
    await key(LogicalKeyboardKey.enter);
    expect(find.text('第 41 集'), findsOneWidget);
    await key(LogicalKeyboardKey.arrowDown);
    expect(
      Focus.of(tester.element(find.text('S1E41 · 第 41 话'))).hasPrimaryFocus,
      isTrue,
    );
  });

  testWidgets('a season opens its series on that season', (tester) async {
    await _open(
      tester,
      const EmbyItem(
        id: 'season-2',
        name: '第 2 季',
        type: 'Season',
        seriesId: 'series',
        seasonNumber: 2,
      ),
      setup: (api) {
        api.details['series'] = const EmbyItem(
          id: 'series',
          name: '剧集甲',
          type: 'Series',
        );
        api.seasonItems = const [
          EmbyItem(
            id: 'season-1',
            name: '第 1 季',
            type: 'Season',
            seasonNumber: 1,
          ),
          EmbyItem(
            id: 'season-2',
            name: '第 2 季',
            type: 'Season',
            seasonNumber: 2,
          ),
        ];
        api.episodeItems = [_episode('e1', 1, 1), _episode('e4', 2, 1)];
      },
    );

    expect(find.text('剧集甲'), findsOneWidget);
    expect(find.text('S2E1 · 第 1 话'), findsOneWidget);
    expect(find.text('S1E1 · 第 1 话'), findsNothing);
    expect(find.text('播放 S1E1'), findsOneWidget);
  });

  testWidgets('series details fit a phone screen', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 2400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final api = _Api()
      ..details['series'] = const EmbyItem(
        id: 'series',
        name: '一部名字相当长的剧集用来检查手机上的换行',
        type: 'Series',
        status: 'Ended',
        productionYear: 2019,
        officialRating: 'TV-MA',
        communityRating: 8.1,
        overview: '简介',
        backdropImageTag: 'b',
        genreItems: [
          EmbyReference(id: 'g1', name: '剧情'),
          EmbyReference(id: 'g2', name: '悬疑'),
        ],
        people: [EmbyPerson(id: 'p', name: '演员', type: 'Actor')],
      )
      ..episodeItems = [_episode('e1', 1, 1)];
    final controller = AppController(api, _Store())
      ..loading = false
      ..account = _account
      ..accounts = [_account];
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: maokaiTheme(television: false),
        home: MediaDetailPage(
          controller: controller,
          account: _account,
          item: const EmbyItem(id: 'series', name: '剧集', type: 'Series'),
          television: false,
          onChanged: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('播放 S1E1'), findsOneWidget);
    expect(find.text('已完结'), findsOneWidget);
    expect(find.text('演职员'), findsOneWidget);
  });

  test('series target prefers next up, then progress, then unwatched', () {
    final fresh = [_episode('a', 1, 1), _episode('b', 1, 2)];
    expect(seriesTarget(fresh, null)?.label, '播放 S1E1');
    expect(seriesTarget(fresh, null)?.resume, isFalse);

    final partway = [
      _episode('a', 1, 1, played: true),
      _episode('b', 1, 2, position: 600000000),
      _episode('c', 1, 3),
    ];
    final resumed = seriesTarget(partway, null)!;
    expect(resumed.label, '继续观看 S1E2');
    expect(resumed.resume, isTrue);

    final next = seriesTarget(partway, _episode('c', 1, 3))!;
    expect(next.episode.id, 'c');
    expect(next.label, '继续观看 S1E3');

    final specials = [
      _episode('s', 0, 1),
      _episode('a', 1, 1, played: true),
      _episode('b', 1, 2),
    ];
    expect(seriesTarget(specials, null)?.episode.id, 'b');

    final finished = [
      _episode('a', 1, 1, played: true),
      _episode('b', 1, 2, played: true),
    ];
    expect(seriesTarget(finished, null)?.label, '重新观看 S1E1');
    expect(seriesTarget(const [], null), isNull);
  });

  testWidgets('an episode links to its series', (tester) async {
    final episode = _episode('e3', 1, 3);
    await _open(
      tester,
      episode,
      setup: (api) {
        api.details['series'] = const EmbyItem(
          id: 'series',
          name: '剧集甲',
          type: 'Series',
        );
        api.episodeItems = [episode];
      },
    );

    expect(find.text('单集详情'), findsOneWidget);
    expect(find.text('剧集甲 · S1E3'), findsOneWidget);
    await tester.tap(find.text('前往剧集'));
    await tester.pumpAndSettle();
    expect(find.text('剧集详情'), findsOneWidget);
  });

  testWidgets('a collection lists its titles by year', (tester) async {
    final api = await _open(
      tester,
      const EmbyItem(id: 'boxset', name: '三部曲', type: 'BoxSet'),
      setup: (api) => api.pages = (query) => EmbyPage(
        query.parentId == 'boxset'
            ? const [
                EmbyItem(id: 'm1', name: '第一部', type: 'Movie'),
                EmbyItem(id: 'm2', name: '第二部', type: 'Movie'),
              ]
            : const [],
      ),
    );

    expect(find.text('合集详情'), findsOneWidget);
    expect(find.text('合集内容'), findsOneWidget);
    expect(find.text('2 部'), findsOneWidget);
    expect(find.text('第一部'), findsOneWidget);
    expect(find.text('第二部'), findsOneWidget);
    final query = api.queries.single;
    expect(query.recursive, isFalse);
    expect(query.includeTypes, isEmpty);
    expect(query.sortBy.first, 'ProductionYear');
  });

  testWidgets('a TV shows Douban and IMDb ratings and the full facts', (
    tester,
  ) async {
    final web = FakeWeb(sites);
    final api = await _open(tester, _rated, ratings: _ratings(web));

    expect(find.text('8.7'), findsOneWidget, reason: 'the server rating stays');
    expect(find.text('9.7'), findsOneWidget);
    expect(find.text('337 万人评价'), findsOneWidget);
    expect(find.text('9.3'), findsOneWidget);
    expect(find.text('327 万人评分'), findsOneWidget);
    expect(find.text('豆瓣电影Top250 No.1'), findsOneWidget);
    expect(find.text('IMDb Top 250 #1'), findsOneWidget);

    expect(find.text('详细资料'), findsOneWidget);
    Finder inFacts(String text) => find.descendant(
      of: find.byType(DetailFactsCard),
      matching: find.text(text),
    );
    for (final (label, value) in [
      ('原名', 'The Shawshank Redemption'),
      ('又名', '月黑高飞(港) / 刺激1995(台)'),
      ('导演', '弗兰克·德拉邦特'),
      ('国家/地区', '美国'),
      ('语言', '英语'),
      ('上映日期', '1994-09-23'),
      ('加入时间', '2026-11-02'),
    ]) {
      expect(inFacts(label), findsOneWidget, reason: label);
      expect(inFacts(value), findsOneWidget, reason: label);
    }
    // A TV has no browser: it lists the IDs and none of them takes focus.
    expect(find.text('豆瓣 1292052'), findsOneWidget);
    expect(find.text('IMDb tt0111161'), findsOneWidget);
    expect(find.text('TMDb 278'), findsOneWidget);
    for (final label in ['9.7', '9.3', 'IMDb tt0111161']) {
      final ink = tester.widget<InkWell>(
        find
            .ancestor(of: find.text(label), matching: find.byType(InkWell))
            .first,
      );
      expect(ink.onTap, isNull, reason: label);
    }
    expect(Focus.of(tester.element(find.text('播放'))).hasPrimaryFocus, isTrue);

    // The remote can stop at the facts to read them, then reach the tags.
    bool inFactsCard() {
      final focus = FocusManager.instance.primaryFocus?.context;
      return focus != null &&
          find
              .ancestor(
                of: find.byElementPredicate((e) => e == focus),
                matching: find.byType(DetailFactsCard),
              )
              .evaluate()
              .isNotEmpty;
    }

    for (var press = 0; press < 4 && !inFactsCard(); press++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(inFactsCard(), isTrue, reason: 'the remote stops at the facts');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('越狱'))).hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '越狱'), findsOneWidget);
    expect(api.queries.last.tagIds, ['tag-1']);
  });

  testWidgets('on a TV, going back up shows the whole header again', (
    tester,
  ) async {
    await _open(tester, _rated, ratings: _ratings(FakeWeb(sites)));
    // A TV screen is 960 × 540 logical pixels.
    tester.view.physicalSize = const Size(960, 540);
    await tester.pumpAndSettle();
    final list = tester.state<ScrollableState>(find.byType(Scrollable).first);
    expect(Focus.of(tester.element(find.text('播放'))).hasPrimaryFocus, isTrue);

    for (var press = 0; press < 3; press++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(list.position.pixels, greaterThan(100));

    bool playFocused() =>
        find.text('播放').evaluate().isNotEmpty &&
        Focus.of(tester.element(find.text('播放'))).hasPrimaryFocus;
    for (var press = 0; press < 4 && !playFocused(); press++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
    }
    expect(Focus.of(tester.element(find.text('播放'))).hasPrimaryFocus, isTrue);
    expect(list.position.pixels, 0, reason: 'the ratings row is in view');
  });

  testWidgets('on a TV, the header comes back whole when ratings come late', (
    tester,
  ) async {
    // A TV screen, and ratings that arrive once the page has scrolled down.
    final web = _LateWeb();
    tester.view.physicalSize = const Size(960, 540);
    await _open(tester, _rated, ratings: _ratings(web), keepSize: true);
    final list = tester.state<ScrollableState>(find.byType(Scrollable).first);
    expect(find.text('9.7'), findsNothing);

    for (var press = 0; press < 3; press++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(list.position.pixels, greaterThan(100));
    web.release();
    await tester.pumpAndSettle();

    bool playFocused() =>
        find.text('播放').evaluate().isNotEmpty &&
        Focus.of(tester.element(find.text('播放'))).hasPrimaryFocus;
    for (var press = 0; press < 4 && !playFocused(); press++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
    }
    expect(playFocused(), isTrue);
    expect(find.text('9.7'), findsOneWidget);
    expect(list.position.pixels, 0);
    final title = tester.getRect(find.text('肖申克的救赎').first);
    final viewport = tester.getRect(find.byType(Scrollable).first);
    expect(
      title.top,
      greaterThanOrEqualTo(viewport.top),
      reason: 'title shown',
    );
  });

  testWidgets('on a TV, the header comes back whole from the page bottom', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 540);
    await _open(
      tester,
      _rated,
      ratings: _ratings(FakeWeb(sites)),
      keepSize: true,
      setup: (api) => api.similarItems = const [
        EmbyItem(id: 'other', name: '火星救援', type: 'Movie'),
      ],
    );
    final list = tester.state<ScrollableState>(find.byType(Scrollable).first);
    final top = tester.getRect(find.text('肖申克的救赎').first).top;

    // Down to the similar titles, far enough that the header is dropped.
    for (var press = 0; press < 8; press++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(
      find.text('肖申克的救赎', skipOffstage: false),
      findsNothing,
      reason: 'the header was dropped',
    );

    bool playFocused() =>
        find.text('播放').evaluate().isNotEmpty &&
        Focus.of(tester.element(find.text('播放'))).hasPrimaryFocus;
    var headerFrames = 0;
    for (var press = 0; press < 10 && !playFocused(); press++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        // Built beyond the screen edge counts: that is where it is rebuilt.
        if (find.text('肖申克的救赎', skipOffstage: false).evaluate().isEmpty) {
          continue;
        }
        headerFrames++;
        // A header rebuilt without its ratings would grow a frame later.
        expect(
          find.text('9.7', skipOffstage: false),
          findsOneWidget,
          reason: 'frame $frame',
        );
      }
    }
    expect(headerFrames, greaterThan(0));
    expect(playFocused(), isTrue);
    await tester.pumpAndSettle();
    expect(list.position.pixels, 0);
    expect(tester.getRect(find.text('肖申克的救赎').first).top, top);
    expect(find.text('9.7'), findsOneWidget);
  });

  testWidgets('on a phone, ratings and links open their pages', (tester) async {
    final original = UrlLauncherPlatform.instance;
    final launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    await _open(
      tester,
      _rated,
      ratings: _ratings(FakeWeb(sites)),
      television: false,
    );

    await tester.tap(find.text('9.7'));
    await tester.tap(find.text('9.3'));
    await tester.ensureVisible(find.text('TMDb'));
    await tester.tap(find.text('TMDb'));
    await tester.pumpAndSettle();
    expect(launcher.launched, [
      'https://movie.douban.com/subject/1292052/',
      'https://www.imdb.com/title/tt0111161/',
      'https://www.themoviedb.org/movie/278',
    ]);
  });

  testWidgets('a series shows Douban\'s rating of the season on screen', (
    tester,
  ) async {
    await _open(
      tester,
      const EmbyItem(
        id: 'series',
        name: '绝命毒师',
        type: 'Series',
        productionYear: 2008,
        providerIds: {'imdb': 'tt0903747'},
      ),
      ratings: _ratings(FakeWeb(sites)),
      setup: (api) {
        api.seasonItems = const [
          EmbyItem(
            id: 'season-1',
            name: '第 1 季',
            type: 'Season',
            seasonNumber: 1,
          ),
          EmbyItem(
            id: 'season-2',
            name: '第 2 季',
            type: 'Season',
            seasonNumber: 2,
          ),
        ];
        api.episodeItems = [
          _episode('e1', 1, 1, played: true),
          _episode('e4', 2, 1),
        ];
        api.nextUpItems = [_episode('e4', 2, 1)];
      },
    );

    expect(find.text('9.4'), findsOneWidget);
    expect(find.text('第 2 季 · 39.7 万人评价'), findsOneWidget);
    expect(find.text('高分经典美剧榜 No.7'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, '第 1 季'));
    await tester.pumpAndSettle();
    expect(find.text('9.2'), findsOneWidget);
    expect(find.text('第 1 季 · 39.7 万人评价'), findsOneWidget);
    expect(find.text('9.4'), findsNothing);
  });

  testWidgets('an episode shows its own IMDb rating and its season on Douban', (
    tester,
  ) async {
    final episode = EmbyItem(
      id: 'e-pilot',
      name: 'Pilot',
      type: 'Episode',
      seriesId: 'series',
      seriesName: '绝命毒师',
      seasonId: 'season-2',
      seasonNumber: 2,
      episodeNumber: 1,
      providerIds: const {'imdb': 'tt0959621'},
    );
    await _open(
      tester,
      episode,
      ratings: _ratings(FakeWeb(sites)),
      setup: (api) => api.details['series'] = const EmbyItem(
        id: 'series',
        name: '绝命毒师',
        type: 'Series',
        productionYear: 2008,
        providerIds: {'imdb': 'tt0903747'},
      ),
    );

    expect(find.text('9.1'), findsOneWidget, reason: "the episode's IMDb");
    expect(find.text('9.4'), findsOneWidget, reason: "season 2's Douban");
    expect(find.text('第 2 季 · 39.7 万人评价'), findsOneWidget);
    expect(
      find.textContaining('高分经典美剧榜'),
      findsNothing,
      reason: "a season's chart place is not the episode's",
    );
  });

  testWidgets('with the lookups turned off, nothing is asked of Douban', (
    tester,
  ) async {
    final web = FakeWeb(sites);
    await _open(tester, _rated, ratings: _ratings(web), externalRatings: false);

    expect(find.text('9.7'), findsNothing);
    expect(find.text('9.3'), findsNothing);
    expect(web.requests, isEmpty);
    expect(find.text('详细资料'), findsOneWidget);
    expect(find.text('IMDb tt0111161'), findsOneWidget);
    expect(find.text('语言'), findsNothing, reason: 'only Douban knows it');
  });

  testWidgets('pages still show when Douban and IMDb cannot be reached', (
    tester,
  ) async {
    final web = FakeWeb((url, _) => reply(url, 'busy', status: 503));
    await _open(tester, _rated, ratings: _ratings(web));

    expect(tester.takeException(), isNull);
    expect(find.text('肖申克的救赎'), findsWidgets);
    expect(find.text('8.7'), findsOneWidget);
    expect(find.text('9.7'), findsNothing);
    expect(find.text('详细资料'), findsOneWidget);
    expect(Focus.of(tester.element(find.text('播放'))).hasPrimaryFocus, isTrue);
  });

  test('runtimes round to the nearest minute', () {
    // The detail page, playlist rows and the player's 选集 panel share it.
    String seconds(int value) => runtimeLabel(value * 10000000);
    expect(seconds(90), '2 分钟');
    expect(seconds(100), '2 分钟');
    expect(seconds(60), '1 分钟');
    expect(seconds(155 * 60), '2 小时 35 分钟');
    expect(seconds(120 * 60), '2 小时');
  });

  test('stream labels describe resolution, range, size and channels', () {
    expect(
      resolutionLabel(
        const EmbyMediaStream(
          index: 0,
          type: 'Video',
          width: 3840,
          height: 1600,
        ),
      ),
      '4K',
    );
    expect(
      resolutionLabel(
        const EmbyMediaStream(
          index: 0,
          type: 'Video',
          width: 1920,
          height: 800,
        ),
      ),
      '1080p',
    );
    expect(resolutionLabelForSize(2560, 1440), '2K');
    expect(resolutionLabelForSize(1280, 720), '720p');
    expect(resolutionLabelForSize(640, 480), '480p');
    expect(resolutionLabelForSize(0, 0), isNull);
    expect(resolutionDimensionsForSize(3840, 2160), '3840×2160');
    expect(resolutionDimensionsForSize(3840, 0), isNull);
    expect(resolutionSummaryForSize(3840, 2160), '4K (3840×2160)');
    expect(resolutionSummaryForSize(1920, 804), '1080p (1920×804)');
    expect(resolutionSummaryForSize(0, 720), '720p');
    expect(resolutionSummaryForSize(null, null), isNull);
    expect(
      dynamicRangeLabel(
        const EmbyMediaStream(index: 0, type: 'Video', videoRange: 'SDR'),
      ),
      isNull,
    );
    expect(
      dynamicRangeLabel(
        const EmbyMediaStream(
          index: 0,
          type: 'Video',
          videoRange: 'HDR',
          extendedVideoType: 'Hdr10Plus',
        ),
      ),
      'HDR10+',
    );
    expect(sizeLabel(1572864000), '1.5 GB');
    expect(sizeLabel(52428800), '50.0 MB');
    expect(bitrateLabel(8500000), '8.5 Mbps');
    expect(bitrateLabel(640000), '640 kbps');
    expect(
      channelLabel(
        const EmbyMediaStream(
          index: 1,
          type: 'Audio',
          channelLayout: '5.1(side)',
        ),
      ),
      '5.1',
    );
    expect(
      channelLabel(const EmbyMediaStream(index: 1, type: 'Audio', channels: 2)),
      '立体声',
    );
    expect(languageName('jpn'), '日语');
    expect(languageName('und'), isNull);
  });

  testWidgets('detail header updates resolution across versions', (
    tester,
  ) async {
    const multiVersionFilm = EmbyItem(
      id: 'multi',
      name: '双版本影片',
      type: 'Movie',
      mediaSources: [
        EmbyMediaSource(
          id: 'uhd',
          name: '4K Remux',
          streams: [
            EmbyMediaStream(
              index: 0,
              type: 'Video',
              codec: 'hevc',
              width: 3840,
              height: 2160,
            ),
          ],
        ),
        EmbyMediaSource(
          id: 'hd',
          name: '1080p WebDL',
          streams: [
            EmbyMediaStream(
              index: 0,
              type: 'Video',
              codec: 'h264',
              width: 1920,
              height: 1080,
            ),
          ],
        ),
      ],
    );
    await _open(tester, multiVersionFilm);

    expect(find.widgetWithText(MetaPill, '4K'), findsOneWidget);
    expect(find.widgetWithText(MetaPill, '3840×2160'), findsOneWidget);

    await tester.tap(find.text('选择版本'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('1080p WebDL'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(MetaPill, '1080p'), findsOneWidget);
    expect(find.widgetWithText(MetaPill, '1920×1080'), findsOneWidget);
    expect(find.widgetWithText(MetaPill, '4K'), findsNothing);
  });

  testWidgets('episode rows show resolution when media sources include it', (
    tester,
  ) async {
    const series = EmbyItem(id: 'series-res', name: '高画质剧集', type: 'Series');
    const episodeWithRes = EmbyItem(
      id: 'ep-uhd',
      name: '第一话',
      type: 'Episode',
      seriesId: 'series-res',
      seasonId: 'season-1',
      seasonNumber: 1,
      episodeNumber: 1,
      runtimeTicks: 27000000000,
      mediaSources: [
        EmbyMediaSource(
          id: 'ep-source',
          streams: [
            EmbyMediaStream(
              index: 0,
              type: 'Video',
              width: 3840,
              height: 2160,
            ),
          ],
        ),
      ],
    );
    await _open(
      tester,
      series,
      setup: (api) {
        api.seasonItems = const [
          EmbyItem(
            id: 'season-1',
            name: '第 1 季',
            type: 'Season',
            seasonNumber: 1,
          ),
        ];
        api.episodeItems = const [episodeWithRes];
      },
    );
    expect(find.text('45 分钟 · 4K'), findsOneWidget);
  });
}
