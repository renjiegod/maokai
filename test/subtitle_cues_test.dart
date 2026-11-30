import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/playback/player_engine.dart';
import 'package:maokai/playback/sleep_timer.dart';
import 'package:maokai/playback/subtitle_cues.dart';

Duration ms(int value) => Duration(milliseconds: value);

void main() {
  test('parses SRT with numbering, tags, CRLF and a BOM', () {
    const source =
        '﻿1\r\n00:00:01,600 --> 00:00:04,200\r\n<i>你好，</i>\r\n世界\r\n\r\n'
        '2\r\n00:00:05,000 --> 00:00:06,500\r\n{\\an8}第二句\r\n\r\n'
        '3\r\n00:00:07,000 --> 00:00:08,000\r\n\r\n';
    expect(parseSubtitles(source), [
      SubtitleCue(start: ms(1600), end: ms(4200), text: '你好，\n世界'),
      SubtitleCue(start: ms(5000), end: ms(6500), text: '第二句'),
    ]);
  });

  test('parses WebVTT without hours and skips notes and styles', () {
    const source = '''WEBVTT
X-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000

NOTE 这是注释

STYLE
::cue { color: yellow }

intro
00:01.000 --> 00:03.500 position:10% align:start
<v Roger>Hello &amp; <c.yellow>welcome</c>

01:02:03.250 --> 01:02:04.000
最后一句
''';
    expect(parseSubtitles(source), [
      SubtitleCue(start: ms(1000), end: ms(3500), text: 'Hello & welcome'),
      SubtitleCue(
        start: const Duration(hours: 1, minutes: 2, seconds: 3) + ms(250),
        end: const Duration(hours: 1, minutes: 2, seconds: 4),
        text: '最后一句',
      ),
    ]);
  });

  test('parses ASS dialogue with commas, overrides and duplicate layers', () {
    const source = r'''[Script Info]
Title: Sample

[V4+ Styles]
Format: Name, Fontname, Fontsize
Style: Default,Arial,20

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:10.50,0:00:12.00,Default,,0,0,0,,{\fad(200,200)}你好，世界\N第二行
Dialogue: 1,0:00:10.50,0:00:12.00,Default,,0,0,0,,{\blur3}你好，世界\N第二行
Comment: 0,0:00:11.00,0:00:12.00,Default,,0,0,0,,不显示
Dialogue: 0,0:00:02.00,0:00:03.00,Default,,0,0,0,,先出现\hHi
Dialogue: 0,0:00:04.00,0:00:05.00,Default,,0,0,0,,{\p1}m 0 0 l 10 10{\p0}
''';
    final cues = parseSubtitles(source);
    expect(cues.map((cue) => cue.text), ['先出现 Hi', '你好，世界\n第二行']);
    expect(cues.last.start, const Duration(seconds: 10) + ms(500));
    expect(cues.last.end, const Duration(seconds: 12));
  });

  test('finds the cue on screen and searches dialogue', () {
    final cues = [
      SubtitleCue(start: ms(1000), end: ms(2000), text: 'Alpha'),
      SubtitleCue(start: ms(3000), end: ms(4000), text: '第二 句'),
      SubtitleCue(start: ms(5000), end: ms(6000), text: 'alphabet'),
    ];
    expect(cueIndexAt(cues, ms(500)), -1);
    expect(cueIndexAt(cues, ms(1000)), 0);
    expect(cueIndexAt(cues, ms(2500)), 0);
    expect(cueIndexAt(cues, ms(3500)), 1);
    expect(cueIndexAt(cues, ms(9000)), 2);
    expect(cueIndexAt(const [], ms(9000)), -1);
    expect(searchCues(cues, 'ALPHA'), [0, 2]);
    expect(searchCues(cues, '第二句'), [1]);
    expect(searchCues(cues, '  '), [0, 1, 2]);
  });

  test('classifies image subtitles and side-loaded track indexes', () {
    expect(isTextSubtitleCodec('srt'), isTrue);
    expect(isTextSubtitleCodec('ASS'), isTrue);
    expect(isTextSubtitleCodec(null), isTrue);
    expect(isTextSubtitleCodec('PGSSUB'), isFalse);
    expect(isTextSubtitleCodec('dvd_subtitle'), isFalse);
    expect(PlayerTrack.externalStreamIndex('external:4'), 4);
    expect(PlayerTrack.externalStreamIndex('1:external:12'), 12);
    expect(PlayerTrack.externalStreamIndex('3'), isNull);
    expect(PlayerTrack.externalStreamIndex(null), isNull);
    expect(
      PlayerTrack.fromMap({
        'id': 'g2-t0',
        'formatId': '1:external:7',
        'selected': true,
      }).streamIndex,
      7,
    );
  });

  group('sleep timer', () {
    late DateTime now;
    late int expired;
    late SleepTimer timer;

    setUp(() {
      now = DateTime(2026, 11, 30, 23);
      expired = 0;
      timer = SleepTimer(onExpire: () => expired++, now: () => now);
    });

    tearDown(() => timer.dispose());

    test('counts down by the clock and fires once', () {
      expect(timer.active, isFalse);
      expect(timer.label, isNull);
      timer.start(const Duration(minutes: 30));
      expect(timer.mode, SleepMode.timed);
      expect(timer.length, const Duration(minutes: 30));
      expect(timer.label, '30:00');
      now = now.add(const Duration(minutes: 28, seconds: 40, milliseconds: 1));
      timer.tick();
      expect(
        timer.remaining,
        const Duration(minutes: 1, seconds: 19, milliseconds: 999),
      );
      expect(timer.label, '01:20');
      expect(expired, 0);
      now = now.add(const Duration(minutes: 2));
      timer.tick();
      expect(expired, 1);
      expect(timer.active, isFalse);
      timer.tick();
      expect(expired, 1);
    });

    test('long countdowns show hours', () {
      timer.start(const Duration(minutes: 90));
      expect(timer.label, '1:30:00');
    });

    test('end of title is consumed once and can be cancelled', () {
      timer.stopAtEnd();
      expect(timer.label, '本集结束');
      expect(timer.remaining, isNull);
      expect(timer.consumeEndOfItem(), isTrue);
      expect(timer.consumeEndOfItem(), isFalse);
      expect(timer.active, isFalse);
      timer.start(const Duration(minutes: 15));
      expect(timer.consumeEndOfItem(), isFalse);
      timer.cancel();
      expect(timer.active, isFalse);
      now = now.add(const Duration(hours: 1));
      timer.tick();
      expect(expired, 0);
    });
  });
}
