import 'dart:convert';
import 'dart:typed_data';

import 'package:maokai/subtitles/web_client.dart';

/// The parts of Douban's site search that the lookup reads, as served for
/// `www.douban.com/search?cat=1002&q=tt0111161`.
const doubanSearchHtml = '''
<div class="result-list">
  <div class="result">
    <div class="pic">
      <a class="nbg" href="https://www.douban.com/link2/?type=search&amp;pos=0&amp;query=tt0111161&amp;cat_id=1002&amp;url=https%3A%2F%2Fmovie.douban.com%2Fsubject%2F1292052%2F" target="_blank" onclick="moreurl(this,{i: '0', query: 'tt0111161', from: 'dou_search_movie', sid: 1292052, qcat: '1002'})" title="The Shawshank Redemption" ><img src="https://img3.doubanio.com/view/photo/s_ratio_poster/public/p2936346968.jpg"></a>
    </div>
    <div class="content">
      <div class="title">
        <h3>
            <span>[电影]</span>
            &nbsp;<a href="https://www.douban.com/link2/?type=search&amp;pos=0&amp;query=tt0111161&amp;cat_id=1002&amp;url=https%3A%2F%2Fmovie.douban.com%2Fsubject%2F1292052%2F" target="_blank" onclick="moreurl(this,{i: '0', query: 'tt0111161', from: 'dou_search_movie', sid: 1292052, qcat: '1002'})" >肖申克的救赎 </a>
        </h3>
        <div class="rating-info">
          <span class="rating_nums">9.7</span>
          <span>(3369578人评价)</span>
        </div>
      </div>
    </div>
  </div>
</div>
''';

const emptySearchHtml = '<div class="search-result"></div>';

Map<String, Object?> rexxarFilm() => {
  'id': '1292052',
  'title': '肖申克的救赎',
  'original_title': 'The Shawshank Redemption',
  'year': '1994',
  'is_tv': false,
  'type': 'movie',
  'rating': {'count': 3369577, 'max': 10, 'star_count': 5.0, 'value': 9.7},
  'genres': ['剧情', '犯罪'],
  'countries': ['美国'],
  'languages': ['英语'],
  'durations': ['142分钟'],
  'pubdate': ['2026-08-28(中国大陆)'],
  'episodes_count': 0,
  'directors': [
    {'name': '弗兰克·德拉邦特'},
  ],
  'actors': [
    {'name': '蒂姆·罗宾斯'},
    {'name': '摩根·弗里曼'},
  ],
  'aka': ['月黑高飞(港)', '刺激1995(台)', '肖申克的救赎'],
  'honor_infos': [
    {'kind': 'movie', 'rank': 1, 'title': '豆瓣电影Top250'},
  ],
  'intro': '一场谋杀案使银行家安迪蒙冤入狱。',
};

Map<String, Object?> rexxarSeason(String id, int season, double rating) => {
  'id': id,
  'title': '绝命毒师 第${['', '一', '二', '三'][season]}季',
  'original_title': 'Breaking Bad Season $season',
  'year': '${2007 + season}',
  'is_tv': true,
  'type': 'tv',
  'rating': {'count': 397365, 'max': 10, 'value': rating},
  'countries': ['美国'],
  'languages': ['英语', '西班牙语'],
  'episodes_count': season == 1 ? 7 : 13,
  'aka': [
    '制毒师 第${['', '一', '二', '三'][season]}季',
  ],
  'honor_infos': [
    {'kind': 'tv', 'rank': 7, 'title': '高分经典美剧榜'},
  ],
};

const breakingBadSuggestions = '''
[{"episode":"7","img":"","title":"绝命毒师 第一季","url":"https:\\/\\/movie.douban.com\\/subject\\/2373195\\/","type":"movie","year":"2008","sub_title":"Breaking Bad","id":"2373195"},
{"episode":"16","img":"","title":"绝命毒师  第五季","url":"","type":"movie","year":"2012","sub_title":"Breaking Bad ","id":"6952149"},
{"episode":"13","img":"","title":"绝命毒师  第二季","url":"","type":"movie","year":"2009","sub_title":"Breaking Bad ","id":"3586996"}]
''';

String imdbReply(String id, Map<String, Object?> resource) =>
    'imdb.rating.run(${jsonEncode({
      '@meta': {'operation': 'TitleRatings'},
      'resource': {'@type': 'imdb.api.title.ratings', 'id': '/title/$id/', ...resource},
    })})';

WebResponse reply(Uri url, Object body, {int status = 200, Uri? at}) =>
    WebResponse(
      statusCode: status,
      url: at ?? url,
      body: Uint8List.fromList(
        utf8.encode(body is String ? body : jsonEncode(body)),
      ),
    );

/// Answers requests from [handler] and keeps them for checking.
class FakeWeb implements WebClient {
  FakeWeb(this.handler);

  final WebResponse Function(Uri url, Map<String, String> headers) handler;
  final requests = <Uri>[];
  final headers = <Map<String, String>>[];

  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async {
    requests.add(url);
    this.headers.add(headers);
    return handler(url, headers);
  }
}

/// Douban and IMDb as they answered for these titles.
WebResponse sites(Uri url, Map<String, String> headers) {
  final path = url.path;
  switch (url.host) {
    case 'www.douban.com':
      return reply(
        url,
        url.queryParameters['q'] == 'tt0111161'
            ? doubanSearchHtml
            : url.queryParameters['q'] == 'tt0903747'
            ? doubanSearchHtml
                  .replaceAll('1292052', '2373195')
                  .replaceAll('[电影]', '[电视剧]')
            : emptySearchHtml,
      );
    case 'movie.douban.com':
      final query = url.queryParameters['q'];
      return reply(
        url,
        query == '绝命毒师'
            ? breakingBadSuggestions
            : query == '让子弹飞'
            ? '[{"episode":"","title":"让子弹飞","type":"movie","year":"2010","sub_title":"让子弹飞","id":"3742360"}]'
            : '[]',
      );
    case 'm.douban.com':
      return switch (path) {
        '/rexxar/api/v2/movie/1292052' => reply(url, rexxarFilm()),
        '/rexxar/api/v2/movie/3742360' => reply(url, {
          ...rexxarFilm(),
          'id': '3742360',
          'title': '让子弹飞',
          'original_title': '让子弹飞',
          'year': '2010',
          'honor_infos': [],
        }),
        '/rexxar/api/v2/tv/2373195' => reply(
          url,
          rexxarSeason('2373195', 1, 9.2),
        ),
        '/rexxar/api/v2/tv/3586996' => reply(
          url,
          rexxarSeason('3586996', 2, 9.4),
        ),
        _ => reply(url, {'msg': 'not found'}, status: 404),
      };
    case 'p.media-imdb.com':
      if (path.contains('tt0959621')) {
        return reply(
          url,
          imdbReply('tt0959621', {
            'title': 'Pilot',
            'titleType': 'tvEpisode',
            'season': 1,
            'episode': 1,
            'rating': 9.1,
            'ratingCount': 88241,
          }),
        );
      }
      if (path.contains('tt0111161')) {
        return reply(
          url,
          imdbReply('tt0111161', {
            'title': 'The Shawshank Redemption',
            'titleType': 'movie',
            'rating': 9.3,
            'ratingCount': 3269957,
            'topRank': 1,
            'bottomRank': 11928,
          }),
        );
      }
      return reply(
        url,
        '<Error><Code>AccessDenied</Code></Error>',
        status: 403,
      );
  }
  return reply(url, '', status: 404);
}
