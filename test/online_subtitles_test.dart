import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/subtitle_cues.dart';
import 'package:maokai/subtitles/online_subtitles.dart';
import 'package:maokai/subtitles/subtitle_file.dart';
import 'package:maokai/subtitles/subtitle_library.dart';
import 'package:maokai/subtitles/subtitle_providers.dart';
import 'package:maokai/subtitles/text_encoding.dart';
import 'package:maokai/subtitles/web_client.dart';
import 'package:maokai/subtitles/zip_reader.dart';

// '中文字幕测试，第一句。' and '简体中文第二句' as GBK SubRip.
final gbkSrt = Uint8List.fromList([
  49, 13, 10, 48, 48, 58, 48, 48, 58, 48, 49, 44, 48, 48, 48, 32, 45, 45, 62, //
  32, 48, 48, 58, 48, 48, 58, 48, 50, 44, 53, 48, 48, 13, 10, 214, 208, 206,
  196, 215, 214, 196, 187, 178, 226, 202, 212, 163, 172, 181, 218, 210, 187,
  190, 228, 161, 163, 13, 10, 13, 10, 50, 13, 10, 48, 48, 58, 48, 48, 58, 48,
  51, 44, 48, 48, 48, 32, 45, 45, 62, 32, 48, 48, 58, 48, 48, 58, 48, 52, 44,
  48, 48, 48, 13, 10, 188, 242, 204, 229, 214, 208, 206, 196, 181, 218, 182,
  254, 190, 228, 13, 10,
]);

// '繁體中文字幕，測試。' and '這是第二句對白' as Big5 SubRip.
final big5Srt = Uint8List.fromList([
  49, 10, 48, 48, 58, 48, 48, 58, 48, 49, 44, 48, 48, 48, 32, 45, 45, 62, 32, //
  48, 48, 58, 48, 48, 58, 48, 50, 44, 48, 48, 48, 10, 193, 99, 197, 233, 164,
  164, 164, 229, 166, 114, 185, 245, 161, 65, 180, 250, 184, 213, 161, 67, 10,
  10, 50, 10, 48, 48, 58, 48, 48, 58, 48, 51, 44, 48, 48, 48, 32, 45, 45, 62,
  32, 48, 48, 58, 48, 48, 58, 48, 52, 44, 48, 48, 48, 10, 179, 111, 172, 79,
  178, 196, 164, 71, 165, 121, 185, 239, 165, 213, 10,
]);

/// Made with Python's zipfile: a folder, a stored readme, a deflated
/// Chinese subtitle and a stored English one.
final zipFixture = base64.decode(
  'UEsDBBQAAAAAAAAAIQAAAAAAAAAAAAAAAAAFAAAAZG9jcy9QSwMEFAAAAAAA+oB+XeF4cnsHAAAABwAAAA8AAABkb2NzL3JlYWRtZS50eHRyZWFkIG1lUEsDBBQAAAAIAPqAfl3Nh8A2MAAAADYAAAASAAAATW92aWUuMjAyMC5jaHMuc3J0M+QyMLACIUMdAwMDBV1dOwWogBFIgOtpX/fzPSuf9rS+bO95Pqvl6drpT3dO5QIAUEsDBBQAAAAAAPqAfl1MzPGpKAAAACgAAAASAAAATW92aWUuMjAyMC5lbmcuc3J0MQowMDowMDowMSwwMDAgLS0+IDAwOjAwOjAyLDAwMApFbmdsaXNoClBLAQIUAxQAAAAAAAAAIQAAAAAAAAAAAAAAAAAFAAAAAAAAAAAAAACAAQAAAABkb2NzL1BLAQIUAxQAAAAAAPqAfl3heHJ7BwAAAAcAAAAPAAAAAAAAAAAAAACAASMAAABkb2NzL3JlYWRtZS50eHRQSwECFAMUAAAACAD6gH5dzYfANjAAAAA2AAAAEgAAAAAAAAAAAAAAgAFXAAAATW92aWUuMjAyMC5jaHMuc3J0UEsBAhQDFAAAAAAA+oB+XUzM8akoAAAAKAAAABIAAAAAAAAAAAAAAIABtwAAAE1vdmllLjIwMjAuZW5nLnNydFBLBQYAAAAABAAEAPAAAAAPAQAAAAA=',
);

