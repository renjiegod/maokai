import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/downloads/download_manager.dart';
import 'package:maokai/downloads/download_models.dart';
import 'package:maokai/downloads/download_repository.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/downloads_view.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:maokai/ui/media_detail.dart';
import 'package:maokai/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

const _minute = 600000000;
const _gigabyte = 1024 * 1024 * 1024;

final _home = EmbyAccount(
  serverId: 'server',
  userId: 'user',
  serverName: '家庭媒体库',
  userName: 'Viewer',
  token: 'token',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
  deviceId: 'device',
);

Map<String, Object?> _movie(String id, String name) => {
  'Id': id,
  'Name': name,
  'Type': 'Movie',
  'ProductionYear': 2021,
  'RunTimeTicks': 120 * _minute,
  'MediaSources': [
    {'Id': 'source-$id', 'Container': 'mkv', 'Size': 4 * _gigabyte},
  ],
};

Map<String, Object?> _episode(int number, String name) => {
  'Id': 'e$number',
  'Name': name,
  'Type': 'Episode',
  'SeriesId': 'series',
  'SeriesName': '山海',
  'SeasonId': 'season-1',
  'ParentIndexNumber': 1,
  'IndexNumber': number,
  'RunTimeTicks': 45 * _minute,
  'MediaSources': [
    {'Id': 'source-e$number', 'Container': 'mp4', 'Size': _gigabyte},
  ],
};

DownloadTask _task(
  Map<String, Object?> json, {
  DownloadState state = DownloadState.completed,
  int received = 0,
  String? error,
  int order = 0,
}) {
  final item = EmbyItem.fromJson(json);
  final size = item.mediaSources.single.size;
  return DownloadTask(
    accountKey: _home.key,
    itemId: item.id,
    itemJson: offlineItemJson(item),
    state: state,
    sortOrder: order,
    createdAt: DateTime(2026, 11, 1),
    updatedAt: DateTime(2026, 11, 1, 0, order),
    totalBytes: size,
    receivedBytes: state == DownloadState.completed ? size! : received,
    error: error,
    filePath: state == DownloadState.completed ? '/missing/${item.id}' : null,
    posterPath: '/missing/${item.id}.jpg',
  )..updateSource(item.mediaSources.single);
}

class _Harness {
  _Harness(this.transport) {
    api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());
    downloads = DownloadManager(
      api: api,
      repository: repository,
      accountFor: (key) => key == _home.key ? _home : null,
      directory: () async => folder,
      observeLifecycle: false,
    );
    controller =
        AppController(
            api,
            _Store(),
            preferences: ClientPreferences(MemoryPreferenceStore()),
            downloads: downloads,
          )
          ..loading = false
          ..account = _home
          ..accounts = [_home];
  }

  final _Transport transport;
  final repository = MemoryDownloadRepository();
  final folder = Directory.systemTemp.createTempSync('maokai-ui-');
  late final EmbyApi api;
  late final DownloadManager downloads;
  late final AppController controller;

  Future<void> save(List<DownloadTask> tasks) async {
    for (final task in tasks) {
      await repository.saveDownload(task);
    }
  }

  /// Unmounts the page first, so nothing listens to the closed manager.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    folder.deleteSync(recursive: true);
  }
}

Future<void> _library(_Harness harness) => harness.save([
  _task(_episode(2, '第二集'), order: 1),
  _task(_episode(1, '第一集'), order: 2),
  _task(_movie('m1', '沙丘'), order: 3),
  _task(
    _movie('m2', '星际穿越'),
    state: DownloadState.failed,
    error: '服务器不允许这个账号下载。',
    order: 4,
  ),
  _task(
    _movie('m3', '花样年华'),
    state: DownloadState.paused,
    received: (4 * _gigabyte * 0.3).round(),
    order: 5,
  ),
]);

