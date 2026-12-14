import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/audio/audio_sources.dart';
import 'package:maokai/audio/mpv_audio.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/storage/network_storage.dart';
import 'package:maokai/storage/storage_models.dart';
import 'package:maokai/storage/storage_repository.dart';
import 'package:maokai/subtitles/online_subtitles.dart';
import 'package:maokai/subtitles/web_client.dart';
import 'package:maokai/ui/client_preferences.dart';

class _Web implements WebClient {
  _Web(this.content);
  final String content;
  late Uri requested;
  @override
  Future<WebResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    int maxBytes = 4 << 20,
    bool publicOnly = false,
  }) async {
    expect(headers, isEmpty);
    expect(publicOnly, isTrue);
    requested = url;
    return WebResponse(
      statusCode: 200,
      url: url,
      body: Uint8List.fromList(utf8.encode(content)),
    );
  }
}

class _Mpv {
  String aid = '1';
  String delay = '0.0';
  String? address;
  int releases = 0;
  final removed = <String>[];
  AudioChoice choice({int ordinal = 1}) => AudioChoice(
    label: '国语',
    source: 'Emby',
    ordinal: ordinal,
    open: () async =>
        AudioInput(Uri.parse('http://127.0.0.1/random/file'), () async {
          releases++;
        }),
  );
  late final session = MpvAudio(
    read: (key) async => switch (key) {
      'aid' => aid,
      'track-list/count' => '5',
      'track-list/0/external' => 'no',
      'track-list/1/type' => 'video',
      'track-list/2/type' || 'track-list/3/type' => 'audio',
      'track-list/4/type' => 'sub',
      'track-list/1/id' || 'track-list/2/id' => '2',
      'track-list/3/id' => '3',
      'track-list/4/id' => '1',
      _ when key.endsWith('/external') => 'yes',
      _ when key.endsWith('/external-filename') => address ?? '',
      _ => '',
    },
    command: (cmd) async {
      if (cmd.first == 'audio-add') {
        expect(cmd.last, 'auto');
        address = cmd[1];
      } else {
        removed.add(cmd.join(' '));
      }
    },
    write: (key, value) async {
      expect(key, 'audio-delay');
      delay = value;
    },
    select: (id) async {
      aid = id;
    },
  );
}

