import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/metadata/douban.dart';
import 'package:maokai/metadata/imdb.dart';
import 'package:maokai/metadata/ratings.dart';
import 'package:maokai/ui/external_ratings_view.dart';

import 'ratings_fakes.dart';

final logs = Directory.systemTemp.createTempSync('maokai-ratings-log');

ExternalRatings service(FakeWeb web, {RatingsCache? cache}) => ExternalRatings(
  web: web,
  cache: cache ?? RatingsCache.memory(),
  diagnostics: DiagnosticLog(supportDirectory: () async => logs),
);

void main() {
  tearDownAll(() => logs.deleteSync(recursive: true));
  liveRatings();

  group('Douban pages', () {
    test('site search gives the subject linked to an IMDb ID', () {
      expect(parseDoubanSearch(doubanSearchHtml), ['1292052']);
      expect(parseDoubanSearch(emptySearchHtml), isEmpty);
    });

    test('suggestions carry seasons, years and episode counts', () {
      final suggestions = parseDoubanSuggestions(breakingBadSuggestions);
      expect(suggestions.map((entry) => entry.id), [
        '2373195',
        '6952149',
        '3586996',
      ]);
      expect(suggestions.map((entry) => entry.season), [1, 5, 2]);
      expect(suggestions.first.year, 2008);
      expect(suggestions.first.episodes, 7);
      expect(() => parseDoubanSuggestions('<html>'), throwsFormatException);
    });

    test('seasons are read from Chinese and English titles', () {
      expect(doubanSeason('绝命毒师 第二季'), 2);
      expect(doubanSeason('老友记 第十季'), 10);
      expect(doubanSeason('海贼王 第二十一季'), 21);
      expect(doubanSeason('名侦探柯南 第 3 季'), 3);
      expect(doubanSeason('Breaking Bad Season 4'), 4);
      expect(doubanSeason('让子弹飞'), isNull);
      expect(doubanBaseTitle('绝命毒师  第五季'), '绝命毒师');
      expect(doubanBaseTitle('Breaking Bad Season 1'), 'Breaking Bad');
      expect(chineseNumber('十二'), 12);
      expect(chineseNumber('二十'), 20);
      expect(chineseNumber('一二'), isNull);
      expect(
        normalizeTitle('The Shawshank Redemption'),
        'theshawshankredemption',
      );
      expect(normalizeTitle('蜘蛛侠：纵横宇宙'), normalizeTitle('蜘蛛侠 纵横宇宙'));
    });

    test('a subject keeps its rating, honours and facts', () {
      final subject = DoubanSubject.fromRexxar(rexxarFilm())!;
      expect(subject.rating, 9.7);
      expect(subject.ratingCount, 3369577);
      expect(subject.honors, ['豆瓣电影Top250 No.1']);
      expect(subject.directors, ['弗兰克·德拉邦特']);
      expect(subject.languages, ['英语']);
      expect(subject.tv, isFalse);
      expect(
        subject.url.toString(),
        'https://movie.douban.com/subject/1292052/',
      );

      final copy = DoubanSubject.fromJson(
        jsonDecode(jsonEncode(subject.toJson())) as Map<String, Object?>,
      )!;
      expect(copy.rating, 9.7);
      expect(copy.honors, subject.honors);
      expect(copy.intro, subject.intro);

      final unrated = DoubanSubject.fromRexxar({
        ...rexxarFilm(),
        'rating': null,
      })!;
      expect(unrated.rating, isNull);
      expect(DoubanSubject.fromRexxar({'msg': 'x'}), isNull);

      final season = DoubanSubject.fromRexxar(rexxarSeason('3586996', 2, 9.4))!;
      expect(season.tv, isTrue);
      expect(season.season, 2);
      expect(season.episodes, 13);
    });
  });

  group('IMDb ratings', () {
    test('the widget data gives the rating, votes and Top 250 place', () {
      final rating = parseImdbRating(
        imdbReply('tt0111161', {
          'rating': 9.3,
          'ratingCount': 3269957,
          'topRank': 1,
        }),
        'tt0111161',
      )!;
      expect(rating.rating, 9.3);
      expect(rating.votes, 3269957);
      expect(rating.rank, 1);
      expect(rating.chart, 'Top 250');
      expect(rating.url.toString(), 'https://www.imdb.com/title/tt0111161/');

      final unranked = parseImdbRating(
        imdbReply('tt0185183', {
          'rating': 2.5,
          'ratingCount': 85461,
          'topRank': 7027,
        }),
        'tt0185183',
      )!;
      expect(unranked.rank, isNull);

      final series = parseImdbRating(
        imdbReply('tt0903747', {
          'rating': 9.5,
          'ratingCount': 2710761,
          'otherRanks': [
            {'label': 'Top 250 TV', 'rank': 1, 'rankType': 'topTv'},
          ],
        }),
        'tt0903747',
      )!;
      expect((series.chart, series.rank), ('Top 250 TV', 1));

      expect(
        parseImdbRating(imdbReply('tt1', {'canRate': true}), 'tt1'),
        isNull,
      );
      expect(() => parseImdbRating('<html>', 'tt1'), throwsFormatException);
      expect(isImdbId('tt0111161'), isTrue);
      expect(isImdbId('0111161'), isFalse);
    });
  });

  group('lookups', () {
    test('a film is found through its IMDb ID and then kept', () async {
      final web = FakeWeb(sites);
      final ratings = service(web);
      const query = DoubanQuery(
        imdbId: 'tt0111161',
        titles: ['The Shawshank Redemption'],
        year: 1994,
      );

      final subject = await ratings.douban(query);
      final imdb = await ratings.imdb('tt0111161');
      expect(subject?.id, '1292052');
      expect(subject?.rating, 9.7);
      expect(imdb?.rating, 9.3);
      expect(web.requests.map((url) => url.host), [
        'www.douban.com',
        'm.douban.com',
        'p.media-imdb.com',
      ]);
      expect(web.requests[1].path, '/rexxar/api/v2/movie/1292052');
      expect(
        web.headers[1]['Referer'],
        'https://m.douban.com/movie/subject/1292052/',
      );
      expect(
        web.requests[2].toString(),
        'https://p.media-imdb.com/static-content/documents/v1/title/tt0111161/'
        'ratings%3Fjsonp=imdb.rating.run:imdb.api.title.ratings/data.json',
      );

      await ratings.douban(query);
      await ratings.imdb('tt0111161');
      expect(web.requests, hasLength(3), reason: 'answers come from the cache');
    });

    test('titles without IDs need the same name and year', () async {
      final web = FakeWeb(sites);
      final ratings = service(web);

      final found = await ratings.douban(
        const DoubanQuery(titles: ['让子弹飞'], year: 2010),
      );
      expect(found?.id, '3742360');

      final wrongYear = await ratings.douban(
        const DoubanQuery(titles: ['让子弹飞'], year: 1990),
      );
      expect(wrongYear, isNull);
    });

    test('a server Douban ID skips the search', () async {
      final web = FakeWeb(sites);
      final subject = await service(web)
          .douban(DoubanQuery(doubanId: doubanIdOf({'doubanid': '1292052'})));
      expect(subject?.title, '肖申克的救赎');
      expect(web.requests.single.host, 'm.douban.com');
    });

    test('a series season is found from the first season', () async {
      final web = FakeWeb(sites);
      final ratings = service(web);

      final first = await ratings.douban(
        const DoubanQuery(imdbId: 'tt0903747', titles: ['绝命毒师'], tv: true),
      );
      expect((first?.id, first?.season), ('2373195', 1));

      final second = await ratings.douban(
        const DoubanQuery(
          imdbId: 'tt0903747',
          titles: ['绝命毒师'],
          tv: true,
          season: 2,
        ),
      );
      expect((second?.id, second?.season, second?.rating), ('3586996', 2, 9.4));
      expect(web.requests.map((url) => '${url.host}${url.path}').skip(2), [
        'movie.douban.com/j/subject_suggest',
        'm.douban.com/rexxar/api/v2/tv/3586996',
      ], reason: 'the IMDb link and the first season come from the cache');

      final missing = await ratings.douban(
        const DoubanQuery(
          imdbId: 'tt0903747',
          titles: ['绝命毒师'],
          tv: true,
          season: 9,
        ),
      );
      expect(missing?.id, '2373195', reason: 'falls back to the first season');
    });

    test('a check page or an error is not remembered', () async {
      var blocked = true;
      final web = FakeWeb((url, headers) {
        if (blocked && url.host == 'www.douban.com') {
          return reply(
            url,
            '<html>请验证</html>',
            at: Uri.parse('https://sec.douban.com/c?r=x'),
          );
        }
        return sites(url, headers);
      });
      final ratings = service(web);
      const query = DoubanQuery(imdbId: 'tt0111161');

      expect(await ratings.douban(query), isNull);
      blocked = false;
      expect((await ratings.douban(query))?.id, '1292052');
    });

    test('titles IMDb has no rating for are remembered for a day', () async {
      var now = DateTime(2026, 12, 1);
      final web = FakeWeb(sites);
      final ratings = service(
        web,
        cache: RatingsCache.memory(clock: () => now),
      );

      expect(await ratings.imdb('tt9999999'), isNull);
      expect(await ratings.imdb('tt9999999'), isNull);
      expect(web.requests, hasLength(1));

      now = now.add(const Duration(days: 1, minutes: 1));
      await ratings.imdb('tt9999999');
      expect(web.requests, hasLength(2));
    });
  });

  group('cache', () {
    test('entries survive a restart, expire and make room', () async {
      final folder = await Directory.systemTemp.createTemp('maokai-ratings');
      addTearDown(() => folder.delete(recursive: true));
      final file = File('${folder.path}/external_ratings.json');
      var now = DateTime(2026, 12, 1);

      final cache = RatingsCache(
        file: () async => file,
        clock: () => now,
        capacity: 2,
      );
      await cache.write('a', {'id': '1'}, const Duration(days: 3));
      now = now.add(const Duration(minutes: 1));
      await cache.write('b', {'id': '2'}, const Duration(days: 30));

      final reopened = RatingsCache(file: () async => file, clock: () => now);
      expect(await reopened.read('a'), {'id': '1'});
      expect(await reopened.read('b'), {'id': '2'});

      now = now.add(const Duration(minutes: 1));
      await cache.write('c', {'id': '3'}, const Duration(days: 30));
      expect(await cache.read('a'), isNull, reason: 'the oldest made room');
      expect(await cache.read('c'), {'id': '3'});

      now = now.add(const Duration(days: 4));
      expect(await cache.read('b'), {'id': '2'});
      expect(await cache.read('c'), {'id': '3'});
      now = now.add(const Duration(days: 30));
      expect(await cache.read('b'), isNull);

      await file.writeAsString('not json');
      final damaged = RatingsCache(file: () async => file, clock: () => now);
      expect(await damaged.read('b'), isNull);
    });
  });

  group('detail facts', () {
    const film = EmbyItem(
      id: 'film',
      name: 'The Shawshank Redemption',
      type: 'Movie',
      productionYear: 1994,
      originalTitle: 'The Shawshank Redemption',
      productionLocations: ['United States of America'],
      providerIds: {'imdb': 'tt0111161', 'tmdb': '278'},
      people: [
        EmbyPerson(id: 'd', name: 'Frank Darabont', type: 'Director'),
        EmbyPerson(id: 'd', name: 'Frank Darabont', type: 'Writer'),
        EmbyPerson(id: 'a', name: 'Tim Robbins', type: 'Actor'),
      ],
    );

    test('Douban adds the Chinese title, aliases, places and languages', () {
      final douban = DoubanSubject.fromRexxar(rexxarFilm());
      final facts = {
        for (final fact in detailFacts(film, douban: douban))
          fact.label: fact.value,
      };
      expect(facts['中文名'], '肖申克的救赎');
      expect(facts.containsKey('原名'), isFalse, reason: 'same as the name');
      expect(facts['又名'], '月黑高飞(港) / 刺激1995(台)');
      expect(facts['导演'], 'Frank Darabont');
      expect(facts['编剧'], 'Frank Darabont');
      expect(
        facts.containsKey('主演'),
        isFalse,
        reason: 'the cast shelf has them',
      );
      expect(facts['国家/地区'], '美国');
      expect(facts['语言'], '英语');
      expect(facts['上映日期'], '2026-08-28(中国大陆)');

      final plain = {
        for (final fact in detailFacts(film)) fact.label: fact.value,
      };
      expect(plain['国家/地区'], 'United States of America');
      expect(plain.containsKey('中文名'), isFalse);
    });

    test('a Chinese film shows its original title once', () {
      const chinese = EmbyItem(
        id: 'x',
        name: '霸王别姬',
        type: 'Movie',
        originalTitle: 'Farewell My Concubine',
      );
      final facts = detailFacts(chinese);
      expect(facts.map((fact) => fact.label), ['原名']);
      expect(facts.single.value, 'Farewell My Concubine');
    });

    test('links prefer the server and only open web pages', () {
      const item = EmbyItem(
        id: 'film',
        name: '星际旅程',
        type: 'Movie',
        providerIds: {
          'imdb': 'tt0816692',
          'tmdb': '157336',
          'douban': '1889243',
        },
        externalUrls: [
          EmbyLink(name: 'IMDb', url: 'https://www.imdb.com/title/tt0816692'),
          EmbyLink(
            name: 'Trakt',
            url: 'https://trakt.tv/search/imdb/tt0816692',
          ),
          EmbyLink(name: 'Evil', url: 'javascript:alert(1)'),
        ],
      );
      final links = detailLinks(item);
      expect(links.map((link) => link.label), ['豆瓣', 'IMDb', 'Trakt', 'TMDb']);
      expect(
        links[0].url.toString(),
        'https://movie.douban.com/subject/1889243/',
      );
      expect(links[1].id, 'tt0816692');
      expect(
        links[3].url.toString(),
        'https://www.themoviedb.org/movie/157336',
      );
    });

    test('rating counts read naturally', () {
      expect(ratingCountLabel(3369577, '人评价'), '337 万人评价');
      expect(ratingCountLabel(397365, '人评价'), '39.7 万人评价');
      expect(ratingCountLabel(8521, '人评价'), '8521 人评价');
      expect(ratingCountLabel(250000000, '人评分'), '2.5 亿人评分');
    });
  });
}

