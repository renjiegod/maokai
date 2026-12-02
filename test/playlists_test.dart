import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/playback_controller.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:maokai/ui/media_detail.dart';
import 'package:maokai/ui/navigation.dart';
import 'package:maokai/ui/play_queue.dart';
import 'package:maokai/ui/playlists_view.dart';
import 'package:maokai/ui/theme.dart';
import 'package:maokai/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

final _account = EmbyAccount(
  serverId: 'server',
  userId: 'user',
  serverName: '家庭媒体库',
  userName: 'Viewer',
  token: 'token',
  deviceId: 'device',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example.com/emby/')),
);

EmbyItem _movie(String id, String name) => EmbyItem(
  id: id,
  name: name,
  type: 'Movie',
  productionYear: 2021,
  runtimeTicks: 93000000000,
);

EmbyItem _episode(String id, int number) => EmbyItem(
  id: id,
  name: '第 $number 集',
  type: 'Episode',
  seriesName: '黑镜',
  seasonNumber: 1,
  episodeNumber: number,
  runtimeTicks: 36000000000,
);

const _missing = EmbyItem(
  id: 'missing',
  name: '还没下载的一集',
  type: 'Episode',
  seriesName: '黑镜',
  locationType: 'Virtual',
);

EmbyItem _playlist(String id, String name, {int? count}) =>
    EmbyItem(id: id, name: name, type: 'Playlist', childCount: count);

/// 沙丘 is in the list twice, and one episode has no file.
List<EmbyPlaylistEntry> _weekend() => [
  EmbyPlaylistEntry(item: _movie('m1', '沙丘'), entryId: 'e1'),
  EmbyPlaylistEntry(item: _episode('ep3', 3), entryId: 'e2'),
  const EmbyPlaylistEntry(item: _missing, entryId: 'e3'),
  EmbyPlaylistEntry(item: _movie('m2', '星际穿越'), entryId: 'e4'),
  EmbyPlaylistEntry(item: _movie('m1', '沙丘'), entryId: 'e5'),
];

List<String> _ids(Iterable<EmbyItem> items) => [
  for (final item in items) item.id,
];

class _Api extends EmbyApi {
  _Api() : super(diagnostics: DiagnosticLog());

  List<EmbyItem> lists = const [];
  final entries = <String, List<EmbyPlaylistEntry>>{};
  final details = <String, EmbyItem>{};
  final created = <({String name, List<String> itemIds})>[];
  final added = <({String playlistId, List<String> itemIds})>[];
  final removed = <({String playlistId, List<String> entryIds})>[];

  @override
  Future<List<EmbyItem>> playlists(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) async => lists;

  @override
  Future<({List<EmbyPlaylistEntry> entries, int? total})> playlistItems(
    EmbyAccount account,
    String playlistId, {
    int startIndex = 0,
    int limit = 200,
    CancelToken? cancelToken,
  }) async {
    final all = entries[playlistId] ?? const <EmbyPlaylistEntry>[];
    return (
      entries: all.skip(startIndex).take(limit).toList(),
      total: all.length,
    );
  }

  @override
  Future<String> createPlaylist(
    EmbyAccount account,
    String name, {
    List<String> itemIds = const [],
  }) async {
    created.add((name: name, itemIds: itemIds));
    lists = [...lists, _playlist('new-list', name, count: itemIds.length)];
    return 'new-list';
  }

  @override
  Future<void> addToPlaylist(
    EmbyAccount account,
    String playlistId,
    List<String> itemIds,
  ) async => added.add((playlistId: playlistId, itemIds: itemIds));

  @override
  Future<void> removeFromPlaylist(
    EmbyAccount account,
    String playlistId,
    List<String> entryIds,
  ) async {
    removed.add((playlistId: playlistId, entryIds: entryIds));
    entries[playlistId] = [
      for (final entry in entries[playlistId] ?? const <EmbyPlaylistEntry>[])
        if (!entryIds.contains(entry.entryId)) entry,
    ];
  }

  @override
  Future<EmbyItem> detail(
    EmbyAccount account,
    String itemId, {
    CancelToken? cancelToken,
  }) async =>
      details[itemId] ??
      (throw const EmbyException(EmbyErrorKind.notFound, 'missing'));