void main() {
  test(
    'web providers receive only search metadata and return same-origin files',
    () async {
      final web = _Web(
        jsonEncode({
          'audioTracks': [
            {
              'url': '/dub.mka?sig=test',
              'label': '国语',
              'offsetMs': -200,
              'durationMs': 90000,
            },
            {'url': '/dub.mka?sig=test'},
            {'url': 'https://other.example/dub.mka'},
            {'url': 'http://127.0.0.1/secret.mka'},
            {'url': 'file:///tmp/file.mka'},
            {'url': '/captions.ass'},
            {'url': '/download.zip'},
            {'url': '/stream.m3u8'},
            {'url': 3},
          ],
        }),
      );
      final tracks = await searchAudioProvider(
        web,
        Uri.parse('https://sound.example/api'),
        '动画 S02E03',
        const SubtitleSearchInfo(
          title: '动画',
          name: 'Private',
          season: 2,
          episode: 3,
          year: 2026,
          fileName: 'private.mkv',
        ),
      );
      expect(web.requested.queryParameters, {
        'q': '动画 S02E03',
        'year': '2026',
        'season': '2',
        'episode': '3',
      });
      expect(tracks.single.label, '国语');
      expect(tracks.single.offset.inMilliseconds, -200);
      expect(tracks.single.duration?.inSeconds, 90);
      expect(tracks.single.source, 'sound.example');
    },
  );

  test(
    'external addresses exclude local files, embedded passwords and non-audio',
    () {
      for (final raw in [
        'file:///tmp/foo.mka',
        'https://u:p@host/song.mka',
        'https://host/s.srt',
      ]) {
        expect(() => remoteAudio(Uri.parse(raw)), throwsFormatException);
      }
      for (final raw in [
        'https://localhost/api',
        'http://web.example/api',
        'https://a.example/?token=secret',
        'https://192.168.1.2/api',
      ]) {
        expect(() => audioEndpoint(raw), throwsFormatException);
      }
    },
  );

  test(
    'SubHD results stay browser links, exclude off-site and unrelated posts',
    () async {
      final web = _Web('''
<a href="/a/abc123">测试电影</a>
<a class="link-dark" href='/a/abc123' target="_blank">配音 &amp; 国语音轨</a>
<a href="/a/other">英语字幕</a><a href="https://evil.example/a/boo">粤语音轨</a>''');
      final hits = await searchAudioListings(web, '测试电影');
      expect(web.requested.pathSegments, ['search', '测试电影']);
      expect(hits.single.title, '测试电影 · 配音 & 国语音轨');
      expect(hits.single.url.toString(), 'https://subhd.tv/a/abc123');
    },
  );

  test(
    'same movie needs an identifier or title and year, episodes must match',
    () {
      EmbyItem movie(String id, int year, String tmdb) => EmbyItem(
        id: id,
        name: '测试',
        type: 'Movie',
        productionYear: year,
        providerIds: {'Tmdb': tmdb},
      );
      final first = movie('a', 2024, '12');
      expect(sameTitle(first, movie('a', 2024, '12')), isFalse);
      expect(sameTitle(first, movie('b', 2024, '12')), isTrue);
      expect(sameTitle(first, movie('b', 2024, '')), isTrue);
      expect(sameTitle(first, movie('b', 2001, '')), isFalse);
      expect(sameTitle(first, movie('b', 2024, '13')), isFalse);
      EmbyItem episode(String id, int season, int number) => EmbyItem(
        id: id,
        name: '测试',
        type: 'Episode',
        seriesId: 'series',
        seasonNumber: season,
        episodeNumber: number,
      );
      expect(sameTitle(episode('a', 1, 2), episode('b', 1, 2)), isTrue);
      expect(sameTitle(episode('a', 1, 2), episode('b', 2, 2)), isFalse);
      expect(sameTitle(episode('a', 1, 2), episode('b', 1, 1)), isFalse);
    },
  );

  test('only embedded donor audio counts towards the mpv ordinal', () {
    final base = Uri.parse('https://emby.example/emby/');
    final account = EmbyAccount(
      serverId: 's',
      serverName: 'test',
      userId: 'u',
      userName: 'n',
      deviceId: 'd',
      token: 'test',
      route: EmbyRoute(baseUri: base),
    );
    final choices = embyAudio(
      api: EmbyApi(),
      account: account,
      itemId: 'i',
      exclude: 'main',
      sources: const [
        EmbyMediaSource(
          id: 'main',
          streams: [EmbyMediaStream(type: 'Audio', index: 1)],
        ),
        EmbyMediaSource(
          id: 'copy',
          streams: [
            EmbyMediaStream(type: 'Audio', index: 7, language: 'yue'),
            EmbyMediaStream(type: 'Audio', index: 1, language: 'eng'),
            EmbyMediaStream(type: 'Subtitle', index: 2),
            EmbyMediaStream(type: 'Audio', index: 4, isExternal: true),
          ],
        ),
      ],
    );
    expect(choices.map((c) => c.label), ['eng', 'yue']);
    expect(choices.last.ordinal, 1);
  });

  test(
    'reuses WebDAV authentication and serves byte ranges after listing closes',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final auth = <String?>[];
      server.listen((request) async {
        auth.add(request.headers.value('authorization'));
        await request.drain<void>();
        final response = request.response;
        if (request.method == 'PROPFIND') {
          response.statusCode = 207;
          response.headers.contentType = ContentType(
            'application',
            'xml',
            charset: 'utf-8',
          );
          response.write('''<d:multistatus xmlns:d="DAV:">
          ${['Movie.S01E03.zh.mka', 'Movie.S01E04.m4a', 'Movie.S01E03.srt', 'Movie.S01E03.mkv'].map((name) => '<d:response><d:href>/dav/$name</d:href><d:propstat><d:prop><d:resourcetype/><d:getcontentlength>5</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>').join()}
        </d:multistatus>''');
        } else {
          expect(request.uri.path, '/dav/Movie.S01E03.zh.mka');
          expect(request.headers.value('range'), 'bytes=2-3');
          response.statusCode = 206;
          response.headers.set('content-range', 'bytes 2-3/5');
          response.add([2, 3]);
        }
        await response.close();
      });
      final share = StorageConnection(
        id: 'dav',
        name: 'NAS',
        protocol: StorageProtocol.webdav,
        host: '127.0.0.1',
        port: server.port,
        path: '/dav',
        username: 'viewer',
      );
      final repository = StorageRepository(
        preferences: MemoryPreferenceStore(),
        secrets: MemorySecretStore(),
      );
      await repository.save(share, password: 'test');
      final result = await searchShare(
        NetworkStorage(repository: repository),
        share,
        '/',
        'Movie S01E03',
      );
      expect(result.tracks.single.label, 'Movie.S01E03.zh.mka');
      final input = await result.tracks.single.open();
      addTearDown(input.close);
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(input.uri);
      req.headers.set('range', 'bytes=2-3');
      final response = await req.close();
      expect(response.statusCode, 206);
      expect(await response.expand((bytes) => bytes).toList(), [2, 3]);
      expect(auth, hasLength(2));
      expect(auth, everyElement(startsWith('Basic ')));
    },
  );

  test(
    'second audio, delay, then restore removes every imported stream',
    () async {
      final mpv = _Mpv();
      final audio = mpv.session;
      await audio.use(mpv.choice());
      expect(mpv.aid, '3');
      expect(audio.hidden('sub', '1'), isTrue);
      await audio.adjust(const Duration(milliseconds: -200));
      expect(mpv.delay, '-0.2');
      await audio.restore();
      expect(audio.active, isNull);
      expect(mpv.aid, '1');
      expect(mpv.delay, '0.0');
      expect(mpv.removed, [
        'sub-remove 1',
        'audio-remove 3',
        'audio-remove 2',
        'video-remove 2',
      ]);
      await audio.close();
      expect(mpv.releases, 1);
    },
  );

  test('a missing ordinal cannot silently select a wrong language', () async {
    final mpv = _Mpv();
    await mpv.session.use(mpv.choice(ordinal: 2));
    expect(mpv.session.message, isNotNull);
    expect(mpv.aid, '1');
    expect(mpv.releases, 1);
    expect(mpv.removed, hasLength(4));
    await mpv.session.close();
  });

  test(
    'closing while a share opens never attaches audio to the next episode',
    () async {
      final mpv = _Mpv();
      final ready = Completer<AudioInput>();
      final loading = mpv.session.use(
        AudioChoice(label: '晚到', source: 'NAS', open: () => ready.future),
      );
      await mpv.session.close();
      ready.complete(await mpv.choice().open());
      await loading;
      expect(mpv.address, isNull);
      expect(mpv.releases, 1);
    },
  );
}
