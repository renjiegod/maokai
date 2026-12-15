import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/bif.dart';
import 'package:maokai/playback/direct_media.dart';
import 'package:maokai/playback/playback_controller.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/player_panels.dart';
import 'package:maokai/playback/seek_preview.dart';
import 'package:maokai/playback/seek_thumbnails.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:material_ui/material_ui.dart';

/// 16×9 JPEG stills, red and blue.
final red = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcgLikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYVFSZPNS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0//wAARCAAJABADASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAX/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAABQb/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCMANWz/9k=',
);
final blue = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcgLikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYVFSZPNS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0//wAARCAAJABADASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAb/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAABQb/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCbAWI9/9k=',
);

/// A BIF file laid out the way Emby writes one: frame N at N × [interval]
/// milliseconds unless [times] says otherwise.
Uint8List bif(
  List<Uint8List> frames, {
  int interval = 10000,
  List<int>? times,
  int version = 0,
}) {
  final header = ByteData(64)
    ..setUint32(8, version, Endian.little)
    ..setUint32(12, frames.length, Endian.little)
    ..setUint32(16, interval, Endian.little);
  final magic = [0x89, 0x42, 0x49, 0x46, 0x0d, 0x0a, 0x1a, 0x0a];
  for (final (i, byte) in magic.indexed) {
    header.setUint8(i, byte);
  }
  final index = ByteData((frames.length + 1) * 8);
  var offset = 64 + index.lengthInBytes;
  for (final (i, frame) in frames.indexed) {
    index
      ..setUint32(i * 8, times?[i] ?? i, Endian.little)
      ..setUint32(i * 8 + 4, offset, Endian.little);
    offset += frame.length;
  }
  index
    ..setUint32(frames.length * 8, 0xffffffff, Endian.little)
    ..setUint32(frames.length * 8 + 4, offset, Endian.little);
  return (BytesBuilder()
        ..add(header.buffer.asUint8List())
        ..add(index.buffer.asUint8List())
        ..add([for (final frame in frames) ...frame]))
      .toBytes();
}

final account = EmbyAccount(
  serverId: 'server',
  userId: 'user',
  serverName: 'Emby',
  userName: 'Viewer',
  token: 'test-only-token',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
  deviceId: 'device',
);

const _minute = 600000000;