  @override
  Future<List<EmbyItem>> similar(
    EmbyAccount account,
    String itemId, {
    int limit = 16,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<List<EmbyItem>> views(
    EmbyAccount account, {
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
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> saveResumePoint(
    EmbyAccount account,
    String itemId,
    int positionTicks,
  ) async {}

  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => const [];

  @override
  Future<void> close() async {}
}

typedef _Played = ({String item, List<String> queue});

Future<_Api> _pump(
  WidgetTester tester,
  Widget Function(BrowseScope scope) page, {
  bool television = false,
  void Function(_Api api)? setup,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = television
      ? const Size(1100, 760)
      : const Size(1280, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final api = _Api();
  setup?.call(api);
  final controller =
      AppController(
          api,
          _Store(),
          preferences: ClientPreferences(MemoryPreferenceStore()),
        )
        ..loading = false
        ..account = _account
        ..accounts = [_account]
        ..externalRatings = false;
  addTearDown(controller.dispose);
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
        shortcuts: {
          ...WidgetsApp.defaultShortcuts,
          const SingleActivator(LogicalKeyboardKey.select):
              const ActivateIntent(),
        },
        home: page(scope),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

/// Whether the focused control is [finder] or inside it.
bool _focused(Finder finder) {
  final focus = FocusManager.instance.primaryFocus?.context;
  return focus != null &&
      find
          .descendant(
            of: finder,
            matching: find.byElementPredicate((element) => element == focus),
            matchRoot: true,
          )
          .evaluate()
          .isNotEmpty;
}

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(FocusCard)).first;

void main() {
  final opener = playQueue;
  final played = <_Played>[];

  setUp(() {
    played.clear();
    playQueue = (context, scope, item, queue) async =>
        played.add((item: item.id, queue: _ids(queue)));
  });
  tearDown(() => playQueue = opener);

  group('queues', () {
    test('skip what cannot play and keep the copy that was picked', () {
      final items = [for (final entry in _weekend()) entry.item];

      expect(_ids(playableQueue(items)), ['m1', 'ep3', 'm2']);
      expect(_ids(queueFrom(items, 0)), ['m1', 'ep3', 'm2']);
      // The second 沙丘 plays last, after 星际穿越.
      expect(_ids(queueFrom(items, 4)), ['ep3', 'm2', 'm1']);
    });

    test('shuffling keeps each title once and at most 100', () {
      final many = [for (var i = 0; i < 150; i++) _movie('r$i', '影片 $i')];

      final shuffled = shuffledQueue(many, math.Random(7));

      expect(shuffled, hasLength(randomPlayLimit));
      expect(_ids(shuffled).toSet(), hasLength(randomPlayLimit));
      expect(_ids(shuffled), isNot(_ids(many.take(randomPlayLimit))));
      expect(shuffledQueue(many.take(3).toList()), hasLength(3));
    });

    test('随机播放 asks for random videos with the active filters', () {
      final library = randomVideos(
        const EmbyQuery(
          parentId: 'lib',
          sortBy: ['SortName'],
          filters: {'IsUnplayed'},
          genreIds: ['g1'],
          tags: ['漫威'],
          hasSubtitles: true,
        ),
      ).parameters(startIndex: 0, limit: randomPlayLimit, fields: '');
      expect(library, containsPair('ParentId', 'lib'));
      expect(library, containsPair('IncludeItemTypes', 'Movie,Episode'));
      expect(library, containsPair('SortBy', 'Random'));
      expect(library, containsPair('Recursive', true));
      expect(library, containsPair('IsFolder', false));
      expect(library, containsPair('MediaTypes', 'Video'));
      expect(library, containsPair('Filters', 'IsUnplayed'));
      expect(library, containsPair('GenreIds', 'g1'));
      expect(library, containsPair('Tags', '漫威'));
      expect(library, containsPair('HasSubtitles', true));
      expect(library, containsPair('ExcludeLocationTypes', 'Virtual'));

      // A folder or a collection takes any video below it.
      final folder = randomVideos(folderQuery('f1'))
          .parameters(startIndex: 0, limit: randomPlayLimit, fields: '');
      expect(folder['IncludeItemTypes'], isNull);
      expect(folder, containsPair('ParentId', 'f1'));
      expect(folder, containsPair('Recursive', true));
      expect(folder, containsPair('SortBy', 'Random'));
    });

    test(
      'the player follows a playlist queue and moves on by itself',
      () async {
        final items = [for (final entry in _weekend()) entry.item];
        final api = EmbyApi(
          transport: _Transport(),
          diagnostics: DiagnosticLog(),
        );
        final engine = _Engine();
        final player = PlaybackController(
          api: api,
          store: _Store(),
          account: _account,
          engine: engine,
          item: items[1],
          queue: queueFrom(items, 1),
          originalOnly: true,
          bitrate: null,
        );
        addTearDown(() async {
          await player.close();
          player.dispose();
          api.close();
        });

        expect(_ids(player.queue), ['m1', 'ep3', 'm2']);
        expect(player.hasPrevious, isTrue);
        expect(player.nextItem?.id, 'm2');

        await player.begin(resume: false);
        expect(engine.opens, hasLength(1));
        engine.emit(EngineState.playing, const Duration(minutes: 3));
        engine.emit(EngineState.ended, const Duration(minutes: 60));
        await pumpEventQueue();
        expect(player.item.id, 'm2');
        expect(engine.opens, hasLength(2));
        expect(player.hasNext, isFalse);

        await player.moveEpisode(-1);
        expect(player.item.id, 'ep3');
        await player.moveEpisode(-1);
        expect(player.item.id, 'm1');
        expect(player.hasPrevious, isFalse);
      },
    );
  });

  testWidgets('a playlist plays in order, from a row or shuffled, and drops '
      'rows', (tester) async {
    final api = await _pump(
      tester,
      (scope) => PlaylistPage(
        scope: scope,
        playlist: _playlist('weekend', '周末片单', count: 5),
      ),
      setup: (api) => api.entries['weekend'] = _weekend(),
    );
    expect(find.text('周末片单'), findsOneWidget);
    expect(find.text('共 5 项'), findsOneWidget);
    expect(find.text('沙丘'), findsNWidgets(2));
    expect(find.text('S1E3 · 第 3 集'), findsOneWidget);

    await tester.tap(find.text('播放全部'));
    await tester.pumpAndSettle();
    expect(played.single.item, 'm1');
    expect(played.single.queue, ['m1', 'ep3', 'm2']);

    await tester.tap(find.text('沙丘').last);
    await tester.pumpAndSettle();
    expect(played.last.item, 'm1');
    expect(played.last.queue, ['ep3', 'm2', 'm1']);

    await tester.tap(find.text('星际穿越'));
    await tester.pumpAndSettle();
    expect(played.last.item, 'm2');
    expect(played.last.queue, ['m1', 'ep3', 'm2']);

    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect(played.last.queue.toSet(), {'m1', 'ep3', 'm2'});
    expect(played.last.queue, hasLength(3));
    expect(played.last.item, played.last.queue.first);
    expect(played, hasLength(4));

    await tester.tap(find.byTooltip('更多操作').at(3));
    await tester.pumpAndSettle();
    expect(find.text('从这里播放'), findsOneWidget);
    await tester.tap(find.text('移出播放列表'));
    await tester.pumpAndSettle();
    expect(find.text('把“星际穿越”移出“周末片单”？'), findsOneWidget);
    await tester.tap(find.text('移出'));
    await tester.pumpAndSettle();
    expect(api.removed.single.playlistId, 'weekend');
    expect(api.removed.single.entryIds, ['e4']);
    expect(find.text('星际穿越'), findsNothing);
    expect(find.text('已移出播放列表'), findsOneWidget);
    expect(find.text('共 4 项'), findsOneWidget);

    // The episode without a file has nothing to play.
    await tester.tap(find.byTooltip('更多操作').at(2));
    await tester.pumpAndSettle();
    expect(find.text('从这里播放'), findsNothing);
    expect(find.text('查看详情'), findsOneWidget);
  });

  testWidgets('on TV the remote reaches every playlist control, and Back '
      'closes the menu first', (tester) async {
    final api = await _pump(
      tester,
      (scope) =>
          PlaylistPage(scope: scope, playlist: _playlist('weekend', '周末片单')),
      television: true,
      setup: (api) => api.entries['weekend'] = [
        EmbyPlaylistEntry(item: _movie('m1', '沙丘'), entryId: 'e1'),
        EmbyPlaylistEntry(item: _episode('ep3', 3), entryId: 'e2'),
        EmbyPlaylistEntry(item: _movie('m2', '星际穿越'), entryId: 'e3'),
      ],
    );
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    expect(_focused(find.widgetWithText(FilledButton, '播放全部')), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(_focused(find.widgetWithText(OutlinedButton, '随机播放')), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(_focused(_row('沙丘')), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(_focused(_row('黑镜')), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(played.single.item, 'ep3');
    expect(played.single.queue, ['m1', 'ep3', 'm2']);
    expect(_focused(_row('黑镜')), isTrue, reason: 'kept after the reload');

    await press(LogicalKeyboardKey.arrowRight);
    final more = find.byTooltip('更多操作').at(1);
    expect(_focused(more), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(find.byType(SimpleDialog), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SimpleDialog), findsNothing);
    expect(find.text('播放全部'), findsOneWidget, reason: 'still on the page');
    expect(_focused(more), isTrue);

    await press(LogicalKeyboardKey.select);
    for (var i = 0; i < 3; i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    expect(_focused(find.widgetWithText(SimpleDialogOption, '移出播放列表')), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(_focused(find.widgetWithText(TextButton, '取消')), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect(api.removed.single.entryIds, ['e2']);
    expect(find.text('黑镜'), findsNothing);
    expect(
      _focused(_row('星际穿越')),
      isTrue,
      reason: 'the row that moved up takes the focus',
    );
  });

  testWidgets('the 媒体库 tab opens playlists, and a new one starts empty', (
    tester,
  ) async {
    final api = await _pump(
      tester,
      (scope) => Scaffold(
        body: LibrariesView(
          api: scope.api,
          account: scope.account,
          television: false,
          onLibrary: (_) async {},
          scope: scope,
        ),
      ),
    );

    await tester.tap(find.text('播放列表'));
    await tester.pumpAndSettle();
    expect(find.text('还没有播放列表'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '新建播放列表'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '  ');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget, reason: 'needs a name');
    await tester.enterText(find.byType(TextField), ' 周五电影夜 ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(api.created.single.name, '周五电影夜');
    expect(api.created.single.itemIds, isEmpty);
    expect(find.text('已新建播放列表“周五电影夜”'), findsOneWidget);
    expect(find.text('0 项'), findsOneWidget);

    await tester.tap(find.text('周五电影夜'));
    await tester.pumpAndSettle();
    expect(find.text('这个播放列表是空的'), findsOneWidget);
  });

  testWidgets('a detail page adds the title to a playlist or a new one', (
    tester,
  ) async {
    final film = _movie('m1', '沙丘');
    final api = await _pump(
      tester,
      (scope) => MediaDetailPage(
        controller: scope.controller,
        account: scope.account,
        item: film,
        television: true,
        onChanged: () {},
      ),
      television: true,
      setup: (api) => api
        ..details['m1'] = film
        ..lists = [
          _playlist('weekend', '周末片单', count: 5),
          _playlist('shows', '追剧', count: 12),
        ],
    );

    final add = find.widgetWithText(OutlinedButton, '加入播放列表');
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.text('12 项'), findsOneWidget);
    expect(_focused(find.widgetWithText(ListTile, '周末片单')), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(_focused(find.widgetWithText(ListTile, '追剧')), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(api.added.single.playlistId, 'shows');
    expect(api.added.single.itemIds, ['m1']);
    expect(find.text('已加入“追剧”'), findsOneWidget);

    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建播放列表'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '科幻');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(api.created.single.name, '科幻');
    expect(api.created.single.itemIds, ['m1']);
    expect(api.added, hasLength(1));
  });
}

class _Engine extends PlayerEngine {
  final _events = StreamController<PlayerSnapshot>.broadcast();
  final opens = <PlayerOpen>[];

  void emit(EngineState state, Duration position) => _events.add(
    PlayerSnapshot(
      generation: opens.last.generation,
      state: state,
      position: position,
      duration: const Duration(minutes: 60),
      seekable: true,
      firstFrame: true,
    ),
  );

  @override
  Stream<PlayerSnapshot> get snapshots => _events.stream;
  @override
  Widget surface() => const SizedBox.expand();
  @override
  Future<Map<String, Object?>> capabilities() async => const {};
  @override
  Future<void> open(PlayerOpen request) async => opens.add(request);
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<bool> seek(Duration position) async => true;
  @override
  Future<void> speed(double value) async {}
  @override
  Future<void> selectAudio(String id) async {}
  @override
  Future<void> selectSubtitle(String? id) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async => _events.close();
}

/// Answers PlaybackInfo with one direct-play source and accepts reports.
class _Transport implements EmbyTransport {
  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    if (uri.path.endsWith('/PlaybackInfo')) {
      return EmbyTransportResponse(
        statusCode: 200,
        headers: const {
          'Content-Type': ['application/json'],
        },
        body: Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'PlaySessionId': 'session',
              'MediaSources': [
                {'Id': 'source', 'SupportsDirectPlay': true},
              ],
            }),
          ),
        ),
      );
    }
    return EmbyTransportResponse(
      statusCode: 204,
      headers: const {},
      body: Uint8List(0),
    );
  }

  @override
  void close() {}
}
