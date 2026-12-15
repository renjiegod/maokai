import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/navigation.dart';
import 'package:maokai/ui/play_queue.dart';
import 'package:maokai/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

/// Fakes shared by the playlist, random play, filter and library display
/// tests.
final libraryAccount = EmbyAccount(
  serverId: 'server',
  userId: 'user',
  serverName: '家庭媒体库',
  userName: 'Viewer',
  token: 'token',
  deviceId: 'device',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example.com/emby/')),
);

EmbyItem fakeMovie(String id, String name) => EmbyItem(
  id: id,
  name: name,
  type: 'Movie',
  productionYear: 2021,
  runtimeTicks: 93000000000,
);

EmbyItem fakeEpisode(String id, int number) => EmbyItem(
  id: id,
  name: '第 $number 集',
  type: 'Episode',
  seriesName: '黑镜',
  seasonNumber: 1,
  episodeNumber: number,
  runtimeTicks: 36000000000,
);

EmbyItem fakePlaylist(String id, String name, {int? count}) =>
    EmbyItem(id: id, name: name, type: 'Playlist', childCount: count);

EmbyItem fakeLibrary(String id, String name, String? kind) => EmbyItem(
  id: id,
  name: name,
  type: 'CollectionFolder',
  collectionType: kind,
);

List<String> itemIds(Iterable<EmbyItem> items) => [
  for (final item in items) item.id,
];

typedef BrowseCall = ({EmbyQuery query, int startIndex, int limit});

class LibraryApi extends EmbyApi {
  LibraryApi() : super(diagnostics: DiagnosticLog());

  List<EmbyItem> lists = const [];
  final entries = <String, List<EmbyPlaylistEntry>>{};
  final details = <String, EmbyItem>{};
  final created = <({String name, List<String> itemIds})>[];
  final added = <({String playlistId, List<String> itemIds})>[];
  final removed = <({String playlistId, List<String> entryIds})>[];

  List<EmbyItem> libraries = const [];
  final latestByLibrary = <String?, List<EmbyItem>>{};
  List<EmbyItem> resumeItems = const [];
  List<EmbyItem> nextUpItems = const [];

  final browsed = <BrowseCall>[];
  EmbyPage Function(EmbyQuery query) onBrowse = (_) => const EmbyPage([]);

  List<String> tagNames = const [];
  List<String> ratingNames = const [];
  Object? tagError;
  final tagQueries = <({String? parentId, List<String> includeTypes})>[];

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
    lists = [...lists, fakePlaylist('new-list', name, count: itemIds.length)];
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
  Future<EmbyPage> browse(
    EmbyAccount account,
    EmbyQuery query, {
    int startIndex = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) async {
    browsed.add((query: query, startIndex: startIndex, limit: limit));
    return onBrowse(query);
  }

  /// The last request that asked for random videos.
  BrowseCall get randomCall => browsed.lastWhere(
    (call) => call.query.isRandom && call.query.isFolder == false,
  );

  /// The query parameters of [randomCall].
  Map<String, Object?> get randomRequest =>
      randomCall.query.parameters(startIndex: 0, limit: 0, fields: '');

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
  }) async => libraries;

  @override
  Future<List<EmbyItem>> latest(
    EmbyAccount account, {
    String? parentId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => latestByLibrary[parentId] ?? const [];

  @override
  Future<List<EmbyItem>> resume(
    EmbyAccount account, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => resumeItems;

  @override
  Future<List<EmbyItem>> nextUp(
    EmbyAccount account, {
    String? seriesId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => nextUpItems;

  @override
  Future<List<EmbyItem>> genres(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) async => const [EmbyItem(id: 'g-scifi', name: '科幻', type: 'Genre')];

  @override
  Future<List<int>> years(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) async => const [2024, 2021];

  @override
  Future<List<String>> tags(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) async {
    tagQueries.add((parentId: parentId, includeTypes: includeTypes));
    if (tagError case final Object error) throw error;
    return tagNames;
  }

  @override
  Future<List<String>> officialRatings(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) async {
    if (tagError case final Object error) throw error;
    return ratingNames;
  }

  @override
  Future<Uint8List?> image(
    EmbyAccount account,
    EmbyItem item, {
    String type = 'Primary',
    int width = 320,
    CancelToken? cancelToken,
  }) async => null;
}

class LibraryStore extends Fake implements EmbyStore {
  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> saveWatchEntry(EmbyAccount account, WatchEntry entry) async {}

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

typedef PlayedQueue = ({String item, List<String> queue});

/// Records what 播放全部 and 随机播放 would open instead of the player.
List<PlayedQueue> recordPlayedQueues() {
  final opener = playQueue;
  final played = <PlayedQueue>[];
  setUp(() {
    played.clear();
    playQueue = (context, scope, item, queue) async =>
        played.add((item: item.id, queue: itemIds(queue)));
  });
  tearDown(() => playQueue = opener);
  return played;
}

AppController libraryController(
  LibraryApi api, {
  ClientPreferences? preferences,
}) {
  final controller =
      AppController(
          api,
          LibraryStore(),
          preferences:
              preferences ?? ClientPreferences(MemoryPreferenceStore()),
        )
        ..loading = false
        ..account = libraryAccount
        ..accounts = [libraryAccount]
        ..externalRatings = false;
  addTearDown(controller.dispose);
  return controller;
}

/// Sizes the test view like a TV (1100×760) or a desktop window.
void sizeView(WidgetTester tester, {bool television = false, Size? size}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize =
      size ?? (television ? const Size(1100, 760) : const Size(1280, 900));
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

/// Shows [page] like the app does, with the remote's select key working.
Future<void> pumpLibraryApp(
  WidgetTester tester,
  AppController controller,
  Widget page, {
  bool television = false,
}) async {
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
        home: page,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Builds [page] for a fresh [LibraryApi] and shows it.
Future<LibraryApi> pumpScope(
  WidgetTester tester,
  Widget Function(BrowseScope scope) page, {
  bool television = false,
  Size? size,
  void Function(LibraryApi api)? setup,
  ClientPreferences? preferences,
}) async {
  sizeView(tester, television: television, size: size);
  final api = LibraryApi();
  setup?.call(api);
  final controller = libraryController(api, preferences: preferences);
  final scope = BrowseScope(
    controller: controller,
    account: libraryAccount,
    television: television,
  );
  await pumpLibraryApp(tester, controller, page(scope), television: television);
  return api;
}

Future<void> pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

/// Whether the focused control is [finder] or inside it.
bool isFocused(Finder finder) {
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