EmbyItem episode(int number) => EmbyItem(
  id: 'episode-$number',
  name: '第$number集',
  type: 'Episode',
  runtimeTicks: 24 * _minute,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BIF files', () {
    test('read frames and times, and find the frame nearest a position', () {
      final file = BifFile.parse(bif([red, blue, red]));
      expect(file.length, 3);
      expect(file.time(2), const Duration(seconds: 20));
      expect(file.frame(1), blue);
      expect(file.byteLength, 64 + 4 * 8 + red.length * 2 + blue.length);

      expect(file.nearest(Duration.zero), 0);
      expect(file.nearest(const Duration(seconds: -3)), 0);
      expect(file.nearest(const Duration(seconds: 4)), 0);
      // Halfway between two frames goes to the earlier one.
      expect(file.nearest(const Duration(seconds: 5)), 0);
      expect(file.nearest(const Duration(milliseconds: 5001)), 1);
      expect(file.nearest(const Duration(seconds: 10)), 1);
      expect(file.nearest(const Duration(seconds: 19)), 2);
      expect(file.nearest(const Duration(hours: 2)), 2);
    });

    test('a zero multiplier counts seconds, other ones milliseconds', () {
      final seconds = BifFile.parse(
        bif([red, blue], interval: 0, times: [0, 7]),
      );
      expect(seconds.time(1), const Duration(seconds: 7));
      final uneven = BifFile.parse(
        bif([red, blue, red], interval: 1, times: [0, 2500, 9000]),
      );
      expect(uneven.nearest(const Duration(milliseconds: 5750)), 1);
      expect(uneven.nearest(const Duration(milliseconds: 5751)), 2);
    });

    test('an empty file has no frames', () {
      final file = BifFile.parse(bif(const []));
      expect(file.isEmpty, isTrue);
      expect(file.nearest(const Duration(seconds: 30)), -1);
    });

    test('truncated files, other formats and broken indexes are rejected', () {
      final whole = bif([red, blue]);
      for (final broken in [
        Uint8List(0),
        whole.sublist(0, 40), // header
        whole.sublist(0, 80), // index
        whole.sublist(0, whole.length - 1), // last frame
        Uint8List.fromList(whole)..[1] = 0x50, // magic
        bif([red], version: 1),
        bif([red, blue], times: [3, 1]),
        bif([red, Uint8List(0), blue]), // empty frame
      ]) {
        expect(() => BifFile.parse(broken), throwsFormatException);
      }
      // An index that claims more frames than the file holds.
      final overcounted = Uint8List.fromList(whole);
      ByteData.sublistView(overcounted).setUint32(12, 400, Endian.little);
      expect(() => BifFile.parse(overcounted), throwsFormatException);
    });
  });

  group('seek thumbnails', () {
    late Directory logs;

    setUp(() async {
      logs = await Directory.systemTemp.createTemp('seek-thumbnails');
    });

    tearDown(() async {
      await logs.delete(recursive: true);
    });

    _Harness harness(
      _Server server, {
      DirectPlayback? direct,
      SeekThumbnailSettings? settings,
      Duration delay = const Duration(milliseconds: 60),
    }) => _Harness(
      server,
      log: DiagnosticLog(supportDirectory: () async => logs),
      direct: direct,
      settings: settings,
      delay: delay,
    );

    test(
      'fetch the playing version once it has played a moment, over its route',
      () async {
        final server = _Server(bif([red, blue, red]));
        final h = harness(server);
        await h.player.begin(resume: false);
        h.emit(EngineState.paused);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        // Opening and a paused first frame leave the network to the video.
        expect(server.bifRequests, isEmpty);

        h.emit(EngineState.playing);
        await pumpEventQueue();
        expect(server.bifRequests, isEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(server.bifRequests, hasLength(1));
        await h.thumbnails.prepare();

        final request = server.bifRequests.single;
        expect(request.path, '/emby/Videos/episode-1/index.bif');
        expect(request.queryParameters, {
          'Width': '320',
          'MediaSourceId': 'source-episode-1',
        });
        expect(server.routes.single, same(account.route));
        expect(server.headers.single['X-Emby-Token'], account.token);
        expect(h.thumbnails.available, isTrue);
        expect(h.thumbnails.failure, isNull);
        expect(h.thumbnails.aspectRatio, closeTo(16 / 9, 0.01));
        expect(h.thumbnails.frameAt(const Duration(seconds: 12)), 1);
        final image = await h.thumbnails.image(1);
        expect(image?.width, 16);
        expect(image?.height, 9);
        image?.dispose();
        expect(await h.thumbnails.image(9), isNull);

        // Later updates of the same title do not fetch again.
        h.emit(EngineState.playing, position: const Duration(minutes: 3));
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(server.bifRequests, hasLength(1));
        await h.close();
      },
    );

    test('seeking before the delay fetches at once', () async {
      final server = _Server(bif([red]));
      final h = harness(server, delay: const Duration(minutes: 1));
      await h.player.begin(resume: false);
      h.emit(EngineState.paused);
      await pumpEventQueue();
      await h.thumbnails.prepare();
      expect(server.bifRequests, hasLength(1));
      expect(h.thumbnails.available, isTrue);
      await h.close();
    });

    for (final (name, server, code) in [
      ('a missing file', _Server(null), 'bif_empty'),
      ('a server error', _Server(bif([red]), status: 500), 'server'),
      ('a file without frames', _Server(bif(const [])), 'bif_empty'),
      ('an empty response', _Server(Uint8List(0)), 'bif_empty'),
      ('another format', _Server(red), 'bif_invalid'),
      (
        'a truncated file',
        _Server(bif([red, blue]).sublist(0, 200)),
        'bif_invalid',
      ),
      (
        'frames that are not images',
        _Server(bif([Uint8List.fromList(utf8.encode('not a jpeg'))])),
        'bif_invalid',
      ),
    ]) {
      test(
        '$name leaves the player without thumbnails and is logged',
        () async {
          final h = harness(server);
          await h.player.begin(resume: false);
          h.emit(EngineState.playing);
          await pumpEventQueue();
          await h.thumbnails.prepare();
          expect(server.bifRequests, hasLength(1));
          expect(h.thumbnails.available, isFalse);
          expect(h.thumbnails.frameAt(const Duration(seconds: 10)), -1);
          expect(await h.thumbnails.image(0), isNull);
          expect(h.thumbnails.failure?.code, code);
          await h.log.flush();
          final logged = await File('${logs.path}/diagnostics.jsonl')
              .readAsString();
          expect(logged, contains('"code":"$code"'));
          expect(logged, isNot(contains(account.token)));
          // A version without thumbnails is no failed Emby request.
          expect(logged, isNot(contains('"code":"notFound"')));
          await h.close();
        },
      );
    }

    test('downloads and network storage have none', () async {
      final server = _Server(bif([red]));
      final h = harness(
        server,
        direct: _Direct(
          DirectMedia(url: Uri.file('/downloads/episode-1.mkv'), label: '离线'),
        ),
      );
      await h.player.begin(resume: false);
      h.emit(EngineState.playing);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await h.thumbnails.prepare();
      expect(h.player.directMedia, isNotNull);
      expect(server.bifRequests, isEmpty);
      expect(h.thumbnails.available, isFalse);
      await h.close();
    });

    test('the setting turns them off and on', () async {
      final preferences = MemoryPreferenceStore()
        ..values['seek_thumbnails'] = 'false';
      final settings = SeekThumbnailSettings(preferences);
      final server = _Server(bif([red, blue]));
      final h = harness(server, settings: settings);
      await h.player.begin(resume: false);
      h.emit(EngineState.playing);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await h.thumbnails.prepare();
      expect(settings.enabled, isFalse);
      expect(server.bifRequests, isEmpty);

      await settings.setEnabled(true);
      await h.thumbnails.prepare();
      expect(server.bifRequests, hasLength(1));
      expect(h.thumbnails.available, isTrue);
      expect(preferences.values['seek_thumbnails'], 'true');

      var changes = 0;
      h.thumbnails.addListener(() => changes++);
      await settings.setEnabled(false);
      expect(h.thumbnails.available, isFalse);
      expect(changes, 1);
      expect(preferences.values['seek_thumbnails'], 'false');
      await h.close();
    });

    test('another episode replaces the thumbnails with its own', () async {
      final server = _Server(bif([red, blue]));
      final h = harness(server);
      await h.player.begin(resume: false);
      h.emit(EngineState.playing);
      await pumpEventQueue();
      await h.thumbnails.prepare();
      expect(h.thumbnails.available, isTrue);
      final revision = h.thumbnails.revision;

      await h.player.moveEpisode(1);
      expect(h.player.item.id, 'episode-2');
      // The first episode's thumbnails never show for the second.
      expect(h.thumbnails.available, isFalse);
      server.hold = Completer<void>();
      h.emit(EngineState.playing);
      await pumpEventQueue();
      expect(h.thumbnails.revision, greaterThan(revision));
      final pending = h.thumbnails.prepare();
      expect(server.bifRequests, hasLength(2));
      expect(server.bifRequests.last.path, '/emby/Videos/episode-2/index.bif');
      expect(
        server.bifRequests.last.queryParameters['MediaSourceId'],
        'source-episode-2',
      );

      // Leaving the player before the file arrives drops it.
      h.thumbnails.dispose();
      server.hold!.complete();
      await pending;
      expect(h.thumbnails.available, isFalse);
      await h.close(disposed: true);
    });
  });

  group('seek preview', () {
    /// Thumbnails at 0, 10 and 20 seconds of a playing title, loaded and
    /// decoded in real time since widget tests run in fake time.
    Future<_Harness> playing(WidgetTester tester, _Server server) async =>
        (await tester.runAsync(() async {
          final h = _Harness(
            server,
            log: DiagnosticLog(),
            delay: const Duration(minutes: 1),
          );
          await h.player.begin(resume: false);
          h.emit(EngineState.playing);
          await pumpEventQueue();
          await h.thumbnails.prepare();
          for (var i = 0; i < 3; i++) {
            (await h.thumbnails.image(i))?.dispose();
          }
          return h;
        }))!;

    Widget seekBar(
      SeekThumbnails thumbnails, {
      Duration? target,
      bool television = false,
    }) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: 600,
            child: SeekBarPreview(
              thumbnails: thumbnails,
              target: target,
              duration: const Duration(seconds: 30),
              television: television,
              child: Slider(value: 0, max: 30000, onChanged: (_) {}),
            ),
          ),
        ),
      ),
    );

    testWidgets(
      'shows the nearest thumbnail and the time above the seek position',
      (tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final h = await playing(tester, _Server(bif([red, blue, red])));

        await tester.pumpWidget(seekBar(h.thumbnails));
        expect(find.byType(SeekPreviewCard), findsNothing);

        await tester.pumpWidget(
          seekBar(h.thumbnails, target: const Duration(seconds: 15)),
        );
        await tester.pump();
        final card = find.byType(SeekPreviewCard);
        expect(card, findsOneWidget);
        expect(
          find.descendant(of: card, matching: find.text('00:15')),
          findsOneWidget,
        );
        final image = tester.widget<RawImage>(find.byType(RawImage)).image;
        expect(image?.width, 16);
        expect(image?.height, 9);
        final bar = tester.getRect(find.byType(Slider));
        final shown = tester.getRect(card);
        // Centered over the thumb: the track starts 24 px into the bar.
        expect(shown.center.dx, closeTo(bar.left + 24 + 0.5 * 552, 0.5));
        expect(shown.width, 216);
        expect(shown.bottom, lessThanOrEqualTo(bar.top));

        // Near the end it stays within the bar.
        await tester.pumpWidget(
          seekBar(h.thumbnails, target: const Duration(seconds: 29)),
        );
        await tester.pump();
        expect(tester.getRect(card).right, closeTo(bar.right, 0.5));
        expect(find.text('00:29'), findsOneWidget);

        await tester.pumpWidget(
          seekBar(
            h.thumbnails,
            target: const Duration(seconds: 3),
            television: true,
          ),
        );
        await tester.pump();
        expect(tester.getRect(card).width, 256);

        await tester.pumpWidget(seekBar(h.thumbnails));
        expect(find.byType(SeekPreviewCard), findsNothing);
        expect(find.byType(Slider), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(h.close);
      },
    );

    testWidgets('a drag on the seek bar goes on when the preview appears', (
      tester,
    ) async {
      final h = await playing(tester, _Server(bif([red, blue, red])));
      Duration? target;
      var changes = 0;
      double? ended;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 600,
                child: StatefulBuilder(
                  builder: (context, setState) => SeekBarPreview(
                    thumbnails: h.thumbnails,
                    target: target,
                    duration: const Duration(seconds: 30),
                    child: Slider(
                      value: (target?.inMilliseconds ?? 0).toDouble(),
                      max: 30000,
                      onChanged: (value) {
                        changes++;
                        setState(
                          () => target = Duration(milliseconds: value.round()),
                        );
                      },
                      onChangeEnd: (value) {
                        ended = value;
                        setState(() => target = null);
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final bar = tester.getRect(find.byType(Slider));
      final drag = await tester.startGesture(
        Offset(bar.left + 24, bar.center.dy),
      );
      await tester.pump();
      await drag.moveBy(const Offset(138, 0));
      await tester.pump();
      expect(find.byType(SeekPreviewCard), findsOneWidget);
      final midway = changes;
      await drag.moveBy(const Offset(138, 0));
      await tester.pump();
      expect(changes, greaterThan(midway));
      await drag.up();
      await tester.pump();
      // The same drag ends halfway along the 552 px track.
      expect(ended, closeTo(15000, 300));
      expect(find.byType(SeekPreviewCard), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(h.close);
    });

    testWidgets('a phone swipe shows the thumbnail above the time', (
      tester,
    ) async {
      final h = await playing(tester, _Server(bif([red, blue, red])));
      final seeks = <Duration>[];
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 900,
            height: 400,
            child: PlayerGestureLayer(
              scrubPreview: (target) =>
                  SwipeSeekPreview(thumbnails: h.thumbnails, position: target),
              onTap: () {},
              position: () => Duration.zero,
              duration: () => const Duration(seconds: 30),
              canSeek: () => true,
              volume: () => 0.5,
              onSeek: seeks.add,
              onTogglePlay: () {},
              onBoost: (_) {},
              onVolume: (_) {},
            ),
          ),
        ),
      );
      final layer = tester.getRect(find.byType(PlayerGestureLayer));
      final swipe = await tester.startGesture(layer.center);
      // 90 px of 900 move 10 seconds; the touch slop is not counted.
      await swipe.moveBy(const Offset(30, 0));
      await swipe.moveBy(const Offset(90, 0));
      await tester.pump();
      await tester.pump();
      final card = find.byType(SeekPreviewCard);
      expect(card, findsOneWidget);
      final pill = find.textContaining(RegExp(r'^00:1\d / 00:30$'));
      expect(pill, findsOneWidget);
      // The time is in the pill below, not repeated on the thumbnail.
      expect(
        find.descendant(of: card, matching: find.byType(Text)),
        findsNothing,
      );
      expect(tester.getRect(card).bottom, lessThan(tester.getRect(pill).top));
      await swipe.up();
      await tester.pump();
      expect(seeks.single.inSeconds, closeTo(10, 2));
      expect(card, findsNothing);
      // Lets the double-tap recognizer give up on the touch.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(h.close);
    });

    testWidgets('without thumbnails the seek bar and swipe show none', (
      tester,
    ) async {
      final h = await playing(tester, _Server(null));
      expect(h.thumbnails.available, isFalse);
      await tester.pumpWidget(
        seekBar(h.thumbnails, target: const Duration(seconds: 15)),
      );
      await tester.pump();
      expect(find.byType(SeekPreviewCard), findsNothing);
      await tester.pumpWidget(
        MaterialApp(
          home: SwipeSeekPreview(
            thumbnails: h.thumbnails,
            position: const Duration(seconds: 15),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(SeekPreviewCard), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(h.close);
    });

    testWidgets('the playback setting switches thumbnails off and on', (
      tester,
    ) async {
      final preferences = MemoryPreferenceStore();
      final settings = SeekThumbnailSettings(preferences);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SeekThumbnailSwitch(settings: settings)),
        ),
      );
      await tester.pump();
      expect(find.text('进度条缩略图'), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );

      await tester.tap(find.text('进度条缩略图'));
      await tester.pump();
      expect(settings.enabled, isFalse);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      expect(preferences.values['seek_thumbnails'], 'false');

      // A new start of the app reads the choice back.
      final reloaded = SeekThumbnailSettings(preferences);
      await reloaded.load();
      expect(reloaded.enabled, isFalse);
    });
  });
}