void _size(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

void main() {
  testWidgets('downloads show and play offline without the server', (
    tester,
  ) async {
    _size(tester, const Size(480, 1600));
    final harness = _Harness(_Transport()..offline = true);
    await _library(harness);
    await harness.repository.savePendingProgress(
      PendingProgress(
        accountKey: _home.key,
        itemId: 'e2',
        positionTicks: 12 * _minute,
        played: false,
        updatedAt: DateTime(2026, 11, 2),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: maokaiTheme(television: false),
        home: DownloadsPage(controller: harness.controller, account: _home),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('山海'), findsOneWidget);
    expect(find.text('2 集 · 2.0 GB'), findsOneWidget);
    expect(find.text('S1E1 · 第一集'), findsOneWidget);
    expect(find.text('1.0 GB · 看到 12:00'), findsOneWidget);
    expect(find.text('沙丘'), findsOneWidget);
    expect(find.textContaining('3 项 · 共 6.0 GB'), findsOneWidget);
    expect(find.text('星际穿越'), findsNothing, reason: 'not downloaded yet');
    expect(
      tester.getTopLeft(find.text('S1E1 · 第一集')).dy,
      lessThan(tester.getTopLeft(find.text('S1E2 · 第二集')).dy),
    );
    expect(harness.transport.requests, [
      'GET /emby/Users/user/Items/e2',
    ], reason: 'only the background progress sync tried the server');
    expect(harness.repository.progress, hasLength(1));

    await tester.tap(find.text('下载管理'));
    await tester.pumpAndSettle();
    expect(find.text('服务器不允许这个账号下载。'), findsOneWidget);
    expect(find.byTooltip('重试'), findsOneWidget);
    expect(find.text('已暂停 · 30%'), findsOneWidget);
    expect(find.byTooltip('继续'), findsOneWidget);
    expect(find.text('1.2 GB / 4.0 GB'), findsOneWidget);

    await tester.tap(find.text('清除已完成'));
    await tester.pumpAndSettle();
    expect(find.text('沙丘'), findsNothing, reason: 'cleared from the list');
    await tester.tap(find.text('已下载').last);
    await tester.pumpAndSettle();
    expect(find.text('沙丘'), findsOneWidget, reason: 'still downloaded');

    // The file of this test download is missing, so playing explains that.
    await tester.tap(find.byTooltip('播放').first);
    await tester.pumpAndSettle();
    expect(find.text('下载的文件已不存在，请删除后重新下载。'), findsOneWidget);
    await harness.close(tester);
  });

  testWidgets(
    'downloaded episodes page by real episode numbers even with gaps',
    (tester) async {
      _size(tester, const Size(390, 844));
      final harness = _Harness(_Transport()..offline = true);
      await harness.save([
        for (var i = 100; i <= 121; i++)
          if (i != 104) _task(_episode(i, '第$i话'), order: i),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          theme: maokaiTheme(television: false),
          home: DownloadsPage(controller: harness.controller, account: _home),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第 100–120 集'), findsOneWidget);
      expect(find.text('S1E121 · 第121话'), findsNothing);
      final more = find.text('下一页 · 第 121 集');
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(find.text('S1E121 · 第121话').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('上一页'));
      await tester.pumpAndSettle();
      expect(find.text('S1E100 · 第100话').hitTestable(), findsOneWidget);
      expect(harness.transport.requests, isEmpty);
      await harness.close(tester);
    },
  );

  testWidgets('a remote moves right from a download onto its buttons', (
    tester,
  ) async {
    _size(tester, const Size(960, 1600));
    final harness = _Harness(_Transport()..offline = true);
    await _library(harness);
    await tester.pumpWidget(
      MaterialApp(
        theme: maokaiTheme(television: true),
        home: DownloadsPage(
          controller: harness.controller,
          account: _home,
          television: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The page opens on its first title rather than on nothing.
    final first = find
        .descendant(of: find.byType(TabBarView), matching: find.byType(InkWell))
        .first;
    expect(
      FocusManager.instance.primaryFocus?.context,
      find.descendant(of: first, matching: find.byType(Focus)).evaluate().first,
    );

    /// The tooltip of the focused button, and whether it sits on [row]'s
    /// line.
    (String?, bool) focused(Finder row) {
      final node = FocusManager.instance.primaryFocus!;
      String? tooltip;
      node.context!.visitAncestorElements((element) {
        final widget = element.widget;
        if (widget is Tooltip) tooltip = widget.message;
        return tooltip == null;
      });
      final line = tester.getRect(row);
      return (
        tooltip,
        node.rect.top < line.bottom && node.rect.bottom > line.top,
      );
    }

    Future<void> right() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }

    for (final title in ['沙丘', 'S1E1 · 第一集']) {
      final row = find.text(title);
      Focus.of(tester.element(row)).requestFocus();
      await tester.pumpAndSettle();
      await right();
      expect(focused(row), ('播放', true), reason: title);
      await right();
      expect(focused(row), ('删除', true), reason: title);
    }
    await harness.close(tester);
  });

  testWidgets('the remote returns to Back when the last download is deleted', (
    tester,
  ) async {
    _size(tester, const Size(960, 540));
    final harness = _Harness(_Transport()..offline = true);
    await harness.save([_task(_movie('m1', '沙丘'))]);
    await tester.pumpWidget(
      MaterialApp(
        theme: maokaiTheme(television: true),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => DownloadsPage(
                    controller: harness.controller,
                    account: _home,
                    television: true,
                  ),
                ),
              ),
              child: const Text('打开下载'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开下载'));
    await tester.pumpAndSettle();
    for (final key in [
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.select,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
    expect(find.text('还没有下载的影片'), findsOneWidget);
    expect(
      Focus.of(tester.element(find.byType(BackButtonIcon))).hasPrimaryFocus,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('打开下载'), findsOneWidget);
    await harness.close(tester);
  });

  testWidgets('the 已下载 entry stays usable when libraries fail to load', (
    tester,
  ) async {
    _size(tester, const Size(480, 1400));
    final harness = _Harness(_Transport()..offline = true);
    await _library(harness);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appControllerProvider.overrideWithValue(harness.controller),
        ],
        child: MaterialApp(
          theme: maokaiTheme(television: false),
          home: Scaffold(
            body: LibrariesView(
              api: harness.api,
              account: _home,
              television: false,
              onLibrary: (_) async {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('载入失败'), findsOneWidget);
    expect(find.text('3 项 · 6.0 GB'), findsOneWidget);

    await tester.tap(find.text('已下载'));
    await tester.pumpAndSettle();
    expect(find.text('山海'), findsOneWidget);
    await harness.close(tester);
  });

  testWidgets('a movie page shows its download and offers the offline copy', (
    tester,
  ) async {
    _size(tester, const Size(1280, 1800));
    final transport = _Transport()..items['m1'] = _movie('m1', '沙丘');
    final harness = _Harness(transport);
    await harness.save([_task(_movie('m1', '沙丘'))]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appControllerProvider.overrideWithValue(harness.controller),
        ],
        child: MaterialApp(
          theme: maokaiTheme(television: false),
          home: MediaDetailPage(
            controller: harness.controller,
            account: _home,
            item: EmbyItem.fromJson(_movie('m1', '沙丘')),
            television: false,
            onChanged: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('已下载'));
    await tester.pumpAndSettle();
    expect(find.text('播放离线副本'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(harness.repository.rows, isEmpty);
    expect(find.text('下载'), findsOneWidget);

    await tester.tap(find.text('下载'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('下载中'), findsOneWidget);
    expect(
      harness.repository.rows.values.single['media_source_id'],
      'source-m1',
    );
    await harness.close(tester);
  });

  testWidgets(
    'UHD season budget counts only missing episodes and waits for confirmation',
    (tester) async {
      final harness = _Harness(_Transport());
      await harness.save([_task(_episode(1, '第一集'))]);
      final uhd = _home.withRoute(
        EmbyRoute(baseUri: Uri.parse('https://smart.uhdnow.com/emby/')),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SeasonDownloadButton(
              controller: harness.controller,
              account: uhd,
              episodes: [
                for (int i = 1; i <= 3; i++)
                  EmbyItem.fromJson(_episode(i, '第$i集')),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载本季'));
      await tester.pumpAndSettle();
      expect(find.text('下载本季 · 2 集'), findsOneWidget);
      expect(find.text('预计约 2.00 GB'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(harness.repository.rows, hasLength(1));
      await tester.tap(find.text('下载本季'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续下载'));
      await tester.pumpAndSettle();
      expect(harness.repository.rows, hasLength(3));
      await harness.close(tester);
    },
  );

  testWidgets('a series page downloads the episodes of the season', (
    tester,
  ) async {
    _size(tester, const Size(1280, 2400));
    final transport = _Transport()
      ..items['series'] = {
        'Id': 'series',
        'Name': '山海',
        'Type': 'Series',
        'ChildCount': 1,
      }
      ..seasons = [
        {
          'Id': 'season-1',
          'Name': '第 1 季',
          'Type': 'Season',
          'IndexNumber': 1,
          'SeriesId': 'series',
        },
      ]
      ..episodes = [
        _episode(1, '第一集'),
        _episode(2, '第二集'),
        {..._episode(3, '第三集'), 'LocationType': 'Virtual'},
        for (var i = 4; i <= 22; i++) _episode(i, '第$i集'),
      ];
    final harness = _Harness(transport);
    await harness.save([_task(_episode(1, '第一集'))]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appControllerProvider.overrideWithValue(harness.controller),
        ],
        child: MaterialApp(
          theme: maokaiTheme(television: false),
          home: MediaDetailPage(
            controller: harness.controller,
            account: _home,
            item: EmbyItem.fromJson(transport.items['series']!),
            television: false,
            onChanged: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('下载本季'));
    await tester.pumpAndSettle();
    expect(find.text('已将 20 集加入下载'), findsOneWidget);
    expect(find.text('本季下载中'), findsOneWidget);
    expect(harness.repository.rows.keys.map((key) => key.split('/').last), {
      'e1',
      'e2',
      for (var i = 4; i <= 22; i++) 'e$i',
    });
    await harness.close(tester);
  });

  testWidgets('download settings choose how many download at once', (
    tester,
  ) async {
    final harness = _Harness(_Transport());
    await _library(harness);
    await tester.pumpWidget(
      MaterialApp(
        theme: maokaiTheme(television: false),
        home: Scaffold(body: DownloadSettings(controller: harness.controller)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('2 个'), findsOneWidget);
    expect(find.text('7.2 GB'), findsOneWidget);

    await tester.tap(find.text('2 个'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('3 个').last);
    await tester.pumpAndSettle();
    expect(harness.downloads.concurrency, 3);
    expect(harness.repository.settings['download_concurrency'], '3');
    await harness.close(tester);
  });
}

class _Transport implements EmbyTransport {
  final items = <String, Map<String, Object?>>{};
  var seasons = <Map<String, Object?>>[];
  var episodes = <Map<String, Object?>>[];
  final requests = <String>[];
  bool offline = false;

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    requests.add('$method ${uri.path}');
    if (offline) {
      throw const EmbyException(EmbyErrorKind.network, '无法连接 Emby。');
    }
    final segments = uri.pathSegments;
    Object? payload = {'Items': const [], 'TotalRecordCount': 0};
    var status = 200;
    if (uri.path.contains('/Images/')) {
      status = 404;
    } else if (segments.last == 'Seasons') {
      payload = {'Items': seasons};
    } else if (segments.last == 'Episodes') {
      payload = {'Items': episodes};
    } else if (segments[segments.length - 2] == 'Items') {
      payload = items[segments.last];
      if (payload == null) status = 404;
    }
    return EmbyTransportResponse(
      statusCode: status,
      headers: const {
        'Content-Type': ['application/json'],
      },
      body: Uint8List.fromList(utf8.encode(jsonEncode(payload))),
    );
  }

  @override
  void close() {}
}

class _Store extends Fake implements EmbyStore {
  @override
  Future<String?> uhdToken(EmbyAccount account) async => null;
  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => const [];

  @override
  Future<void> close() async {}
}