const srt =
    '1\n00:00:01,000 --> 00:00:02,000\n第一句\n\n'
    '2\n00:00:03,000 --> 00:00:04,500\n第二句\n';

class FakeWeb implements WebClient {
  FakeWeb(this.pages);

  final Map<String, Object> pages;
  final requests = <Uri>[];

  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async {
    requests.add(url);
    if (publicOnly && !isPublicHttpsUrl(url)) {
      throw const WebException('只允许公网 HTTPS 地址。');
    }
    final body = pages[url.toString()];
    if (body == null) {
      return WebResponse(statusCode: 404, url: url, body: Uint8List(0));
    }
    return WebResponse(
      statusCode: 200,
      url: url,
      body: body is Uint8List
          ? body
          : Uint8List.fromList(utf8.encode(body as String)),
    );
  }
}

class EmbyFake implements EmbyTransport {
  final requests = <String>[];
  var downloaded = false;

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
    requests.add('$method ${uri.path}');
    final path = uri.path;
    if (path.endsWith('/RemoteSearch/Subtitles/chi')) {
      return _json([
        {
          'Id': 'os-1',
          'Name': 'Movie.2020.chs.srt',
          'Format': 'srt',
          'ProviderName': 'Open Subtitles',
          'ThreeLetterISOLanguageName': 'chi',
          'DownloadCount': 12,
          'IsHashMatch': true,
        },
      ]);
    }
    if (method == 'POST' && path.endsWith('/RemoteSearch/Subtitles/os-1')) {
      downloaded = true;
      return EmbyTransportResponse(
        statusCode: 204,
        headers: const {},
        body: Uint8List(0),
      );
    }
    if (path.endsWith('/Items/movie')) {
      return _json({
        'Id': 'movie',
        'Name': 'Movie',
        'Type': 'Movie',
        'MediaSources': [
          {
            'Id': 'source',
            'MediaStreams': [
              {'Index': 0, 'Type': 'Video'},
              {'Index': 1, 'Type': 'Subtitle', 'Codec': 'srt'},
              if (downloaded)
                {
                  'Index': 2,
                  'Type': 'Subtitle',
                  'Codec': 'srt',
                  'IsExternal': true,
                },
            ],
          },
        ],
      });
    }
    if (path.endsWith('/Subtitles/2/Stream.srt')) {
      return EmbyTransportResponse(
        statusCode: 200,
        headers: const {},
        body: Uint8List.fromList(utf8.encode(srt)),
      );
    }
    return EmbyTransportResponse(
      statusCode: 404,
      headers: const {},
      body: Uint8List(0),
    );
  }

  @override
  void close() {}
}

