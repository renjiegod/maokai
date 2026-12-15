import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/danmaku/dandanplay_client.dart';
import 'package:maokai/danmaku/danmaku_comment.dart';
import 'package:maokai/danmaku/danmaku_layout.dart';
import 'package:maokai/danmaku/danmaku_matcher.dart';
import 'package:maokai/danmaku/danmaku_settings.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/subtitles/web_client.dart';
import 'package:maokai/ui/client_preferences.dart';

/// Answers requests from a map of path (with query) to JSON.
class FakeWeb implements WebClient {
  FakeWeb(this.routes);

  final Map<String, Object> routes;
  final requests = <({Uri url, Map<String, String> headers})>[];

  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async {
    requests.add((url: url, headers: headers));
    final key = url.hasQuery ? '${url.path}?${url.query}' : url.path;
    final body = routes[key] ?? routes[url.path];
    if (body == null) {
      return WebResponse(statusCode: 404, url: url, body: Uint8List(0));
    }
    return WebResponse(
      statusCode: 200,
      url: url,
      body: body is Uint8List
          ? body
          : Uint8List.fromList(
              utf8.encode(body is String ? body : jsonEncode(body)),
            ),
    );
  }
}

DanmakuComment comment(double seconds, String text, {DanmakuMode? mode}) =>
    DanmakuComment(
      time: Duration(milliseconds: (seconds * 1000).round()),
      text: text,
      mode: mode ?? DanmakuMode.scroll,
    );

DanmakuLayout<String> layout({List<String>? released}) => DanmakuLayout(
  // Ten pixels per character stands in for laid-out text.
  prepare: (comment) =>
      (width: comment.text.length * 10.0, payload: comment.text),
  release: (payload) => released?.add(payload),
);

class FakeStopwatch implements Stopwatch {
  int micros = 0;

  @override
  int get elapsedMicroseconds => micros;
  @override
  int get elapsedMilliseconds => micros ~/ 1000;
  @override
  Duration get elapsed => Duration(microseconds: micros);
  @override
  int get elapsedTicks => micros;
  @override
  int get frequency => 1000000;
  @override
  bool get isRunning => true;
  @override
  void reset() => micros = 0;
  @override
  void start() {}
  @override
  void stop() {}
}