/// Asks the real Douban and IMDb, so it runs only when asked for:
/// `MAOKAI_LIVE_RATINGS=1 flutter test test/external_ratings_test.dart`.
void liveRatings() {
  final live = Platform.environment['MAOKAI_LIVE_RATINGS'] == '1';
  test(
    'the real Douban and IMDb answer for a film and a season',
    () async {
      final ratings = ExternalRatings(
        cache: RatingsCache.memory(),
        diagnostics: DiagnosticLog(supportDirectory: () async => logs),
      );
      final film = await ratings.douban(
        const DoubanQuery(
          imdbId: 'tt0111161',
          titles: ['The Shawshank Redemption'],
          year: 1994,
        ),
      );
      expect(film?.id, '1292052');
      expect(film?.rating, greaterThan(9));
      expect(film?.honors, contains(startsWith('豆瓣电影Top250')));

      final season = await ratings.douban(
        const DoubanQuery(
          imdbId: 'tt0903747',
          titles: ['Breaking Bad'],
          year: 2008,
          tv: true,
          season: 2,
        ),
      );
      expect(season?.season, 2);
      expect(season?.title, contains('绝命毒师'));

      final byTitle = await ratings.douban(
        const DoubanQuery(titles: ['让子弹飞'], year: 2010),
      );
      expect(byTitle?.id, '3742360');

      final imdb = await ratings.imdb('tt0111161');
      expect(imdb?.rating, greaterThan(9));
      expect((imdb?.chart, imdb?.rank), ('Top 250', 1));
      expect(await ratings.imdb('tt0959621'), isNotNull, reason: 'an episode');
      expect(await ratings.imdb('tt9999999999'), isNull);
    },
    skip: live ? false : 'set MAOKAI_LIVE_RATINGS=1 to ask the real sites',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