void main() {
  group('text encodings', () {
    test('reads GBK and Big5 subtitles', () {
      final gbk = decodeSubtitleBytes(gbkSrt);
      expect(gbk.charset, SubtitleCharset.gb18030);
      expect(gbk.text, contains('中文字幕测试，第一句。'));
      expect(parseSubtitles(gbk.text).last.text, '简体中文第二句');

      final big5 = decodeSubtitleBytes(big5Srt);
      expect(big5.charset, SubtitleCharset.big5);
      expect(big5.text, contains('繁體中文字幕，測試。'));
      expect(parseSubtitles(big5.text).last.text, '這是第二句對白');
    });

    test(
      'reads byte-order marks, UTF-16 without one and four-byte GB18030',
      () {
        final utf8Bom = Uint8List.fromList([
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode('字幕'),
        ]);
        expect(decodeSubtitleBytes(utf8Bom).text, '字幕');
        final le = Uint8List.fromList([0xFF, 0xFE, 0x57, 0x5B, 0x55, 0x5E]);
        expect(decodeSubtitleBytes(le).text, '字幕');
        expect(decodeSubtitleBytes(le).charset, SubtitleCharset.utf16le);
        final be = Uint8List.fromList([0xFE, 0xFF, 0x5B, 0x57, 0x5E, 0x55]);
        expect(decodeSubtitleBytes(be).text, '字幕');
        final bare = Uint8List.fromList([
          for (final unit
              in '1\n00:00:01,000 --> 00:00:02,000\nHi 字\n'.codeUnits) ...[
            unit & 0xFF,
            unit >> 8,
          ],
        ]);
        expect(decodeSubtitleBytes(bare).charset, SubtitleCharset.utf16le);
        expect(decodeSubtitleBytes(bare).text, endsWith('Hi 字\n'));
        expect(
          decodeGb18030(Uint8List.fromList([168, 166, 162, 227, 0x80])).text,
          'é€€',
        );
        expect(
          decodeGb18030(Uint8List.fromList([0x81, 0x30, 0x81, 0x30])).text,
          '\u0080',
        );
        expect(decodeGb18030(Uint8List.fromList([0xFF])).errors, 1);
        final utf8Plain = Uint8List.fromList(utf8.encode('简体'));
        expect(decodeSubtitleBytes(utf8Plain).charset, SubtitleCharset.utf8);
      },
    );
  });

  group('archives and files', () {
    test('lists and extracts ZIP entries', () {
      final entries = readZipEntries(zipFixture);
      expect(entries.map((e) => e.name), [
        'docs/',
        'docs/readme.txt',
        'Movie.2020.chs.srt',
        'Movie.2020.eng.srt',
      ]);
      expect(entries.first.isDirectory, isTrue);
      expect(entries[2].method, 8);
      expect(utf8.decode(extractZipEntry(zipFixture, entries[1])), 'read me');
      expect(
        utf8.decode(extractZipEntry(zipFixture, entries[2])),
        contains('压缩包里的字幕'),
      );
      expect(
        () => extractZipEntry(zipFixture, entries[2], maxBytes: 10),
        throwsA(isA<ZipFormatException>()),
      );
      expect(
        () => readZipEntries(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<ZipFormatException>()),
      );
    });

    test('takes the first subtitle from an archive', () {
      final file = readSubtitleFile(zipFixture, name: 'download.zip');
      expect(file.name, 'Movie.2020.chs.srt');
      expect(file.format, 'srt');
      expect(file.text, contains('压缩包里的字幕'));
    });

    test('converts to UTF-8 and refuses pages, empty and unknown files', () {
      final gbk = readSubtitleFile(gbkSrt, name: 'a.srt');
      expect(gbk.charset, SubtitleCharset.gb18030);
      expect(gbk.text, contains('简体中文第二句'));
      SubtitleFileException failure(
        Uint8List bytes, {
        String? type,
        String name = 'x.srt',
      }) {
        try {
          readSubtitleFile(bytes, name: name, contentType: type);
        } on SubtitleFileException catch (error) {
          return error;
        }
        fail('accepted');
      }

      expect(failure(Uint8List(0)).message, contains('空文件'));
      expect(
        failure(Uint8List.fromList(utf8.encode('<!DOCTYPE html><p>404')))
            .message,
        contains('网页'),
      );
      expect(
        failure(
          Uint8List.fromList(utf8.encode(srt)),
          type: 'text/html',
        ).message,
        contains('网页'),
      );
      expect(
        failure(Uint8List.fromList(utf8.encode('just text'))).message,
        contains('没有读到字幕内容'),
      );
      expect(
        failure(
          Uint8List.fromList(utf8.encode('just text')),
          name: 'x.bin',
        ).message,
        contains('不是可识别'),
      );
      expect(
        failure(Uint8List.fromList([...'Rar!'.codeUnits, 1, 2])).message,
        contains('RAR'),
      );
      expect(
        subtitleFormatOf('[Script Info]\nTitle: x\n', name: 'a.ass'),
        'ass',
      );
      expect(subtitleFormatOf('WEBVTT\n\n00:01.000 --> 00:02.000\nx'), 'vtt');
    });

    test('shifts cues into SubRip', () {
      final cues = parseSubtitles(srt);
      final shifted = cuesToSrt(
        cues,
        offset: const Duration(milliseconds: -2500),
      );
      // The first cue ends before zero and goes.
      expect(shifted, startsWith('1\n00:00:00,500 --> 00:00:02,000\n第二句'));
      expect(
        cuesToSrt(cues, offset: const Duration(milliseconds: -1500)),
        startsWith('1\n00:00:00,000 --> 00:00:00,500\n第一句'),
      );
      expect(cuesToSrt(cues), contains('00:00:01,000 --> 00:00:02,000'));
    });
  });

  group('keywords and scores', () {
    test('prefer a release code, then the title with the episode', () {
      const movie = EmbyItem(
        id: 'm',
        name: 'Some Movie',
        type: 'Movie',
        productionYear: 2020,
      );
      expect(
        subtitleKeyword(subtitleSearchInfo(movie, path: '/media/ABC-123.mp4')),
        'ABC-123',
      );
      expect(
        subtitleKeyword(
          subtitleSearchInfo(
            movie,
            path: '/m/Some.Movie.2020.1080p.WEB-DL.DTS-HD.mkv',
          ),
        ),
        'Some Movie',
      );
      const episode = EmbyItem(
        id: 'e',
        name: '第2集',
        type: 'Episode',
        seriesName: '[字幕组] 测试剧',
        seasonNumber: 1,
        episodeNumber: 2,
      );
      expect(subtitleKeyword(subtitleSearchInfo(episode)), '测试剧 S01E02');
      final long = EmbyItem(id: 'l', name: 'x' * 120, type: 'Movie');
      expect(subtitleKeyword(subtitleSearchInfo(long)).length, 80);
      expect(releaseCodeIn('Movie.WEB-DL.H-264.mkv'), isNull);
      expect(releaseCodeIn('ssis-001 4K'), 'SSIS-001');
    });

    test('rank exact releases high and wrong episodes low', () {
      const movie = EmbyItem(
        id: 'm',
        name: 'Inception',
        type: 'Movie',
        productionYear: 2010,
      );
      final info = subtitleSearchInfo(
        movie,
        path: '/m/Inception.2010.1080p.BluRay.x264.mkv',
      );
      int score(String title, {bool hash = false}) => scoreSubtitle(
        OnlineSubtitleResult(
          provider: 'p',
          id: title,
          title: title,
          format: 'srt',
          hashMatch: hash,
        ),
        info,
      );
      expect(score('anything', hash: true), 98);
      expect(
        score('Inception.2010.1080p.BluRay.x264.chs.srt'),
        greaterThanOrEqualTo(85),
      );
      expect(score('Inception.2010.chs.srt'), inInclusiveRange(70, 84));
      expect(score('Unrelated.srt'), lessThan(50));
      expect(subtitleScoreLabel(90), '高匹配');
      expect(subtitleScoreLabel(72), '较好');
      expect(subtitleScoreLabel(55), '一般');

      const episode = EmbyItem(
        id: 'e',
        name: 'x',
        type: 'Episode',
        seriesName: 'Show',
        seasonNumber: 1,
        episodeNumber: 2,
      );
      final show = subtitleSearchInfo(episode);
      int episodeScore(String title) => scoreSubtitle(
        OnlineSubtitleResult(provider: 'p', id: title, title: title),
        show,
      );
      expect(
        episodeScore('Show.S01E02.srt'),
        greaterThan(episodeScore('Show.S01E03.srt') + 40),
      );
      expect(hasChineseSubtitleMark('Movie.2020.中字.mkv'), isTrue);
      expect(hasChineseSubtitleMark('Movie.2020.mkv'), isFalse);
    });
  });

  group('providers', () {
    test('Xunlei results keep https links once', () async {
      final web = FakeWeb({
        'https://api-shoulei-ssl.xunlei.com/oracle/subtitle?name=Movie':
            jsonEncode({
              'code': 0,
              'result': 'ok',
              'data': [
                {
                  'name': 'Movie.2020.chs',
                  'extra_name': '官方',
                  'ext': 'srt',
                  'url': 'http://sub.example.com/a.srt',
                  'languages': ['chi'],
                },
                {
                  'name': 'Dup',
                  'ext': 'srt',
                  'url': 'https://sub.example.com/a.srt',
                },
                {'name': 'Broken', 'url': 'not a url'},
              ],
            }),
        'https://sub.example.com/a.srt': Uint8List.fromList(utf8.encode(srt)),
      });
      final provider = XunleiSubtitleProvider(web);
      final results = await provider.search('Movie');
      expect(results, hasLength(1));
      expect(results.single.url.toString(), 'https://sub.example.com/a.srt');
      expect(results.single.detail, '官方');
      expect(results.single.language, 'chi');
      final file = await provider.download(results.single);
      expect(file.name, 'Movie.2020.chs.srt');
      expect(file.text, contains('第二句'));
      expect(parseXunleiResults('{"code":1,"data":[]}'), isEmpty);
      expect(
        () => parseXunleiResults('<html>'),
        throwsA(isA<SubtitleProviderException>()),
      );
    });

    test('SubtitleCat falls back to available languages', () async {
      const search = '''
<html><body><table class="table sub-table"><thead><tr><th>Title</th></tr></thead>
<tbody>
<tr><td><a href="subs/1/Movie.2020.html">Movie.2020.1080p</a> (translated from English)</td><td>9 languages</td></tr>
<tr><td><a href="/subs/2/Movie.2020.WEB.html">Movie &amp; 2020 WEB</a></td></tr>
<tr><td><a href="http://insecure.example/x.html">Insecure</a></td></tr>
<tr><td><a href="subs/3/NoChinese.html">No Chinese</a></td></tr>
</tbody></table></body></html>''';
      final web = FakeWeb({
        'https://subtitlecat.com/index.php?search=Movie+2020': search,
        'https://subtitlecat.com/subs/1/Movie.2020.html':
            '<div><a class="green" id="download_zh-TW" href="/subs/1/Movie-zh-TW.srt">TW</a>'
            '<a href="/subs/1/Movie-zh-CN.srt" id="download_zh-CN">CN</a></div>',
        'https://subtitlecat.com/subs/2/Movie.2020.WEB.html':
            '<a id="download_zh" href="Movie-zh.srt">zh</a>',
        'https://subtitlecat.com/subs/3/NoChinese.html': '<a id="download_en" href="/x.srt">en</a><a id="download_zh-CN" href="#">翻译</a>',
        'https://subtitlecat.com/subs/1/Movie-zh-CN.srt': srt,
      });
      final provider = SubtitleCatProvider(web);
      final results = await provider.search('Movie 2020');
      expect(results.map((r) => r.title), [
        'Movie.2020.1080p',
        'Movie & 2020 WEB',
        'No Chinese',
      ]);
      expect(
        results.first.url.toString(),
        'https://subtitlecat.com/subs/1/Movie-zh-CN.srt',
      );
      expect(results.first.language, 'zh-CN');
      expect(
        results[1].url.toString(),
        'https://subtitlecat.com/subs/2/Movie-zh.srt',
      );
      expect(results.last.language, 'en');
      expect(results.last.url.toString(), 'https://subtitlecat.com/x.srt');
      expect(
        web.requests.map((u) => u.host),
        isNot(contains('insecure.example')),
      );
      final file = await provider.download(results.first);
      expect(file.text, contains('第一句'));
    });

    test('Emby downloads on the server, then reads the new stream', () async {
      final transport = EmbyFake();
      final api = EmbyApi(transport: transport);
      addTearDown(api.close);
      final account = EmbyAccount(
        serverId: 's',
        userId: 'u',
        serverName: 'Emby',
        userName: 'v',
        token: 't',
        route: EmbyRoute(baseUri: Uri.parse('https://emby.example/')),
        deviceId: 'd',
      );
      final provider = EmbySubtitleProvider(
        api: api,
        account: account,
        itemId: 'movie',
        mediaSourceId: 'source',
        pollDelay: Duration.zero,
      );
      final results = await provider.search('ignored');
      expect(results.single.hashMatch, isTrue);
      expect(results.single.detail, 'Open Subtitles · 下载 12 次');
      final file = await provider.download(results.single);
      expect(file.text, contains('第二句'));
      expect(
        transport.requests,
        contains('POST /Items/movie/RemoteSearch/Subtitles/os-1'),
      );
      expect(
        transport.requests.last,
        'GET /Videos/movie/source/Subtitles/2/Stream.srt',
      );
    });

    test('public addresses only', () {
      expect(isPublicHttpsUrl(Uri.parse('https://example.com/a')), isTrue);
      expect(isPublicHttpsUrl(Uri.parse('http://example.com/a')), isFalse);
      expect(isPublicHttpsUrl(Uri.parse('https://192.168.1.2/a')), isFalse);
      expect(isPublicHttpsUrl(Uri.parse('https://10.0.0.1/a')), isFalse);
      expect(isPublicHttpsUrl(Uri.parse('https://127.0.0.1/a')), isFalse);
      expect(isPublicHttpsUrl(Uri.parse('https://[::1]/a')), isFalse);
      expect(isPublicHttpsUrl(Uri.parse('https://localhost/a')), isFalse);
      expect(isPublicHttpsUrl(Uri.parse('https://8.8.8.8/a')), isTrue);
      expect(isPrivateAddress(InternetAddress('172.20.1.1')), isTrue);
      expect(isPrivateAddress(InternetAddress('::ffff:192.168.0.1')), isTrue);
    });
  });

  group('library', () {
    test('saves, indexes, prefers, shifts and deletes', () async {
      final root = await Directory.systemTemp.createTemp('maokai-subtitles');
      addTearDown(() => root.delete(recursive: true));
      final library = OnlineSubtitleLibrary(root: () async => root);
      const file = SubtitleFile(name: 'A.chs.srt', format: 'srt', text: srt);
      final first = await library.save(
        'server',
        'item/1',
        file,
        provider: 'xunlei',
        origin: 'https://a/b',
      );
      final second = await library.save(
        'server',
        'item/1',
        file,
        provider: 'subtitlecat',
      );
      final folder = await library.folder('server', 'item/1');
      expect(folder.path, isNot(contains('item/1')));
      expect(File('${folder.path}/index.json').existsSync(), isTrue);
      expect((await library.list('server', 'item/1')).map((e) => e.provider), [
        'xunlei',
        'subtitlecat',
      ]);

      await library.update('server', 'item/1', first.copyWith(preferred: true));
      await library.update(
        'server',
        'item/1',
        second.copyWith(preferred: true, offset: const Duration(seconds: 2)),
      );
      final listed = await library.list('server', 'item/1');
      expect(listed.map((e) => e.preferred), [false, true]);
      expect(listed.last.offset, const Duration(seconds: 2));
      expect(listed.first.origin, 'https://a/b');

      final shifted = await library.shifted('server', 'item/1', listed.last);
      expect(
        await shifted.readAsString(),
        startsWith('1\n00:00:03,000 --> 00:00:04,000\n第一句'),
      );
      expect(
        await (await library.original(
          'server',
          'item/1',
          listed.first,
        )).readAsString(),
        srt,
      );

      await library.delete('server', 'item/1', listed.last);
      expect(shifted.existsSync(), isFalse);
      expect((await library.list('server', 'item/1')).single.id, first.id);
      await library.delete('server', 'item/1', first);
      expect(folder.existsSync(), isFalse);
      expect(await library.list('server', 'item/1'), isEmpty);
    });
  });
}