void main() {
  const personalUrl = '${uhdDanmakuRoot}test-personal-key/';

  group('dandanplay client', () {
    test(
      'UHD preserves the personal path and never signs with saved credentials',
      () async {
        const prefix = '/api/v1/danmu/test-personal-key/api/v2';
        final web = FakeWeb({
          '$prefix/search/anime': {
            'animes': [
              {
                'animeId': 1,
                'animeTitle': '流浪地球2(2023)【华语电影】from tencent',
                'type': '华语电影',
              },
              {
                'animeId': 2,
                'animeTitle': '流浪地球(2019)【华语电影】from tencent',
                'type': '华语电影',
              },
            ],
          },
          '$prefix/bangumi/2': {
            'bangumi': {
              'episodes': [
                {
                  'episodeId': 21,
                  'episodeNumber': '1',
                  'episodeTitle': '【qq】 流浪地球',
                },
              ],
            },
          },
          '$prefix/comment/21?withRelated=true&chConvert=0': {
            'comments': [
              {'p': '1.25,1,13469695,[qq]', 'm': '测试', 't': 1.25},
            ],
          },
        });
        const movie = DanmakuTarget(
          keyword: '流浪地球',
          seriesKey: 'movie',
          movie: true,
        );
        for (final url in [
          personalUrl,
          personalUrl.substring(0, personalUrl.length - 1),
        ]) {
          final client = DandanplayClient(
            web: web,
            server: url,
            appId: 'official',
            appSecret: 'secret',
          );
          final found = await client.searchAnime(movie.keyword);
          final best = rankAnime(found, movie).first;
          expect(best.anime.title, '流浪地球(2019)【华语电影】from tencent');
          expect(best.score, greaterThanOrEqualTo(autoMatchThreshold));
          final episode = (await client.episodes(best.anime.id)).single;
          final comments = await client.comments(episode.id);
          expect(comments.single.time, const Duration(milliseconds: 1250));
          expect(comments.single.color, 13469695);
        }
        for (final request in web.requests) {
          expect(request.url.host, 'smart.uhdnow.com');
          expect(request.headers, {'Accept': 'application/json'});
        }
      },
    );

    test(
      'UHD fails closed on missing credentials and hides server echoes',
      () async {
        final web = FakeWeb({
          '/api/v1/danmu/test-personal-key/api/v2/search/anime': {
            'success': false,
            'errorMessage': 'invalid $personalUrl',
          },
        });
        for (final url in [
          uhdDanmakuRoot,
          personalUrl.replaceFirst('https:', 'http:'),
          '${personalUrl}extra',
          '$personalUrl?unwanted=1',
        ]) {
          expect(
            () => DandanplayClient(web: web, server: url),
            throwsA(isA<DanmakuException>()),
          );
        }
        expect(web.requests, isEmpty);
        final client = DandanplayClient(web: web, server: personalUrl);
        await expectLater(
          client.searchAnime('测试'),
          throwsA(
            isA<DanmakuException>().having(
              (e) => e.message,
              'message',
              allOf(contains('UHD'), isNot(contains('test-personal-key'))),
            ),
          ),
        );
      },
    );

    test(
      'signs with Base64 of the SHA-256 digest of id, time, path and secret',
      () {
        expect(
          DandanplayClient.signature(
            appId: 'testapp',
            timestamp: 1700000000,
            path: '/api/v2/comment/123450001',
            appSecret: 'secret',
          ),
          'r9sm+WXYBrok2WQuYnyvGMXxkX0Qtibrg691bgltLZ0=',
        );
        final client = DandanplayClient(
          web: FakeWeb({}),
          appId: 'testapp',
          appSecret: 'secret',
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000),
        );
        final headers = client.signatureHeaders(
          client.endpoint('/api/v2/comment/123450001', {'withRelated': 'true'}),
        );
        expect(headers, {
          'X-AppId': 'testapp',
          'X-Timestamp': '1700000000',
          'X-Signature': 'r9sm+WXYBrok2WQuYnyvGMXxkX0Qtibrg691bgltLZ0=',
        });
        // Without credentials nothing is signed.
        expect(
          DandanplayClient(web: FakeWeb({}), appId: 'testapp').signatureHeaders(
            Uri.parse('https://api.dandanplay.net/api/v2/search/anime'),
          ),
          isEmpty,
        );
      },
    );

    test('a self-hosted server keeps its path prefix, signed in full', () {
      final client = DandanplayClient(
        web: FakeWeb({}),
        server: 'danmu.example.com/token123/',
        appId: 'a',
        appSecret: 'b',
        now: () => DateTime.fromMillisecondsSinceEpoch(0),
      );
      final url = client.endpoint('/api/v2/bangumi/42');
      expect(
        url.toString(),
        'https://danmu.example.com/token123/api/v2/bangumi/42',
      );
      expect(
        client.signatureHeaders(url)['X-Signature'],
        DandanplayClient.signature(
          appId: 'a',
          timestamp: 0,
          path: '/token123/api/v2/bangumi/42',
          appSecret: 'b',
        ),
      );
      expect(
        () => DandanplayClient(web: FakeWeb({}), server: 'ftp://x'),
        throwsA(isA<DanmakuException>()),
      );
    });

    test('searches, lists episodes and reads comments', () async {
      final web = FakeWeb({
        '/api/v2/search/anime?keyword=%E6%B5%8B%E8%AF%95': {
          'success': true,
          'animes': [
            {
              'animeId': 7,
              'animeTitle': '测试',
              'type': 'tvseries',
              'typeDescription': 'TV动画',
              'episodeCount': 12,
            },
            {'animeId': 0, 'animeTitle': '无效'},
          ],
        },
        '/api/v2/bangumi/7': {
          'bangumi': {
            'episodes': [
              {
                'episodeId': 70001,
                'episodeTitle': '第1话 开始',
                'episodeNumber': '1',
              },
              {'episodeId': 70002, 'episodeTitle': '第2话', 'episodeNumber': '2'},
            ],
          },
        },
        '/api/v2/comment/70002': {
          'count': 3,
          'comments': [
            {'cid': 1, 'p': '12.5,1,16777215,u1', 'm': '后来的'},
            {'cid': 2, 'p': '3.25,5,255,u2', 'm': ' 顶部 '},
            {'cid': 3, 'p': 'bad,1,0', 'm': '无效'},
          ],
        },
      });
      final client = DandanplayClient(web: web);
      final animes = await client.searchAnime('测试');
      expect(animes.single.title, '测试');
      expect(animes.single.isTv, isTrue);
      final episodes = await client.episodes(7);
      expect(episodes.map((e) => e.number), [1, 2]);
      final comments = await client.comments(70002);
      expect(comments.map((c) => c.text), ['顶部', '后来的']);
      expect(comments.first.mode, DanmakuMode.top);
      expect(comments.first.color, 255);
      expect(web.requests.last.url.queryParameters, {
        'withRelated': 'true',
        'chConvert': '0',
      });
      expect(web.requests.last.headers.containsKey('X-Signature'), isFalse);
    });

    test('explains refused and failed requests', () async {
      final client = DandanplayClient(web: FakeWeb({}));
      await expectLater(
        client.searchAnime('x'),
        throwsA(
          isA<DanmakuException>().having(
            (e) => e.message,
            'message',
            contains('HTTP 404'),
          ),
        ),
      );
    });
  });

  group('comments', () {
    test('parse modes, colors and times, sorted', () {
      final comments = parseDandanComments({
        'comments': [
          {'p': '5,4,16711680,a', 'm': '底部'},
          {'p': '1,6,0,a', 'm': '逆向'},
          {'p': '2,1', 'm': '  多余   空格 '},
          {'p': '3,1,0', 'm': ''},
          {'m': '没有时间'},
        ],
      });
      expect(comments.map((c) => c.text), ['逆向', '多余 空格', '底部']);
      expect(comments.map((c) => c.mode), [
        DanmakuMode.scroll,
        DanmakuMode.scroll,
        DanmakuMode.bottom,
      ]);
      expect(comments.last.color, 0xFF0000);
      expect(comments.first.time, const Duration(seconds: 1));
    });

    test('block words hide comments regardless of case', () {
      final words = parseBlockWords('剧透, SPOILER，前方高能\n ');
      expect(words, ['剧透', 'SPOILER', '前方高能']);
      final shown = filterDanmaku([
        comment(1, '别剧透啊'),
        comment(2, 'spoiler alert'),
        comment(3, '好看'),
        comment(4, '前方高能预警'),
      ], words);
      expect(shown.map((c) => c.text), ['好看']);
      expect(filterDanmaku([comment(1, 'a')], const []), hasLength(1));
    });
  });

  group('matching', () {
    test('UHD series preserve seasons and ignore category and provider when ranking', () {
      const target = DanmakuTarget(
        keyword: '庆余年',
        season: 2,
        episode: 3,
        seriesKey: 's',
      );
      final ranked = rankAnime(const [
        DandanAnime(
          id: 1,
          title: '庆余年(2019)【国产剧】from tencent',
          type: '国产剧',
          episodeCount: 46,
        ),
        DandanAnime(
          id: 2,
          title: '庆余年第二季(2024)【电视剧】from 360',
          type: '电视剧',
          episodeCount: 36,
        ),
        DandanAnime(
          id: 3,
          title: '别的剧(2024)【电视剧】from 360',
          type: '电视剧',
          episodeCount: 36,
        ),
      ], target);
      expect(ranked.first.anime.id, 2);
      expect(ranked.last.score, lessThan(autoMatchThreshold));
    });

    test('cleans names into keywords', () {
      expect(
        cleanTitle('Re:Zero kara Hajimeru Isekai Seikatsu'),
        'Re:Zero kara Hajimeru Isekai Seikatsu',
      );
      expect(cleanTitle('Re：从零开始的异世界生活'), 'Re：从零开始的异世界生活');
      expect(cleanTitle('进击的巨人：最终季'), '进击的巨人');
      expect(cleanTitle('Spider-Man: No Way Home'), 'Spider-Man');
      expect(
        cleanTitle(
          '[Nekomoe kissaten][Re Zero kara Hajimeru Isekai Seikatsu][01][1080p].mkv',
        ),
        'Re Zero kara Hajimeru Isekai Seikatsu',
      );
      expect(cleanTitle('[字幕组] 鬼灭之刃 - 01 [1080p]'), '鬼灭之刃');
      expect(cleanTitle('【喵萌奶茶屋】鬼灭之刃 第3集'), '鬼灭之刃');
      expect(cleanTitle('Show.Name.S01E02.1080p.WEB-DL.mkv'), 'Show Name');
      expect(cleanTitle('Some.Movie.2020.1080p.DTS-HD.mkv'), 'Some Movie');
      expect(cleanTitle('Blade Runner 2049'), 'Blade Runner 2049');
      expect(cleanTitle('1917.2019.2160p.mkv'), '1917');
      expect(cleanTitle('名侦探柯南 - 1080p'), '名侦探柯南');
      expect(cleanTitle('间谍过家家 (2022)'), '间谍过家家');
      expect(cleanTitle('Fate/stay night EP05'), 'Fate/stay night');
    });

    test('reads episode and season numbers from names', () {
      expect(episodeInName('Show.Name.S01E05.1080p.mkv'), 5);
      expect(episodeInName('[Group][Title][07][1080p].mkv'), 7);
      expect(episodeInName('Title - 12 [1080p]'), 12);
      expect(episodeInName('鬼灭之刃 第8集'), 8);
      expect(episodeInName('第十二话 决战'), 12);
      expect(episodeInName('Title EP09'), 9);
      expect(episodeInName('Movie 2019'), isNull);
      expect(seasonInTitle('鬼灭之刃 第二季'), 2);
      expect(seasonInTitle('Attack on Titan Season 3'), 3);
      expect(seasonInTitle('Mushoku Tensei 2nd Season'), 2);
      expect(seasonInTitle('鬼灭之刃'), isNull);
    });

    final tv = DanmakuTarget(
      keyword: '鬼灭之刃',
      seriesKey: 's',
      episode: 3,
      season: 1,
    );
    const series = DandanAnime(
      id: 1,
      title: '鬼灭之刃',
      type: 'tvseries',
      episodeCount: 26,
    );
    const movie = DandanAnime(
      id: 2,
      title: '鬼灭之刃 剧场版 无限列车篇',
      type: 'movie',
      episodeCount: 1,
    );
    const live = DandanAnime(
      id: 3,
      title: '鬼灭之刃 真人版',
      type: 'jpdrama',
      episodeCount: 8,
    );
    const second = DandanAnime(
      id: 4,
      title: '鬼灭之刃 第二季',
      type: 'tvseries',
      episodeCount: 18,
    );

    test('scores titles: exact, type, live action, episodes and season', () {
      final ranked = rankAnime([movie, live, second, series], tv);
      expect(ranked.first.anime.id, series.id);
      expect(ranked.first.score, greaterThanOrEqualTo(autoMatchThreshold));
      expect(scoreAnime(movie, tv), lessThan(scoreAnime(second, tv)));
      expect(scoreAnime(live, tv), lessThan(autoMatchThreshold));
      expect(scoreAnime(live, tv), lessThan(scoreAnime(series, tv)));
      // The second season wins for season 2.
      final seasonTwo = DanmakuTarget(
        keyword: '鬼灭之刃',
        seriesKey: 's',
        episode: 3,
        season: 2,
      );
      expect(rankAnime([series, second], seasonTwo).first.anime.id, second.id);
      // A movie target prefers the theatrical entry.
      const film = DanmakuTarget(
        keyword: '鬼灭之刃 剧场版 无限列车篇',
        seriesKey: 'm',
        movie: true,
      );
      expect(rankAnime([series, movie], film).first.anime.id, movie.id);
      // An episode beyond the title's count counts against it.
      const late = DanmakuTarget(keyword: '鬼灭之刃', seriesKey: 's', episode: 30);
      expect(scoreAnime(series, late), lessThan(scoreAnime(series, tv)));
    });

    test('maps episodes by number, title, then position', () {
      const episodes = [
        DandanEpisode(id: 11, title: '第1话 开端', number: 1),
        DandanEpisode(id: 12, title: '第2话', number: 2),
        DandanEpisode(id: 13, title: '第3话 决意'),
        DandanEpisode(id: 14, title: '特别篇'),
      ];
      expect(pickEpisode(episodes, number: 2)?.id, 12);
      expect(pickEpisode(episodes, number: 3)?.id, 13);
      expect(pickEpisode(episodes, number: 4)?.id, 14);
      expect(pickEpisode(episodes, number: 1, delta: 1)?.id, 12);
      expect(pickEpisode(episodes, number: 9), isNull);
      expect(pickEpisode(episodes, movie: true)?.id, 11);
      expect(pickEpisode(episodes), isNull);
      expect(episodeNumberOf(episodes[2], episodes), 3);
      expect(episodeNumberOf(episodes[3], episodes), 4);
    });

    test('targets Emby episodes by series and direct files by name', () {
      const item = EmbyItem(
        id: 'e2',
        name: '第2集',
        type: 'Episode',
        seriesId: 'series-1',
        seriesName: '[字幕组] 测试动画',
        seasonNumber: 1,
        episodeNumber: 2,
      );
      final target = danmakuTarget(item);
      expect(target.keyword, '测试动画');
      expect(target.episode, 2);
      expect(target.seriesKey, 'series:series-1');
      expect(target.movie, isFalse);
      const file = EmbyItem(id: 'f', name: 'x', type: 'Video');
      final direct = danmakuTarget(
        file,
        fileName: '[Sub] 测试动画 - 05 [1080p].mkv',
      );
      expect(direct.keyword, '测试动画');
      expect(direct.episode, 5);
      expect(direct.movie, isFalse);
      const film = EmbyItem(id: 'm', name: '你的名字。', type: 'Movie');
      expect(danmakuTarget(film).movie, isTrue);
    });
  });

  group('layout', () {
    const options = DanmakuLayoutOptions(
      width: 1000,
      height: 400,
      lineHeight: 20,
      area: 0.5,
      gap: 16,
    );

    test('uses the display area for lanes', () {
      expect(options.laneCount, 10);
      expect(
        const DanmakuLayoutOptions(
          width: 1000,
          height: 400,
          lineHeight: 20,
          area: 0.25,
        ).laneCount,
        5,
      );
      expect(
        const DanmakuLayoutOptions(
          width: 0,
          height: 400,
          lineHeight: 20,
        ).laneCount,
        0,
      );
    });

    test('simultaneous comments take separate lanes and move left', () {
      final engine = layout()..configure(options);
      engine.setComments([for (var i = 0; i < 5; i++) comment(1, '弹幕$i')]);
      engine.advance(Duration.zero);
      engine.advance(const Duration(seconds: 1));
      expect(engine.active.map((item) => item.lane), [0, 1, 2, 3, 4]);
      expect(engine.active.map((item) => item.y), [0, 20, 40, 60, 80]);
      final item = engine.active.first;
      expect(item.x(const Duration(seconds: 1), 1000), 1000);
      expect(item.x(const Duration(seconds: 2), 1000), lessThan(1000));
    });

    test('caps how many comments are on screen', () {
      final engine = layout()
        ..configure(
          const DanmakuLayoutOptions(
            width: 1000,
            height: 1000,
            lineHeight: 20,
            area: 1,
            maxOnScreen: 30,
          ),
        );
      engine.setComments([for (var i = 0; i < 40; i++) comment(1, '$i')]);
      engine.advance(Duration.zero);
      engine.advance(const Duration(seconds: 1));
      expect(engine.active, hasLength(30));
      expect(engine.dropped, 10);
    });

    test('drops what would overlap unless overlap is allowed', () {
      List<DanmakuComment> burst() => [
        for (var i = 0; i < 5; i++) comment(1, 'x$i'),
      ];
      final released = <String>[];
      final strict = layout(released: released)
        ..configure(
          const DanmakuLayoutOptions(
            width: 1000,
            height: 40,
            lineHeight: 20,
            area: 1,
          ),
        )
        ..setComments(burst())
        ..advance(Duration.zero)
        ..advance(const Duration(seconds: 1));
      expect(strict.active, hasLength(2));
      expect(strict.dropped, 3);
      final loose = layout()
        ..configure(
          const DanmakuLayoutOptions(
            width: 1000,
            height: 40,
            lineHeight: 20,
            area: 1,
            preventOverlap: false,
          ),
        )
        ..setComments(burst())
        ..advance(Duration.zero)
        ..advance(const Duration(seconds: 1));
      expect(loose.active, hasLength(5));
    });

    test('a long comment does not catch up a short one in its lane', () {
      final engine = layout()..configure(options);
      engine.setComments([
        comment(0.001, 'short12345'),
        comment(2, 'x' * 90),
        comment(2, 'tiny567890'),
      ]);
      engine.advance(Duration.zero);
      engine.advance(const Duration(seconds: 1));
      engine.advance(const Duration(seconds: 2));
      final lanes = {
        for (final item in engine.active) item.comment.text: item.lane,
      };
      expect(lanes['short12345'], 0);
      // The 900px comment moves faster and would reach the first one.
      expect(lanes['x' * 90], 1);
      // An equally short one can follow in the same lane.
      expect(lanes['tiny567890'], 0);
    });

    test('top and bottom comments stack from their edge and expire', () {
      final released = <String>[];
      final engine = layout(released: released)..configure(options);
      engine.setComments([
        comment(1, 'top1', mode: DanmakuMode.top),
        comment(1.5, 'top2', mode: DanmakuMode.top),
        comment(1, 'bottom', mode: DanmakuMode.bottom),
        comment(6, 'later', mode: DanmakuMode.top),
      ]);
      engine.advance(Duration.zero);
      engine.advance(const Duration(seconds: 1));
      engine.advance(const Duration(seconds: 2));
      final byText = {
        for (final item in engine.active) item.comment.text: item,
      };
      expect(byText['top1']!.y, 0);
      expect(byText['top2']!.y, 20);
      expect(byText['bottom']!.y, 380);
      expect(
        byText['top1']!.x(const Duration(seconds: 2), 1000),
        (1000 - 40) / 2,
      );
      engine.advance(const Duration(seconds: 3, milliseconds: 400));
      engine.advance(const Duration(seconds: 4, milliseconds: 800));
      engine.advance(const Duration(seconds: 6));
      // top1 and bottom ended at 5 s, top2 at 5.5 s; lane 0 is free again.
      expect(released, containsAll(['top1', 'bottom', 'top2']));
      expect(engine.active.single.comment.text, 'later');
      expect(engine.active.single.lane, 0);
    });

    test('pausing holds positions and seeking restarts the screen', () {
      final released = <String>[];
      final engine = layout(released: released)..configure(options);
      engine.setComments([comment(1, 'a'), comment(30, 'b')]);
      engine.advance(Duration.zero);
      engine.advance(const Duration(seconds: 1));
      engine.advance(const Duration(seconds: 2));
      final x = engine.active.single.x(engine.time!, 1000);
      engine.advance(const Duration(seconds: 2));
      expect(engine.active.single.x(engine.time!, 1000), x);
      // A jump of more than 1.5 s is a seek.
      engine.advance(const Duration(seconds: 29));
      expect(engine.active, isEmpty);
      expect(released, ['a']);
      engine.advance(const Duration(seconds: 30));
      expect(engine.active.single.comment.text, 'b');
      // Going back is a seek too.
      engine.advance(const Duration(seconds: 1));
      expect(engine.active, isEmpty);
    });

    test('the clock runs at the playback rate and reports seeks', () {
      final watch = FakeStopwatch();
      final clock = DanmakuClock(watch);
      expect(
        clock.sync(const Duration(seconds: 10), playing: true, rate: 1),
        isTrue,
      );
      watch.micros += 500000;
      expect(clock.now(), const Duration(milliseconds: 10500));
      clock.sync(const Duration(milliseconds: 10500), playing: true, rate: 2);
      watch.micros += 500000;
      expect(clock.now(), const Duration(milliseconds: 11500));
      // A report 100 ms behind eases the clock instead of jumping.
      expect(
        clock.sync(const Duration(milliseconds: 11400), playing: true, rate: 2),
        isFalse,
      );
      expect(clock.now(), const Duration(milliseconds: 11475));
      clock.sync(const Duration(milliseconds: 11475), playing: false, rate: 2);
      watch.micros += 2000000;
      expect(clock.now(), const Duration(milliseconds: 11475));
      expect(
        clock.sync(const Duration(seconds: 40), playing: false, rate: 1),
        isTrue,
      );
    });
  });

  group('settings', () {
    test('UHD migrates private URLs, isolates manual picks and clears credentials on reset', () async {
      final preferences = MemoryPreferenceStore();
      final secrets = MemorySecretStore();
      DanmakuStore create() =>
          DanmakuStore(preferences: preferences, secrets: secrets);
      await preferences.write(
        'danmaku.settings',
        jsonEncode({'enabled': true, 'server': personalUrl}),
      );
      final store = create();
      await store.load();
      expect(store.settings.server, personalUrl);
      expect(secrets.values.values, contains(personalUrl));
      await store.savePick(
        'series:1',
        const DanmakuPick(animeId: 7, animeTitle: '三体'),
      );
      await store.update(store.settings.copyWith(speed: 1.2));
      expect(
        preferences.values.values.join(),
        isNot(contains('test-personal-key')),
      );
      final restored = create();
      await restored.load();
      expect(restored.settings.server, personalUrl);
      expect(restored.pick('series:1')?.animeId, 7);
      final missing = DanmakuStore(
        preferences: preferences,
        secrets: MemorySecretStore(),
      );
      await missing.load();
      expect(uhdDanmakuError(missing.settings.server), isNotNull);
      await restored.update(
        restored.settings.copyWith(server: defaultDanmakuServer),
      );
      expect(restored.pick('series:1'), isNull);
      expect(secrets.values, isEmpty);
    });

    test('persist with the secret kept apart, plus per-series data', () async {
      final preferences = MemoryPreferenceStore();
      final secrets = MemorySecretStore();
      final store = DanmakuStore(preferences: preferences, secrets: secrets);
      await store.load();
      expect(store.settings.enabled, isFalse);
      expect(store.settings.area, 0.5);
      expect(store.settings.server, defaultDanmakuServer);
      await store.update(
        store.settings.copyWith(
          enabled: true,
          appId: 'id',
          fontScale: 3,
          blockWords: ['剧透'],
          offset: const Duration(seconds: 9),
          density: DanmakuDensity.dense,
        ),
      );
      await store.setAppSecret(' s3cret ');
      await store.saveSeriesOffset(
        'series:1',
        const Duration(milliseconds: -1500),
      );
      await store.savePick(
        'series:1',
        const DanmakuPick(animeId: 9, animeTitle: '测试', episodeDelta: 12),
      );
      expect(preferences.values.values.join(), isNot(contains('s3cret')));
      expect(secrets.values.values.single, 's3cret');

      final again = DanmakuStore(preferences: preferences, secrets: secrets);
      await again.load();
      expect(again.settings.enabled, isTrue);
      expect(again.settings.fontScale, 2);
      expect(again.settings.offset, const Duration(seconds: 5));
      expect(again.settings.blockWords, ['剧透']);
      expect(again.settings.density, DanmakuDensity.dense);
      expect(again.appSecret, 's3cret');
      expect(
        again.seriesOffset('series:1'),
        const Duration(milliseconds: -1500),
      );
      expect(again.pick('series:1')?.episodeDelta, 12);
      expect(again.seriesOffset('series:2'), isNull);
      await again.savePick('series:1', null);
      expect(again.pick('series:1'), isNull);
      expect(again.seriesOffset('series:1'), isNotNull);
    });
  });
}
