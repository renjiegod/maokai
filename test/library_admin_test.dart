import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/downloads/download_manager.dart';
import 'package:maokai/downloads/download_repository.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/admin_access.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/home_view.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:maokai/ui/media_detail.dart';
import 'package:maokai/ui/navigation.dart';
import 'package:maokai/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

EmbyAccount _user(String id, {String token = 'token'}) => EmbyAccount(
  serverId: 'server',
  userId: id,
  serverName: '家庭媒体库',
  userName: id,
  token: token,
  deviceId: 'device',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example.com/emby/')),
);

final _account = _user('admin');

const _movies = EmbyItem(
  id: 'lib-movies',
  name: '电影',
  type: 'CollectionFolder',
  collectionType: 'movies',
);

/// A view that groups several libraries; Emby cannot refresh it.
const _grouped = EmbyItem(
  id: 'view-films',
  name: '全部影片',
  type: 'UserView',
  collectionType: 'movies',
);

const _music = EmbyItem(
  id: 'lib-music',
  name: '音乐',
  type: 'CollectionFolder',
  collectionType: 'music',
);

const _film = EmbyItem(id: 'film', name: '星际旅程', type: 'Movie');

class _Api extends EmbyApi {
  _Api() : super(diagnostics: DiagnosticLog());

  bool administrator = true;
  Object? checkError;
  Object? refreshError;
  int checks = 0;
  int libraryScans = 0;
  final refreshed = <(String, EmbyRefresh)>[];

  @override
  Future<bool> isAdministrator(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) async {
    checks++;
    if (checkError case final Object error) throw error;
    return administrator;
  }

  @override
  Future<void> refreshItem(
    EmbyAccount account,
    String itemId,
    EmbyRefresh refresh, {
    CancelToken? cancelToken,
  }) async {
    if (refreshError case final Object error) throw error;
    refreshed.add((itemId, refresh));
  }

  @override
  Future<void> refreshLibraries(EmbyAccount account) async {
    if (refreshError case final Object error) throw error;
    libraryScans++;
  }

  @override
  Future<List<EmbyItem>> views(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) async => const [_movies, _grouped, _music];

  @override
  Future<List<EmbyItem>> resume(
    EmbyAccount account, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];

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
  Future<EmbyPage> browse(
    EmbyAccount account,
    EmbyQuery query, {
    int startIndex = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) async => const EmbyPage([_film], total: 1);

  @override
  Future<EmbyItem> detail(
    EmbyAccount account,
    String itemId, {
    CancelToken? cancelToken,
  }) async => _film;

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
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> close() async {}
}

/// Records requests and answers like an Emby server: the user for GETs,
/// nothing for POSTs.
class _Transport implements EmbyTransport {
  final requests = <({String method, Uri uri})>[];
  Object? policy = {'IsAdministrator': true};

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    requests.add((method: method, uri: uri));
    if (method != 'GET') {
      return EmbyTransportResponse(
        statusCode: 204,
        headers: const {},
        body: Uint8List(0),
      );
    }
    return EmbyTransportResponse(
      statusCode: 200,
      headers: const {
        'Content-Type': ['application/json'],
      },
      body: utf8.encode(
        jsonEncode({'Id': 'admin', 'Name': 'admin', 'Policy': ?policy}),
      ),
    );
  }

  @override
  void close() {}
}

Future<AppController> _controller(
  WidgetTester tester,
  _Api api, {
  required bool administrator,
  bool television = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = television
      ? const Size(1280, 720)
      : const Size(1280, 1000);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  api.administrator = administrator;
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
  return controller;
}

/// Opens [page] from a home screen, so Back has somewhere to go.
Future<void> _open(
  WidgetTester tester,
  AppController controller,
  Widget Function(BrowseScope scope) page, {
  bool television = false,
}) async {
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
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => page(scope))),
                child: const Text('打开页面'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开页面'));
  await tester.pumpAndSettle();
}