class _Harness {
  _Harness(
    this.server, {
    required this.log,
    DirectPlayback? direct,
    SeekThumbnailSettings? settings,
    required Duration delay,
  }) : api = EmbyApi(transport: server, diagnostics: log) {
    player = PlaybackController(
      api: api,
      store: _Store(),
      account: account,
      engine: engine,
      item: episode(1),
      queue: [episode(1), episode(2)],
      originalOnly: true,
      bitrate: null,
      direct: direct,
    );
    thumbnails = SeekThumbnails(
      player: player,
      settings: settings ?? SeekThumbnailSettings(MemoryPreferenceStore()),
      diagnostics: log,
      delay: delay,
    )..start();
  }

  final _Server server;
  final DiagnosticLog log;
  final EmbyApi api;
  final engine = _Engine();
  late final PlaybackController player;
  late final SeekThumbnails thumbnails;

  void emit(EngineState state, {Duration position = Duration.zero}) {
    engine.events.add(
      PlayerSnapshot(
        generation: engine.opens.last.generation,
        state: state,
        position: position,
        duration: const Duration(minutes: 24),
        seekable: true,
        firstFrame: true,
      ),
    );
  }

  Future<void> close({bool disposed = false}) async {
    if (!disposed) thumbnails.dispose();
    await player.close();
    player.dispose();
    api.close();
  }
}

