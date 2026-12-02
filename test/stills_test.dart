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
import 'package:maokai/ui/media_detail.dart';
import 'package:maokai/ui/stills_view.dart';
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

/// A 1×1 PNG, so images decode like real artwork.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

final _film = EmbyItem.fromJson({
  'Id': 'film',
  'Name': '星际旅程',
  'Type': 'Movie',
  'BackdropImageTags': ['b0', 'b1'],
  'ImageTags': {'Primary': 'p', 'Thumb': 't'},
});

typedef _Request = ({String itemId, String type, int index, int width});

class _Api extends EmbyApi {
  _Api() : super(diagnostics: DiagnosticLog());

  final details = <String, EmbyItem>{};
  final requests = <_Request>[];
  final images = <String, Uint8List>{};

  /// Holds back full-size images until completed.
  Completer<void>? fullGate;

  Uint8List bytes(String itemId, String type, int index, int width) =>
      images.putIfAbsent(
        '$itemId/$type/$index@$width',
        () => Uint8List.fromList(_png),
      );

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
  Future<List<EmbyItem>> nextUp(
    EmbyAccount account, {
    String? seriesId,
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<List<EmbyItem>> seasons(
    EmbyAccount account,
    String seriesId, {
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<List<EmbyItem>> episodes(
    EmbyAccount account,
    String seriesId, {
    String? seasonId,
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

  @override
  Future<Uint8List?> indexedImage(
    EmbyAccount account,
    String itemId, {
    required String type,
    required int index,
    required String tag,
    int width = 640,
    CancelToken? cancelToken,
  }) async {
    requests.add((itemId: itemId, type: type, index: index, width: width));
    if (width > StillsShelf.previewWidth) await fullGate?.future;
    return bytes(itemId, type, index, width);
  }
}

class _Store extends Fake implements EmbyStore {
  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async => null;

  @override
  Future<void> close() async {}
}

Future<_Api> _open(
  WidgetTester tester,
  EmbyItem item, {
  required bool television,
  Size size = const Size(1280, 2400),
  void Function(_Api api)? setup,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final api = _Api()..details[item.id] = item;
  setup?.call(api);
  final controller =
      AppController(
          api,
          _Store(),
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
                    builder: (_) => MediaDetailPage(
                      controller: controller,
                      account: _account,
                      item: item,
                      television: television,
                      onChanged: () {},
                    ),
                  ),
                ),
                child: const Text('打开详情'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开详情'));
  await tester.pumpAndSettle();
  return api;
}

Finder _still(int number, int count) => find.byWidgetPredicate(
  (widget) => widget is FocusCard && widget.label == '剧照 $number / $count',
);

FocusNode _focusOf(WidgetTester tester, Finder card) =>
    tester.widget<FocusCard>(card).focusNode!;

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Iterable<Uint8List> _viewerImages(WidgetTester tester) => tester
    .widgetList<Image>(
      find.descendant(
        of: find.byType(StillsViewer),
        matching: find.byType(Image),
      ),
    )
    .map((image) => (image.image as MemoryImage).bytes);

void main() {
  test('stills are the item\'s own backdrops, thumb and screenshots', () {
    final item = EmbyItem.fromJson({
      'Id': 'film',
      'Type': 'Movie',
      'BackdropImageTags': ['b0', 'b1', 'b2'],
      'ImageTags': {'Primary': 'p', 'Thumb': 't', 'Logo': 'l'},
      'ScreenshotImageTags': ['s0'],
      'ParentBackdropItemId': 'series',
      'ParentBackdropImageTags': ['pb'],
    });
    expect(item.backdropImageTag, 'b0');
    expect(item.backdropImageTags, ['b0', 'b1', 'b2']);
    expect(item.screenshotImageTags, ['s0']);
    expect(
      [
        for (final still in itemStills(item))
          '${still.itemId}/${still.type}/${still.index}:${still.tag}',
      ],
      [
        'film/Backdrop/0:b0',
        'film/Backdrop/1:b1',
        'film/Backdrop/2:b2',
        'film/Thumb/0:t',
        'film/Screenshot/0:s0',
      ],
    );

    // An episode that only shows its series' backdrop has no stills.
    final episode = EmbyItem.fromJson({
      'Id': 'e1',
      'Type': 'Episode',
      'ImageTags': {'Primary': 'still'},
      'ParentBackdropItemId': 'series',
      'ParentBackdropImageTags': ['pb'],
    });
    expect(itemStills(episode), isEmpty);
  });

  test('indexed images ask for that image by type, index and tag', () async {
    final requested = <Uri>[];
    final api = EmbyApi(
      transport: _ImageTransport(requested),
      diagnostics: DiagnosticLog(),
    );
    addTearDown(api.close);
    final bytes = await api.indexedImage(
      _account,
      'film',
      type: 'Backdrop',
      index: 2,
      tag: 'b2',
      width: 1920,
    );
    expect(bytes, isNotNull);
    expect(requested.single.path, '/emby/Items/film/Images/Backdrop/2');
    expect(requested.single.queryParameters, {
      'MaxWidth': '1920',
      'Quality': '88',
      'Tag': 'b2',
    });
    // The same size again comes from memory.
    await api.indexedImage(
      _account,
      'film',
      type: 'Backdrop',
      index: 2,
      tag: 'b2',
      width: 1920,
    );
    expect(requested, hasLength(1));
  });

  testWidgets('movie, series and season pages show their stills', (
    tester,
  ) async {
    await _open(tester, _film, television: false);
    expect(find.text('剧照'), findsOneWidget);
    expect(find.text('3 张'), findsOneWidget);
    expect(_still(1, 3), findsOneWidget);
    expect(_still(3, 3), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    final series = EmbyItem.fromJson({
      'Id': 'series',
      'Name': '剧集甲',
      'Type': 'Series',
      'BackdropImageTags': ['s0', 's1', 's2', 's3'],
    });
    await _open(
      tester,
      const EmbyItem(
        id: 'season-1',
        name: '第 1 季',
        type: 'Season',
        seriesId: 'series',
      ),
      television: false,
      setup: (api) => api.details['series'] = series,
    );
    expect(find.text('剧集甲'), findsOneWidget);
    expect(find.text('4 张'), findsOneWidget);
  });

  testWidgets('pages without stills of their own show no row', (tester) async {
    await _open(
      tester,
      EmbyItem.fromJson({
        'Id': 'e1',
        'Name': '第一集',
        'Type': 'Episode',
        'ImageTags': {'Primary': 'still'},
        'ParentBackdropItemId': 'series',
        'ParentBackdropImageTags': ['pb'],
      }),
      television: false,
    );
    expect(find.text('单集详情'), findsOneWidget);
    expect(find.text('剧照'), findsNothing);
  });

  testWidgets(
    'TV remote turns stills with left and right and Back closes only the viewer',
    (tester) async {
      final api = await _open(
        tester,
        _film,
        television: true,
        size: const Size(1100, 2400),
      );
      final first = _still(1, 3);
      await tester.ensureVisible(first);
      _focusOf(tester, first).requestFocus();
      await tester.pumpAndSettle();
      await _press(tester, LogicalKeyboardKey.select);

      expect(find.byType(StillsViewer), findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.byTooltip('关闭'), findsNothing, reason: 'Back closes on TV');

      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(find.text('2 / 3'), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(find.text('3 / 3'), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(find.text('3 / 3'), findsOneWidget, reason: 'stops at the end');
      await _press(tester, LogicalKeyboardKey.arrowLeft);
      expect(find.text('2 / 3'), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.arrowUp);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(find.text('2 / 3'), findsOneWidget);
      expect(
        api.requests.where((request) => request.width == 1920),
        isNotEmpty,
        reason: 'TV loads full HD stills',
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(StillsViewer), findsNothing);
      expect(find.text('影片详情'), findsOneWidget);
      expect(
        _focusOf(tester, _still(2, 3)).hasPrimaryFocus,
        isTrue,
        reason: 'focus follows the still the viewer closed on',
      );

      // The next Back leaves the detail page.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('影片详情'), findsNothing);
      expect(find.text('打开详情'), findsOneWidget);
    },
  );

  testWidgets('a phone swipes between stills and zooms with a double tap', (
    tester,
  ) async {
    await _open(tester, _film, television: false, size: const Size(390, 2400));
    final first = _still(1, 3);
    await tester.ensureVisible(first);
    await tester.pumpAndSettle();
    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.byTooltip('下一张'), findsNothing, reason: 'phones swipe');

    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);

    final page = find.descendant(
      of: find.byType(StillsViewer),
      matching: find.byType(InteractiveViewer),
    );
    Future<void> doubleTap() async {
      await tester.tap(page.first);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(page.first);
      await tester.pumpAndSettle();
    }

    double scale() => tester
        .widget<InteractiveViewer>(page.first)
        .transformationController!
        .value
        .getMaxScaleOnAxis();

    await doubleTap();
    expect(scale(), greaterThan(1));
    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget, reason: 'a zoomed still pans');

    await doubleTap();
    expect(scale(), 1);
    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(StillsViewer), findsNothing);
    expect(find.text('影片详情'), findsOneWidget);
  });

  testWidgets('the keyboard and arrow buttons work on a computer', (
    tester,
  ) async {
    await _open(tester, _film, television: false, size: const Size(1280, 900));
    final first = _still(1, 3);
    await tester.ensureVisible(first);
    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('上一张'), findsNothing);

    await tester.tap(find.byTooltip('下一张'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('3 / 3'), findsOneWidget);
    expect(find.byTooltip('下一张'), findsNothing);
    await tester.tap(find.byTooltip('上一张'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);

    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.byType(StillsViewer), findsNothing);
    expect(find.text('影片详情'), findsOneWidget);
  });

  testWidgets('the viewer shows the small still until the full one loads', (
    tester,
  ) async {
    final gate = Completer<void>();
    final api = await _open(
      tester,
      _film,
      television: false,
      size: const Size(1280, 900),
      setup: (api) => api.fullGate = gate,
    );
    final first = _still(1, 3);
    await tester.ensureVisible(first);
    await tester.tap(first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final preview = api.bytes('film', 'Backdrop', 0, StillsShelf.previewWidth);
    final full = api.bytes('film', 'Backdrop', 0, 1920);
    expect(
      api.requests.where((request) => request.index == 0).map((r) => r.width),
      containsAllInOrder([StillsShelf.previewWidth, 1920]),
    );
    expect(_viewerImages(tester), contains(same(preview)));
    expect(_viewerImages(tester), isNot(contains(same(full))));
    expect(find.bySemanticsLabel('正在载入原图'), findsWidgets);

    gate.complete();
    await tester.pumpAndSettle();
    expect(_viewerImages(tester), contains(same(full)));
    expect(_viewerImages(tester), isNot(contains(same(preview))));
    expect(find.bySemanticsLabel('正在载入原图'), findsNothing);
  });
}

class _ImageTransport implements EmbyTransport {
  _ImageTransport(this.requested);

  final List<Uri> requested;

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    requested.add(uri);
    return EmbyTransportResponse(
      statusCode: 200,
      headers: const {
        'Content-Type': ['image/png'],
      },
      body: Uint8List.fromList(_png),
    );
  }

  @override
  void close() {}
}