Widget _detail(BrowseScope scope) => MediaDetailPage(
  controller: scope.controller,
  account: scope.account,
  item: _film,
  television: scope.television,
  onChanged: () {},
);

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

Finder _snack(String text) =>
    find.descendant(of: find.byType(SnackBar), matching: find.text(text));

final _adminButton = find.byTooltip('媒体库管理');

/// A library card on the home page.
Finder _library(String name) =>
    find.descendant(of: find.byType(LibraryStrip), matching: find.text(name));

/// Lets the next message show instead of waiting behind this one.
Future<void> _dismissMessage(WidgetTester tester) async {
  tester
      .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
      .removeCurrentSnackBar();
  await tester.pumpAndSettle();
}

void main() {
  test('scans and refreshes send the requests Emby expects', () async {
    final transport = _Transport();
    final api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());

    expect(await api.isAdministrator(_account), isTrue);
    transport.policy = {'IsAdministrator': false};
    expect(await api.isAdministrator(_account), isFalse);
    transport.policy = null;
    expect(await api.isAdministrator(_account), isFalse);
    expect(
      transport.requests.map((request) => '${request.method} ${request.uri}'),
      everyElement('GET https://emby.example.com/emby/Users/admin'),
    );

    transport.requests.clear();
    for (final refresh in [
      EmbyRefresh.scan,
      EmbyRefresh.missing,
      const EmbyRefresh.replaceAll(),
      const EmbyRefresh.replaceAll(images: true),
    ]) {
      await api.refreshItem(_account, 'lib-movies', refresh);
    }
    await api.refreshLibraries(_account);

    expect(transport.requests.map((request) => request.method), [
      'POST',
      'POST',
      'POST',
      'POST',
      'POST',
    ]);
    expect(transport.requests.first.uri.path, '/emby/Items/lib-movies/Refresh');
    Map<String, String> query(int index) =>
        transport.requests[index].uri.queryParameters;
    expect(query(0), {
      'Recursive': 'true',
      'MetadataRefreshMode': 'Default',
      'ImageRefreshMode': 'Default',
      'ReplaceAllMetadata': 'false',
      'ReplaceAllImages': 'false',
    });
    expect(query(1), {
      'Recursive': 'true',
      'MetadataRefreshMode': 'FullRefresh',
      'ImageRefreshMode': 'FullRefresh',
      'ReplaceAllMetadata': 'false',
      'ReplaceAllImages': 'false',
    });
    expect(query(2), {
      'Recursive': 'true',
      'MetadataRefreshMode': 'FullRefresh',
      'ImageRefreshMode': 'FullRefresh',
      'ReplaceAllMetadata': 'true',
      'ReplaceAllImages': 'false',
    });
    expect(query(3)['ReplaceAllImages'], 'true');
    expect(
      transport.requests.last.uri.toString(),
      'https://emby.example.com/emby/Library/Refresh',
    );
  });

  testWidgets('administrator status is asked once per signed-in account', (
    tester,
  ) async {
    final api = _Api();
    final access = AdminAccess(api);
    var notified = 0;
    access.addListener(() => notified++);

    expect(access.allows(_account), isFalse);
    expect(
      await Future.wait([access.check(_account), access.check(_account)]),
      [true, true],
    );
    expect(await access.check(_account), isTrue);
    expect(api.checks, 1);
    expect(access.allows(_account), isTrue);
    expect(notified, 1);

    // Signing in again gives a new token, which is asked about again.
    api.administrator = false;
    final again = _user('admin', token: 'token-2');
    expect(await access.check(again), isFalse);
    expect(access.allows(again), isFalse);
    expect(api.checks, 2);

    // Failures are not remembered.
    final viewer = _user('viewer');
    api.checkError = const EmbyException(EmbyErrorKind.network, 'offline');
    expect(await access.check(viewer), isFalse);
    api.checkError = null;
    api.administrator = true;
    expect(await access.check(viewer), isTrue);
    expect(api.checks, 4);
    access.dispose();
  });

  testWidgets('the active account is checked and retried after failures', (
    tester,
  ) async {
    final api = _Api()
      ..checkError = const EmbyException(EmbyErrorKind.network, 'offline');
    final active = ValueNotifier<EmbyAccount?>(null);
    final access = AdminAccess(api);
    access.follow(active, () => active.value);
    expect(api.checks, 0);

    active.value = _account;
    await tester.pump();
    expect(api.checks, 1);
    expect(access.allows(_account), isFalse);

    const moment = Duration(milliseconds: 50);
    await tester.pump(AdminAccess.retryDelays.first - moment);
    expect(api.checks, 1);
    api.checkError = null;
    await tester.pump(moment);
    expect(api.checks, 2);
    expect(access.allows(_account), isTrue);

    final viewer = _user('viewer');
    api.administrator = false;
    active.value = viewer;
    await tester.pump();
    expect(api.checks, 3);
    expect(access.allows(viewer), isFalse);

    // Back to the first account: its answer is kept.
    active.value = _account;
    await tester.pump();
    expect(api.checks, 3);

    // A failing account stops being retried once disposed.
    api.checkError = const EmbyException(EmbyErrorKind.network, 'offline');
    active.value = _user('guest');
    await tester.pump();
    expect(api.checks, 4);
    access.dispose();
    await tester.pump(const Duration(minutes: 10));
    expect(api.checks, 4);
    active.value = _user('later');
    await tester.pump();
    expect(api.checks, 4);
    active.dispose();
  });

  testWidgets('only administrators see library and detail page maintenance', (
    tester,
  ) async {
    final api = _Api();
    final controller = await _controller(tester, api, administrator: false);
    await _open(
      tester,
      controller,
      (scope) => LibraryPage(scope: scope, library: _movies),
    );
    expect(find.text('星际旅程'), findsOneWidget);
    expect(_adminButton, findsNothing);
    await _back(tester);

    await _open(tester, controller, _detail);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('刷新元数据'), findsNothing);
    await _back(tester);

    await _open(
      tester,
      controller,
      (scope) => HomeView(
        scope: scope,
        revision: 0,
        onPlay: (_) async {},
        onLibrary: (_) async {},
      ),
    );
    await tester.longPress(_library('电影'));
    await tester.pumpAndSettle();
    expect(find.byType(SimpleDialog), findsNothing);
    expect(api.checks, 1);
  });

  testWidgets('admin status that arrives later shows the controls', (
    tester,
  ) async {
    final api = _Api()
      ..checkError = const EmbyException(EmbyErrorKind.timeout, 'slow');
    final controller = await _controller(tester, api, administrator: true);
    await _open(
      tester,
      controller,
      (scope) => LibraryPage(scope: scope, library: _movies),
    );
    expect(_adminButton, findsNothing);

    api.checkError = null;
    await controller.administrators.check(_account);
    await tester.pumpAndSettle();
    expect(_adminButton, findsOneWidget);
  });

  testWidgets('the library menu scans and refreshes the library', (
    tester,
  ) async {
    final api = _Api();
    final controller = await _controller(tester, api, administrator: true);
    await _open(
      tester,
      controller,
      (scope) => LibraryPage(scope: scope, library: _movies),
    );

    Future<void> choose(String option) async {
      await tester.tap(_adminButton);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SimpleDialog, '电影'), findsOneWidget);
      await tester.tap(find.text(option));
      await tester.pumpAndSettle();
    }

    await choose('扫描媒体库文件');
    expect(api.refreshed, [('lib-movies', EmbyRefresh.scan)]);
    expect(_snack('已开始扫描「电影」，Emby 会在后台完成'), findsOneWidget);
    await _dismissMessage(tester);

    await choose('刷新元数据');
    expect(find.text('补全缺失'), findsOneWidget);
    await tester.tap(find.text('补全缺失'));
    await tester.pumpAndSettle();
    expect(api.refreshed.last, ('lib-movies', EmbyRefresh.missing));
    expect(_snack('已开始补全「电影」的元数据，Emby 会在后台完成'), findsOneWidget);
    await _dismissMessage(tester);

    // Replacing everything asks first; cancelling sends nothing.
    await choose('刷新元数据');
    await tester.tap(find.text('全部替换'));
    await tester.pumpAndSettle();
    expect(find.text('全部替换元数据'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(api.refreshed, hasLength(2));

    await choose('刷新元数据');
    await tester.tap(find.text('全部替换'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同时替换图片'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '全部替换'));
    await tester.pumpAndSettle();
    expect(api.refreshed.last, (
      'lib-movies',
      const EmbyRefresh.replaceAll(images: true),
    ));
    expect(_snack('已开始替换「电影」的元数据，Emby 会在后台完成'), findsOneWidget);
    await _dismissMessage(tester);

    await choose('扫描所有媒体库');
    expect(api.libraryScans, 1);
    expect(_snack('已开始扫描所有媒体库，Emby 会在后台完成'), findsOneWidget);
    await _dismissMessage(tester);

    api.refreshError = const EmbyException(
      EmbyErrorKind.forbidden,
      'Emby 账号没有执行此操作的权限。',
    );
    await choose('扫描媒体库文件');
    expect(_snack('Emby 账号没有执行此操作的权限。'), findsOneWidget);
    await _dismissMessage(tester);
    expect(api.refreshed, hasLength(3));
  });

  testWidgets('home library cards open the menu on long-press', (tester) async {
    final api = _Api();
    final controller = await _controller(tester, api, administrator: true);
    await _open(
      tester,
      controller,
      (scope) => HomeView(
        scope: scope,
        revision: 0,
        onPlay: (_) async {},
        onLibrary: (_) async {},
      ),
    );

    // A view grouping several libraries cannot be refreshed itself.
    await tester.longPress(_library('全部影片'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SimpleDialog, '全部影片'), findsOneWidget);
    expect(find.text('扫描媒体库文件'), findsNothing);
    expect(find.text('刷新元数据'), findsNothing);
    expect(find.text('未刮削条目'), findsOneWidget);
    await tester.tap(find.text('扫描所有媒体库'));
    await tester.pumpAndSettle();
    expect(api.libraryScans, 1);

    // Only movie and series libraries list unscraped items.
    await tester.longPress(_library('音乐'));
    await tester.pumpAndSettle();
    expect(find.text('扫描媒体库文件'), findsOneWidget);
    expect(find.text('未刮削条目'), findsNothing);
    await _back(tester);
    expect(find.byType(SimpleDialog), findsNothing);

    await tester.longPress(_library('电影'));
    await tester.pumpAndSettle();
    expect(find.text('未刮削条目'), findsOneWidget);
    await tester.tap(find.text('扫描媒体库文件'));
    await tester.pumpAndSettle();
    expect(api.refreshed, [('lib-movies', EmbyRefresh.scan)]);
  });

  testWidgets('the detail page refreshes the item it shows', (tester) async {
    final api = _Api();
    final controller = await _controller(tester, api, administrator: true);
    await _open(tester, controller, _detail);

    await tester.tap(find.text('刷新元数据'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('补全缺失'));
    await tester.pumpAndSettle();
    expect(api.refreshed, [('film', EmbyRefresh.missing)]);
    expect(_snack('已开始补全「星际旅程」的元数据，Emby 会在后台完成'), findsOneWidget);
    await _dismissMessage(tester);

    await tester.tap(find.text('刷新元数据'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部替换'));
    await tester.pumpAndSettle();
    expect(find.textContaining('重新下载「星际旅程」的全部资料'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '全部替换'));
    await tester.pumpAndSettle();
    expect(api.refreshed.last, ('film', const EmbyRefresh.replaceAll()));
  });

  testWidgets('TV remote reaches the detail refresh and Back closes dialogs', (
    tester,
  ) async {
    final api = _Api();
    final controller = await _controller(
      tester,
      api,
      administrator: true,
      television: true,
    );
    // A TV's logical size, where the actions wrap onto a second line.
    tester.view.physicalSize = const Size(960, 540);
    await _open(tester, controller, _detail, television: true);
    final button = find.text('刷新元数据');
    expect(
      tester.getTopLeft(button).dy,
      greaterThan(tester.getBottomLeft(find.text('播放')).dy),
    );
    expect(_focused(tester, find.text('播放')), isTrue);
    // Right goes through the actions in reading order, onto the second
    // line, and stops after the last.
    for (var presses = 0; presses < 8; presses++) {
      if (_focused(tester, button)) break;
      await _press(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(_focused(tester, button), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focused(tester, button), isTrue);

    await _press(tester, LogicalKeyboardKey.select);
    expect(_focused(tester, find.text('补全缺失')), isTrue);
    await _back(tester);
    expect(find.byType(SimpleDialog), findsNothing);
    expect(find.text('影片详情'), findsOneWidget);
    expect(_focused(tester, button), isTrue);

    // 全部替换 waits on 取消 and Back cancels it.
    await _press(tester, LogicalKeyboardKey.select);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(_focused(tester, find.text('取消')), isTrue);
    await _back(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(api.refreshed, isEmpty);
    expect(find.text('影片详情'), findsOneWidget);

    await _press(tester, LogicalKeyboardKey.select);
    await _press(tester, LogicalKeyboardKey.select);
    expect(api.refreshed, [('film', EmbyRefresh.missing)]);
    expect(_focused(tester, button), isTrue);

    await _back(tester);
    expect(find.text('影片详情'), findsNothing);
    expect(find.text('打开页面'), findsOneWidget);
  });

  testWidgets('TV remote opens the library menu and Back closes it first', (
    tester,
  ) async {
    final api = _Api();
    final controller = await _controller(
      tester,
      api,
      administrator: true,
      television: true,
    );
    await _open(
      tester,
      controller,
      (scope) => LibraryPage(scope: scope, library: _movies),
      television: true,
    );
    final admin = find.byIcon(Icons.admin_panel_settings_outlined);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    for (var presses = 0; presses < 6; presses++) {
      if (_focused(tester, admin)) break;
      await _press(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(_focused(tester, admin), isTrue);

    await _press(tester, LogicalKeyboardKey.select);
    expect(_focused(tester, find.text('扫描媒体库文件')), isTrue);
    await _back(tester);
    expect(find.byType(SimpleDialog), findsNothing);
    expect(find.widgetWithText(AppBar, '电影'), findsOneWidget);
    expect(_focused(tester, admin), isTrue);

    await _press(tester, LogicalKeyboardKey.select);
    await _press(tester, LogicalKeyboardKey.select);
    expect(api.refreshed, [('lib-movies', EmbyRefresh.scan)]);

    await _back(tester);
    expect(find.text('打开页面'), findsOneWidget);
  });

  testWidgets('the remote menu key opens the menu on a home library card', (
    tester,
  ) async {
    final api = _Api();
    final controller = await _controller(
      tester,
      api,
      administrator: true,
      television: true,
    );
    await _open(
      tester,
      controller,
      (scope) => HomeView(
        scope: scope,
        revision: 0,
        onPlay: (_) async {},
        onLibrary: (_) async {},
      ),
      television: true,
    );
    final card = _library('电影');
    await tester.ensureVisible(card);
    Focus.of(tester.element(card)).requestFocus();
    await tester.pumpAndSettle();
    await _press(tester, LogicalKeyboardKey.contextMenu);
    expect(_focused(tester, find.text('扫描媒体库文件')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('未刮削条目')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('扫描所有媒体库')), isTrue);
    await _press(tester, LogicalKeyboardKey.select);
    expect(api.libraryScans, 1);
    expect(_focused(tester, card), isTrue);
  });
}