class _Server implements EmbyTransport {
  _Server(this.bif, {this.status = 200});

  /// The thumbnail file, or null to answer 404.
  final Uint8List? bif;
  final int status;
  final bifRequests = <Uri>[];
  final routes = <EmbyRoute>[];
  final headers = <Map<String, String>>[];

  /// Holds thumbnail requests while set.
  Completer<void>? hold;

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    final segments = uri.pathSegments;
    if (uri.path.endsWith('/PlaybackInfo')) {
      final item = segments[segments.length - 2];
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
                {'Id': 'source-$item', 'SupportsDirectPlay': true},
              ],
            }),
          ),
        ),
      );
    }
    if (uri.path.endsWith('/index.bif')) {
      bifRequests.add(uri);
      routes.add(route);
      this.headers.add(headers);
      await hold?.future;
      final file = bif;
      return EmbyTransportResponse(
        statusCode: file == null ? 404 : status,
        headers: const {
          'Content-Type': ['application/octet-stream'],
        },
        body: file ?? Uint8List(0),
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

class _Direct extends DirectPlayback {
  _Direct(this.media);

  final DirectMedia media;

  @override
  Future<DirectMedia?> mediaFor(EmbyItem item) async => media;
}

class _Store extends Fake implements EmbyStore {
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
  Future<void> close() async {}
}

class _Engine extends PlayerEngine {
  final events = StreamController<PlayerSnapshot>.broadcast();
  final opens = <PlayerOpen>[];

  @override
  Stream<PlayerSnapshot> get snapshots => events.stream;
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
  Future<void> dispose() async => events.close();
}
