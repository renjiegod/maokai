import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/cloud/remote.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/playback_controller.dart';
import 'package:maokai/playback/playback_remote.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/player_page.dart';
import 'package:maokai/playback/player_panels.dart';
import 'package:maokai/playback/sleep_timer.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:material_ui/material_ui.dart';

final account = EmbyAccount(
  serverId: 'test-server',
  userId: 'user',
  serverName: 'Emby Test',
  userName: 'Viewer',
  token: 'test-only-token',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
  deviceId: 'test-device',
);

const _minute = 600000000;

EmbyItem episode(int number, {List<EmbyMediaSegment> chapters = const []}) =>
    EmbyItem(
      id: 'episode-$number',
      name: '第$number集',
      type: 'Episode',
      seasonNumber: 1,
      episodeNumber: number,
      runtimeTicks: 24 * _minute,
      mediaSegments: chapters,
    );

const chapters = [
  EmbyMediaSegment(startTicks: 0, name: 'Opening', index: 0),
  EmbyMediaSegment(startTicks: 2 * _minute, name: '正片', index: 1),
  EmbyMediaSegment(startTicks: 22 * _minute, name: '片尾', index: 2),
];

const subtitleSource = {
  'Id': 'source',
  'SupportsDirectPlay': true,
  'MediaStreams': [
    {'Index': 0, 'Type': 'Video', 'Codec': 'h264'},
    {'Index': 2, 'Type': 'Subtitle', 'Codec': 'srt', 'Language': 'eng'},
    {
      'Index': 3,
      'Type': 'Subtitle',
      'Codec': 'ass',
      'Language': 'chi',
      'DisplayTitle': '简体中文',
    },
    {'Index': 4, 'Type': 'Subtitle', 'Codec': 'PGSSUB'},
  ],
};

void main() {
  test(
    'jumps to a queued episode and fetches chapters a list item lacks',
    () async {
      final transport = _Transport(
        details: {
          'episode-3': {
            'Id': 'episode-3',
            'Name': '第3集',
            'Type': 'Episode',
            'Chapters': [
              {'StartPositionTicks': 0, 'Name': 'A'},
              {'StartPositionTicks': _minute, 'Name': 'B'},
            ],
          },
        },
      );
      final harness = _Harness(
        transport,
        item: episode(1),
        queue: [episode(1), episode(2), episode(3)],
      );
      addTearDown(harness.close);
      await harness.controller.begin(resume: false);
      await harness.controller.jumpTo(episode(3));
      final open = harness.engine.opens.last;
      expect(harness.controller.item.id, 'episode-3');
      expect(open.url.path, '/emby/Videos/episode-3/stream');

      harness.emit(EngineState.playing, position: const Duration(seconds: 5));
      await pumpEventQueue();
      expect(
        transport.paths.where(
          (path) => path == '/emby/Users/user/Items/episode-3',
        ),
        hasLength(1),
      );
      expect(harness.controller.item.mediaSegments, hasLength(2));
      expect(harness.controller.chapterIndex, 0);

      // A second first frame for the same title does not fetch again.
      await harness.controller.retry();
      harness.emit(EngineState.playing, position: const Duration(seconds: 5));
      await pumpEventQueue();
      expect(
        transport.paths.where(
          (path) => path == '/emby/Users/user/Items/episode-3',
        ),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'player opens on the playing range, jumps far and autoplays across pages',
    (tester) async {
      final harness = _Harness(
        _Transport(),
        item: episode(217),
        queue: [for (var i = 1; i <= 401; i++) episode(i)],
      );
      final player = harness.controller;
      await player.begin(resume: false);
      var closed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EpisodesPanel(
              controller: player,
              television: true,
              onClose: () => closed = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第 201–220 集'), findsOneWidget);
      expect(find.text('S1E217 · 第217集').hitTestable(), findsOneWidget);
      expect(find.textContaining('正在播放'), findsOneWidget);
      await tester.tap(find.text('第 201–220 集'));
      await tester.pumpAndSettle();
      final range = find.text('第 381–400 集');
      await tester.ensureVisible(range);
      await tester.pumpAndSettle();
      await tester.tap(range);
      await tester.pumpAndSettle();
      expect(find.text('S1E381 · 第381集').hitTestable(), findsOneWidget);
      expect(player.index, 216);
      final last = find.text('S1E400 · 第400集');
      await tester.scrollUntilVisible(
        last,
        360,
        scrollable: find.byType(Scrollable),
      );
      await tester.pumpAndSettle();
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(player.item.id, 'episode-400');
      harness.emit(EngineState.ended, position: const Duration(minutes: 24));
      await tester.pump();
      await tester.pump();
      expect(player.item.id, 'episode-401');
      expect(
        harness.engine.opens.last.url.path,
        '/emby/Videos/episode-401/stream',
      );
      await harness.discard(tester);
    },
  );

  testWidgets('credits show the next episode and count down to it', (
    tester,
  ) async {
    final harness = _Harness(
      _Transport(),
      item: episode(1, chapters: chapters),
      queue: [
        episode(1, chapters: chapters),
        episode(2),
      ],
    );
    await harness.controller.begin(resume: false);
    await tester.pump();
    expect(harness.controller.creditsStart, const Duration(minutes: 22));

    harness.emit(EngineState.playing, position: const Duration(minutes: 10));
    await tester.pump();
    expect(harness.controller.nextPrompt, isNull);

    harness.emit(
      EngineState.playing,
      position: const Duration(minutes: 22, seconds: 1),
    );
    await tester.pump();
    final prompt = harness.controller.nextPrompt!;
    expect(prompt.item.id, 'episode-2');
    expect(prompt.secondsLeft, PlaybackController.nextCountdown);

    await tester.pump(const Duration(seconds: 3));
    expect(
      harness.controller.nextPrompt!.secondsLeft,
      PlaybackController.nextCountdown - 3,
    );

    await tester.pump(
      const Duration(seconds: PlaybackController.nextCountdown - 3),
    );
    await tester.pump();
    expect(harness.engine.opens, hasLength(2));
    expect(harness.engine.opens.last.url.path, '/emby/Videos/episode-2/stream');
    await harness.discard(tester);
  });

  testWidgets('cancelling the credits card stops only this episode', (
    tester,
  ) async {
    final first = episode(1, chapters: chapters);
    final harness = _Harness(
      _Transport(),
      item: first,
      queue: [first, episode(2), episode(3)],
    );
    final player = harness.controller;
    await player.begin(resume: false);
    harness.emit(EngineState.playing, position: const Duration(minutes: 22));
    await tester.pump();
    expect(player.nextPrompt?.item.id, 'episode-2');

    player.dismissNext();
    expect(player.nextPrompt, isNull);
    expect(player.autoNext, isTrue);
    await tester.pump(const Duration(seconds: 20));
    expect(harness.engine.opens, hasLength(1));

    // Seeking out of the credits and reopening the same stream preserve
    // the choice until the episode is played again or the viewer moves on.
    harness.emit(EngineState.playing, position: const Duration(minutes: 15));
    await tester.pump();
    await player.retry();
    harness.emit(EngineState.playing, position: const Duration(minutes: 22));
    await tester.pump();
    expect(player.nextPrompt, isNull);

    harness.emit(EngineState.ended, position: const Duration(minutes: 24));
    await tester.pump();
    expect(harness.engine.opens, hasLength(2));
    expect(player.item.id, 'episode-1');

    await player.playNext();
    expect(player.item.id, 'episode-2');
    harness.emit(EngineState.ended, position: const Duration(minutes: 24));
    await tester.pump();
    await tester.pump();
    expect(player.item.id, 'episode-3');
    await harness.discard(tester);
  });

  testWidgets('without auto-next the card waits for a choice', (tester) async {
    final harness = _Harness(
      _Transport(),
      item: episode(1),
      queue: [episode(1), episode(2)],
      autoplay: false,
    );
    await harness.controller.begin(resume: false);
    await tester.pump();
    // No credits chapter: the last 30 seconds count as credits.
    harness.emit(
      EngineState.playing,
      position: const Duration(minutes: 23, seconds: 40),
    );
    await tester.pump();
    expect(harness.controller.nextPrompt!.secondsLeft, isNull);
    await tester.pump(const Duration(seconds: 15));
    expect(harness.engine.opens, hasLength(1));
    await harness.controller.playNext();
    expect(harness.engine.opens.last.url.path, '/emby/Videos/episode-2/stream');
    await harness.discard(tester);
  });

  test('the sleep timer pauses, and stops at the end of the title', () async {
    var now = DateTime(2026, 11, 30, 23);
    final harness = _Harness(
      _Transport(),
      item: episode(1),
      queue: [episode(1), episode(2)],
      clock: () => now,
    );
    addTearDown(harness.close);
    await harness.controller.begin(resume: false);
    harness.emit(EngineState.playing, position: const Duration(minutes: 3));
    await pumpEventQueue();

    harness.controller.sleep.start(const Duration(minutes: 15));
    now = now.add(const Duration(minutes: 16));
    harness.controller.sleep.tick();
    await pumpEventQueue();
    expect(harness.engine.pauses, 1);
    expect(harness.controller.sleepPaused, isTrue);
    harness.emit(EngineState.playing, position: const Duration(minutes: 4));
    await pumpEventQueue();
    expect(harness.controller.sleepPaused, isFalse);

    harness.controller.sleep.stopAtEnd();
    harness.emit(EngineState.ended, position: const Duration(minutes: 24));
    await pumpEventQueue();
    expect(harness.engine.opens, hasLength(1));
    expect(harness.controller.sleepPaused, isTrue);
    expect(harness.controller.sleep.mode, SleepMode.off);
  });

  test('a sleep timer that runs out while the next episode opens keeps it '
      'paused', () async {
    var now = DateTime(2026, 11, 30, 23);
    final transport = _Transport();
    final harness = _Harness(
      transport,
      item: episode(1),
      queue: [episode(1), episode(2)],
      clock: () => now,
    );
    addTearDown(harness.close);
    await harness.controller.begin(resume: false);
    harness.emit(EngineState.playing, position: const Duration(minutes: 3));
    await pumpEventQueue();
    harness.controller.sleep.start(const Duration(minutes: 15));

    final opening = transport.hold = Completer<void>();
    harness.emit(EngineState.ended, position: const Duration(minutes: 24));
    await pumpEventQueue();
    expect(harness.controller.loading, isTrue);
    expect(harness.engine.opens, hasLength(1));

    now = now.add(const Duration(minutes: 16));
    harness.controller.sleep.tick();
    opening.complete();
    await pumpEventQueue();

    expect(harness.controller.item.id, 'episode-2');
    expect(harness.engine.opens, hasLength(2));
    expect(harness.engine.opens.last.playWhenReady, isFalse);
    expect(harness.controller.sleepPaused, isTrue);
  });

  test(
    'play after the end starts the title again from the beginning',
    () async {
      final transport = _Transport();
      final harness = _Harness(transport, item: episode(1), queue: const []);
      addTearDown(harness.close);
      await harness.controller.begin(resume: false);
      harness.emit(EngineState.playing, position: const Duration(minutes: 23));
      await pumpEventQueue();
      harness.emit(EngineState.ended, position: const Duration(minutes: 24));
      await pumpEventQueue();

      await harness.controller.toggle();
      expect(harness.engine.opens, hasLength(2));
      expect(harness.engine.opens.last.position, Duration.zero);
      expect(harness.engine.opens.last.playWhenReady, isTrue);
      expect(
        transport.paths.where((path) => path.endsWith('/PlaybackInfo')),
        hasLength(2),
      );
    },
  );

  test(
    'a seek after the end opens the title there, paused until play',
    () async {
      final transport = _Transport();
      final harness = _Harness(transport, item: episode(1), queue: const []);
      addTearDown(harness.close);
      await harness.controller.begin(resume: false);
      harness.emit(EngineState.playing, position: const Duration(minutes: 23));
      await pumpEventQueue();
      harness.emit(EngineState.ended, position: const Duration(minutes: 24));
      await pumpEventQueue();
      Iterable<String> starts() =>
          transport.paths.where((path) => path.endsWith('/Sessions/Playing'));
      expect(starts(), hasLength(1));
      expect(
        transport.paths.where(
          (path) => path.endsWith('/Sessions/Playing/Stopped'),
        ),
        hasLength(1),
      );

      // Nothing to open at the end itself.
      await harness.controller.seek(const Duration(minutes: 30));
      expect(harness.engine.opens, hasLength(1));

      await harness.controller.seek(const Duration(minutes: 5));
      expect(harness.engine.opens, hasLength(2));
      final reopened = harness.engine.opens.last;
      expect(reopened.position, const Duration(minutes: 5));
      expect(reopened.playWhenReady, isFalse);
      expect(harness.controller.position, const Duration(minutes: 5));
      expect(harness.engine.seeks, isEmpty);

      harness.emit(EngineState.paused, position: const Duration(minutes: 5));
      await pumpEventQueue();
      expect(harness.controller.loading, isFalse);
      expect(harness.controller.position, const Duration(minutes: 5));
      // The reopened title is a new playback session for Emby.
      expect(starts(), hasLength(2));

      await harness.controller.toggle();
      expect(harness.engine.plays, 1);
      expect(harness.engine.opens, hasLength(2));

      // Seeks work as usual again.
      await harness.controller.seek(const Duration(minutes: 8));
      expect(harness.engine.seeks, [const Duration(minutes: 8)]);
    },
  );

  test('fit, boost and volume reach the engine and survive a reload', () async {
    final harness = _Harness(_Transport(), item: episode(1), queue: const []);
    addTearDown(harness.close);
    await harness.controller.begin(resume: false);
    harness.emit(EngineState.playing, position: const Duration(seconds: 1));
    await pumpEventQueue();

    await harness.controller.setFit(VideoFit.cover);
    await harness.controller.setSpeed(1.5);
    await harness.controller.setBoost(true);
    expect(harness.controller.boosted, isTrue);
    await harness.controller.setBoost(false);
    await harness.controller.setVolume(1.4);
    expect(harness.engine.fits, [VideoFit.cover]);
    expect(harness.engine.speeds, [1.5, 2.0, 1.5]);
    expect(harness.engine.volumes, [1.0]);
    await harness.controller.setVolume(0.4);

    await harness.controller.retry();
    expect(harness.engine.fits, [VideoFit.cover, VideoFit.cover]);
    expect(harness.engine.speeds.last, 1.5);
    expect(harness.engine.volumes.last, 0.4);
    expect(harness.controller.boosted, isFalse);
  });

  test('account volume reaches the engine and is reported back', () async {
    final harness = _Harness(
      _Transport(source: subtitleSource),
      item: episode(1),
      queue: const [],
    );
    addTearDown(harness.close);
    await harness.controller.begin(resume: false);
    final host = RemotePlayback();
    final remote = PlaybackRemote(harness.controller, close: () async {});
    host.attach(remote);
    expect(host.state.volume, 100);
    for (final level in [0, 36, 100]) {
      await host.execute('setVolume', {'volume': level});
      expect(harness.engine.volumes.last, level / 100);
      expect(host.state.volume, level);
    }
    host.detach(remote);
    host.dispose();
  });

  test('the subtitle on screen maps to its Emby stream', () async {
    final harness = _Harness(
      _Transport(source: subtitleSource),
      item: episode(1),
      queue: const [],
    );
    addTearDown(harness.close);
    await harness.controller.begin(resume: false);
    expect(harness.controller.textSubtitles.map((s) => s.index), [2, 3]);
    expect(harness.controller.hasSubtitleStreams, isTrue);

    harness.emit(
      EngineState.playing,
      subtitles: const [
        PlayerTrack(id: 'a', label: 'English'),
        PlayerTrack(id: 'b', label: '中文', selected: true),
        PlayerTrack(id: 'c', label: 'PGS'),
      ],
    );
    await pumpEventQueue();
    expect(harness.controller.subtitleStreamIndex, 3);

    harness.emit(
      EngineState.playing,
      subtitles: const [
        PlayerTrack(id: 'x', label: '外挂', streamIndex: 9, selected: true),
      ],
    );
    await pumpEventQueue();
    expect(harness.controller.subtitleStreamIndex, 9);
  });

  test('subtitle text is fetched as a converted stream', () async {
    final transport = _Transport(
      text: Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('WEBVTT\n')]),
    );
    final api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());
    addTearDown(api.close);
    final text = await api.subtitleText(
      account,
      itemId: 'movie',
      mediaSourceId: 'source',
      streamIndex: 3,
      format: 'vtt',
    );
    expect(text, 'WEBVTT\n');
    expect(
      transport.paths.single,
      '/emby/Videos/movie/source/Subtitles/3/Stream.vtt',
    );
  });

  group('TV player OK', () {
    late _Engine engine;

    Future<void> start(WidgetTester tester) async {
      engine = _Engine();
      final app = AppController(EmbyApi(transport: _Transport()), _Store())
        ..account = account
        ..accounts = [account];
      addTearDown(app.dispose);
      final first = episode(1, chapters: chapters);
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerPage(
            television: true,
            controller: app,
            account: account,
            item: first,
            queue: [first, episode(2)],
            originalOnly: true,
            resume: false,
            engine: engine,
          ),
        ),
      );
      await tester.pump();
      engine.emit(EngineState.playing);
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.byTooltip('暂停'), findsNothing);
    }

    testWidgets('one press pauses with controls hidden, another resumes', (
      tester,
    ) async {
      await start(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(engine.pauses, 1);
      engine.emit(EngineState.paused);
      await tester.pumpAndSettle();
      expect(find.byTooltip('播放'), findsOneWidget);

      // Repeats reach the newly focused play button while OK is held.
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(engine.plays, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(engine.plays, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('Enter pauses after a skip with no button focused', (
      tester,
    ) async {
      await start(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(engine.seeks, [const Duration(seconds: 10)]);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(engine.pauses, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a focused button still receives OK', (tester) async {
      await start(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(engine.pauses, 0);
      Focus.of(tester.element(find.byIcon(Icons.forward_10_rounded)))
          .requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(engine.seeks, [const Duration(seconds: 10)]);
      expect(engine.pauses, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('OK confirms a seek preview without pausing', (tester) async {
      await start(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(engine.seeks, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(engine.seeks, [const Duration(seconds: 10)]);
      expect(engine.pauses, 0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the next episode prompt keeps priority', (tester) async {
      await start(tester);
      engine.emit(
        EngineState.playing,
        position: const Duration(minutes: 23, seconds: 45),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NextEpisodeCard), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(engine.opens.last.url.path, '/emby/Videos/episode-2/stream');
      expect(engine.pauses, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  testWidgets('the player opens chapters and the subtitle timeline', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final transport = _Transport(
      source: subtitleSource,
      text: Uint8List.fromList(
        utf8.encode(
          'WEBVTT\n\n00:01.000 --> 00:03.000\n第一句台词\n\n'
          '00:04.000 --> 00:06.000\n第二句台词\n\n'
          '00:30.000 --> 00:32.000\n很久以后\n',
        ),
      ),
    );
    final engine = _Engine();
    final app = AppController(EmbyApi(transport: transport), _Store())
      ..account = account
      ..accounts = [account];
    addTearDown(app.dispose);
    final item = episode(1, chapters: chapters);
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerPage(
          television: true,
          controller: app,
          account: account,
          item: item,
          queue: [item, episode(2)],
          originalOnly: true,
          resume: false,
          engine: engine,
        ),
      ),
    );
    await tester.pump();
    final open = engine.opens.single;
    engine.events.add(
      PlayerSnapshot(
        generation: open.generation,
        state: EngineState.paused,
        position: const Duration(seconds: 5),
        duration: const Duration(minutes: 24),
        seekable: true,
        firstFrame: true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('章节'));
    await tester.pumpAndSettle();
    expect(find.byType(ChaptersPanel), findsOneWidget);
    expect(find.text('片尾'), findsOneWidget);
    await tester.tap(find.text('片尾'));
    await tester.pumpAndSettle();
    expect(engine.seeks.last, const Duration(minutes: 22));
    expect(find.byType(ChaptersPanel), findsNothing);

    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(find.text('S1E2 · 第2集'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(EpisodesPanel), findsNothing);
    expect(find.byType(PlayerPage), findsOneWidget);

    await tester.tap(find.byTooltip('字幕时间线'));
    await tester.pumpAndSettle();
    expect(find.byType(SubtitleTimelinePanel), findsOneWidget);
    // The Chinese stream is preferred and asked for as WebVTT.
    expect(transport.paths.where((path) => path.contains('/Subtitles/')), [
      '/emby/Videos/episode-1/source/Subtitles/3/Stream.vtt',
    ]);
    expect(find.text('第二句台词'), findsOneWidget);
    expect(find.text('简体中文'), findsOneWidget);

    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
    }
    final field = tester.state<EditableTextState>(find.byType(EditableText));
    expect(field.widget.focusNode.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('第一句台词'))).hasFocus, isTrue);

    await tester.enterText(find.byType(TextField), '很久');
    await tester.pumpAndSettle();
    expect(find.text('第一句台词'), findsNothing);
    await tester.tap(find.text('很久以后'));
    await tester.pumpAndSettle();
    expect(engine.seeks.last, const Duration(seconds: 30));

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(SubtitleTimelinePanel), findsNothing);

    await tester.tap(find.text('1.0×'));
    await tester.pumpAndSettle();
    expect(find.text('0.25×'), findsOneWidget);
    expect(find.text('3.0×'), findsOneWidget);
    await tester.tap(find.text('3.0×'));
    await tester.pumpAndSettle();
    expect(engine.speeds.last, 3.0);

    await tester.tap(find.byTooltip('睡眠定时'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('30 分钟'));
    await tester.pumpAndSettle();
    expect(find.text('30:00'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'portrait audio search retains its field and focus above the keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(410, 730);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerPanelFrame(
              title: '在线音轨',
              onClose: () {},
              child: ListView(children: const [TextField()]),
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      await tester.tap(field);
      await tester.pumpAndSettle();
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 360);
      await tester.pumpAndSettle();
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(editable),
      );
      expect(editable.widget.focusNode.hasFocus, isTrue);
      expect(tester.getSize(field).width, greaterThan(360));
      tester.testTextInput.enterText('国语');
      await tester.pump();
      expect(find.text('国语'), findsOneWidget);
    },
  );

  testWidgets('a panel row takes focus from the player shortcuts', (
    tester,
  ) async {
    final shortcuts = FocusNode();
    addTearDown(shortcuts.dispose);
    var closed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            Focus(
              focusNode: shortcuts,
              autofocus: true,
              child: const SizedBox(),
            ),
            PlayerPanelFrame(
              title: '章节',
              onClose: () => closed++,
              child: ListView(
                children: [
                  TextButton(onPressed: () {}, child: const Text('第一章')),
                  TextButton(
                    autofocus: true,
                    onPressed: () {},
                    child: const Text('当前章'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('当前章'))).hasPrimaryFocus, isTrue);
    await tester.tapAt(const Offset(20, 300));
    expect(closed, 1);
  });

  testWidgets('phone gestures seek, boost, scrub and change volume', (
    tester,
  ) async {
    final seeks = <Duration>[];
    final boosts = <bool>[];
    final volumes = <double>[];
    var toggles = 0;
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 900,
          height: 400,
          child: PlayerGestureLayer(
            onTap: () => taps++,
            position: () => const Duration(minutes: 1),
            duration: () => const Duration(minutes: 30),
            canSeek: () => true,
            volume: () => 0.5,
            onSeek: seeks.add,
            onTogglePlay: () => toggles++,
            onBoost: boosts.add,
            onVolume: volumes.add,
          ),
        ),
      ),
    );
    final layer = find.byType(PlayerGestureLayer);
    final box = tester.getRect(layer);

    Future<void> doubleTap(Offset at) async {
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
    }

    final right = Offset(box.left + box.width * 0.85, box.center.dy);
    await doubleTap(right);
    expect(seeks.last, const Duration(minutes: 1, seconds: 10));
    expect(find.text('+10 秒'), findsOneWidget);
    await doubleTap(right);
    expect(seeks.last, const Duration(minutes: 1, seconds: 20));
    expect(find.text('+20 秒'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await doubleTap(Offset(box.left + box.width * 0.1, box.center.dy));
    expect(seeks.last, const Duration(seconds: 50));
    await doubleTap(box.center);
    expect(toggles, 1);
    await tester.pump(const Duration(seconds: 1));

    await tester.tapAt(box.center);
    await tester.pump(const Duration(milliseconds: 400));
    expect(taps, 1);

    final press = await tester.startGesture(box.center);
    await tester.pump(const Duration(milliseconds: 700));
    expect(boosts, [true]);
    expect(find.text('2× 倍速播放中'), findsOneWidget);
    await press.up();
    await tester.pump();
    expect(boosts, [true, false]);

    // A drag across half the width moves 50 seconds.
    await tester.dragFrom(
      Offset(box.left + 100, box.center.dy),
      Offset(box.width / 2, 0),
    );
    await tester.pump();
    expect(seeks.last.inSeconds, closeTo(110, 3));

    await tester.dragFrom(
      Offset(box.left + box.width * 0.8, box.center.dy + 100),
      const Offset(0, -140),
    );
    await tester.pump();
    expect(volumes.last, greaterThan(0.5));
    await tester.dragFrom(
      Offset(box.left + box.width * 0.2, box.center.dy + 100),
      const Offset(0, -140),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(volumes.every((value) => value > 0.5), isTrue);
  });

  testWidgets('player bar and playback info dialog show video resolution', (
    tester,
  ) async {
    final transport = _Transport(
      source: const {
        'Id': 'source-4k',
        'Container': 'mkv',
        'SupportsDirectPlay': true,
        'MediaStreams': [
          {
            'Index': 0,
            'Type': 'Video',
            'Codec': 'hevc',
            'Width': 3840,
            'Height': 2160,
          },
        ],
      },
    );
    final engine = _Engine();
    final app = AppController(EmbyApi(transport: transport), _Store())
      ..account = account
      ..accounts = [account];
    addTearDown(app.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerPage(
          television: true,
          controller: app,
          account: account,
          item: episode(1),
          originalOnly: true,
          resume: false,
          engine: engine,
        ),
      ),
    );
    await tester.pump();
    final open = engine.opens.single;
    // Before live video dimensions arrive, fall back to source metadata.
    expect(find.text('4K · 原画'), findsOneWidget);

    engine.events.add(
      PlayerSnapshot(
        generation: open.generation,
        state: EngineState.paused,
        firstFrame: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('4K · 原画'));
    await tester.pumpAndSettle();
    expect(find.text('播放信息'), findsOneWidget);
    expect(Focus.of(tester.element(find.text('关闭'))).hasPrimaryFocus, isTrue);
    expect(find.textContaining('分辨率  4K (3840×2160)'), findsOneWidget);
    expect(find.textContaining('片源分辨率'), findsNothing);

    // Matching live dimensions do not duplicate the source resolution row.
    engine.events.add(
      PlayerSnapshot(
        generation: open.generation,
        state: EngineState.paused,
        position: const Duration(seconds: 5),
        duration: const Duration(minutes: 24),
        seekable: true,
        firstFrame: true,
        videoWidth: 3840,
        videoHeight: 2160,
        videoCodec: 'hevc',
      ),
    );
    await tester.pump();
    expect(find.textContaining('分辨率  4K (3840×2160)'), findsOneWidget);
    expect(find.textContaining('片源分辨率'), findsNothing);

    // Different live dimensions update the dialog and top bar badge.
    engine.events.add(
      PlayerSnapshot(
        generation: open.generation,
        state: EngineState.paused,
        position: const Duration(seconds: 6),
        duration: const Duration(minutes: 24),
        seekable: true,
        firstFrame: true,
        videoWidth: 1920,
        videoHeight: 1080,
        videoCodec: 'h264',
      ),
    );
    await tester.pump();
    expect(find.textContaining('分辨率  1080p (1920×1080)'), findsOneWidget);
    expect(find.textContaining('片源分辨率  4K (3840×2160)'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('1080p · 原画'), findsOneWidget);
  });
}

class _Harness {
  _Harness(
    this.transport, {
    required EmbyItem item,
    required List<EmbyItem> queue,
    bool autoplay = true,
    DateTime Function()? clock,
  }) : api = EmbyApi(transport: transport, diagnostics: DiagnosticLog()) {
    controller = PlaybackController(
      api: api,
      store: _Store(),
      account: account,
      engine: engine,
      item: item,
      queue: queue,
      originalOnly: true,
      bitrate: null,
      autoplay: autoplay,
      clock: clock,
    );
  }

  final _Transport transport;
  final EmbyApi api;
  final engine = _Engine();
  late final PlaybackController controller;

  void emit(
    EngineState state, {
    Duration position = Duration.zero,
    List<PlayerTrack> subtitles = const [],
  }) => engine.emit(state, position: position, subtitles: subtitles);

  Future<void> close() async {
    await controller.close();
    controller.dispose();
    api.close();
  }

  /// Widget tests run in fake time, where awaiting the close chain stalls;
  /// dispose starts the close and cancels the controller's timers at once.
  Future<void> discard(WidgetTester tester) async {
    controller.dispose();
    api.close();
    await tester.pump();
  }
}

class _Engine extends PlayerEngine {
  final events = StreamController<PlayerSnapshot>.broadcast();
  final opens = <PlayerOpen>[];
  final seeks = <Duration>[];
  final speeds = <double>[];
  final volumes = <double>[];
  final fits = <VideoFit>[];
  int pauses = 0;
  int plays = 0;

  void emit(
    EngineState state, {
    Duration position = Duration.zero,
    List<PlayerTrack> subtitles = const [],
  }) {
    events.add(
      PlayerSnapshot(
        generation: opens.last.generation,
        state: state,
        position: position,
        duration: const Duration(minutes: 24),
        seekable: true,
        firstFrame: true,
        subtitleTracks: subtitles,
      ),
    );
  }

  @override
  Stream<PlayerSnapshot> get snapshots => events.stream;
  @override
  Widget surface() => const SizedBox.expand();
  @override
  Future<Map<String, Object?>> capabilities() async => const {};
  @override
  Future<void> open(PlayerOpen request) async => opens.add(request);
  @override
  Future<void> play() async => plays++;
  @override
  Future<void> pause() async => pauses++;
  @override
  Future<bool> seek(Duration position) async {
    seeks.add(position);
    return true;
  }

  @override
  Future<void> speed(double value) async => speeds.add(value);
  @override
  Future<void> volume(double value) async => volumes.add(value);
  @override
  Set<VideoFit> get supportedFits => VideoFit.values.toSet();
  @override
  Future<void> fit(VideoFit value) async => fits.add(value);
  @override
  Future<void> selectAudio(String id) async {}
  @override
  Future<void> selectSubtitle(String? id) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async => events.close();
}

class _Transport implements EmbyTransport {
  _Transport({
    this.details = const {},
    this.source = const {'Id': 'source', 'SupportsDirectPlay': true},
    this.text,
  });

  final Map<String, Map<String, Object?>> details;
  final Map<String, Object?> source;
  final Uint8List? text;
  final paths = <String>[];

  /// Holds PlaybackInfo requests while set, to act in the middle of a load.
  Completer<void>? hold;

  EmbyTransportResponse _json(Object payload) => EmbyTransportResponse(
    statusCode: 200,
    headers: const {
      'Content-Type': ['application/json'],
    },
    body: Uint8List.fromList(utf8.encode(jsonEncode(payload))),
  );

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    final path = uri.path;
    paths.add(path);
    if (path.endsWith('/PlaybackInfo')) {
      await hold?.future;
      return _json({
        'PlaySessionId': 'session',
        'MediaSources': [source],
      });
    }
    if (path.contains('/Subtitles/') && text != null) {
      return EmbyTransportResponse(
        statusCode: 200,
        headers: const {
          'Content-Type': ['text/vtt'],
        },
        body: text!,
      );
    }
    final detail = details[uri.pathSegments.last];
    if (detail != null && path.contains('/Users/')) return _json(detail);
    return EmbyTransportResponse(
      statusCode: path.contains('/Images/') ? 404 : 204,
      headers: const {},
      body: Uint8List(0),
    );
  }

  @override
  void close() {}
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
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => const [];

  @override
  Future<void> close() async {}
}
