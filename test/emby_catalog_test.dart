import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/media_widgets.dart';

void main() {
  final account = EmbyAccount(
    serverId: 'server-a',
    userId: 'user-1',
    serverName: 'Home',
    userName: 'Reader',
    token: 'sample-credential',
    route: EmbyRoute(baseUri: Uri.parse('https://emby.example.com/emby/')),
    deviceId: 'device',
  );

  test('browse sends sort, filters and paging, and reads the total', () async {
    final transport = _Transport(
      (_) => _json({
        'Items': [
          {'Id': 'a', 'Name': '甲', 'Type': 'Movie'},
          {'Id': 'b', 'Name': '乙', 'Type': 'Movie'},
        ],
        'TotalRecordCount': 87,
      }),
    );
    final api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());
    addTearDown(api.close);

    final page = await api.browse(
      account,
      const EmbyQuery(
        parentId: 'lib',
        includeTypes: ['Movie'],
        sortBy: ['DateCreated', 'SortName'],
        descending: true,
        filters: {'IsUnplayed', 'IsFavorite'},
        genreIds: ['g1', 'g2'],
        years: [2024, 2023],
        resolution: EmbyResolution.uhd,
      ),
      startIndex: 40,
      limit: 40,
    );

    expect(page.items.map((item) => item.id), ['a', 'b']);
    expect(page.total, 87);
    final uri = transport.requests.single;
    expect(uri.path, '/emby/Users/user-1/Items');
    expect(uri.queryParameters, containsPair('ParentId', 'lib'));
    expect(uri.queryParameters, containsPair('IncludeItemTypes', 'Movie'));
    expect(uri.queryParameters, containsPair('SortBy', 'DateCreated,SortName'));
    expect(uri.queryParameters, containsPair('SortOrder', 'Descending'));
    expect(
      uri.queryParameters,
      containsPair('Filters', 'IsFavorite,IsUnplayed'),
    );
    expect(uri.queryParameters, containsPair('GenreIds', 'g1|g2'));
    expect(uri.queryParameters, containsPair('Years', '2024,2023'));
    expect(uri.queryParameters, containsPair('Is4K', 'true'));
    expect(uri.queryParameters, containsPair('StartIndex', '40'));
    expect(
      uri.queryParameters,
      containsPair('ExcludeLocationTypes', 'Virtual'),
    );
    expect(uri.queryParameters['Fields'], contains('MediaSources'));
  });

  test(
    'Maokai favorites resolve in batches with no Emby favorite filter',
    () async {
      final transport = _Transport((uri) {
        final ids = uri.queryParameters['Ids']!.split(',');
        return _json({
          'Items': [
            for (final id in ids) {'Id': id, 'Name': '电影$id', 'Type': 'Movie'},
            {'Id': 'deleted', 'Type': 'Movie'},
            {'Id': 'unknown', 'Type': 'Movie'},
          ],
          'TotalRecordCount': ids.length + 2,
        });
      });
      final api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());
      addTearDown(api.close);
      final result = await loadFavorites(
        api,
        account,
        const EmbyQuery(
          parentId: 'films',
          includeTypes: ['Movie'],
          descending: true,
          sortBy: ['DateCreated'],
          filters: {'IsFavorite', 'IsPlayed'},
        ),
        () async => {for (var i = 1; i <= 165; i++) '$i': i, 'deleted': -92},
        CancelToken(),
        maokai: true,
      );
      expect(result.total, 165);
      expect(result.items.first.id, '165');
      expect(result.items.last.id, '1');
      expect(transport.requests, hasLength(3));
      for (final uri in transport.requests) {
        expect(uri.path, '/emby/Users/user-1/Items');
        expect(uri.queryParameters['Filters'], 'IsPlayed');
        expect(uri.queryParameters['ParentId'], 'films');
        expect(uri.queryParameters['Ids'], isNot(contains('deleted')));
      }
    },
  );

  test(
    'search leaves the order to Emby and folders list direct children',
    () async {
      final transport = _Transport((_) => _json({'Items': []}));
      final api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());
      addTearDown(api.close);

      await api.browse(
        account,
        const EmbyQuery(searchTerm: ' 星际 ', sortBy: []),
      );
      await api.browse(
        account,
        const EmbyQuery(
          parentId: 'folder',
          recursive: false,
          includeTypes: [],
          sortBy: ['IsFolder', 'SortName'],
        ),
      );

      final search = transport.requests[0].queryParameters;
      expect(search['SearchTerm'], '星际');
      expect(search.containsKey('SortBy'), isFalse);
      expect(search.containsKey('SortOrder'), isFalse);
      final folder = transport.requests[1].queryParameters;
      expect(folder['Recursive'], 'false');
      expect(folder.containsKey('IncludeItemTypes'), isFalse);
      expect(folder['SortBy'], 'IsFolder,SortName');
    },
  );

  test(
    'next up, similar, genres, years and people use their endpoints',
    () async {
      final transport = _Transport((request) {
        if (request.path.endsWith('/Years')) {
          return _json({
            'Items': [
              {'Id': 'y1', 'Name': '2019', 'Type': 'Year'},
              {'Id': 'y2', 'Name': '2023', 'Type': 'Year'},
              {'Id': 'y3', 'Name': 'unknown', 'Type': 'Year'},
            ],
          });
        }
        return _json({
          'Items': [
            {'Id': 'x', 'Name': 'X', 'Type': 'Episode'},
          ],
        });
      });
      final api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());
      addTearDown(api.close);

      await api.nextUp(account, seriesId: 'series');
      await api.similar(account, 'movie');
      await api.genres(account, parentId: 'lib');
      final years = await api.years(account, parentId: 'lib');
      await api.people(account, searchTerm: '张');

      final paths = transport.requests.map((uri) => uri.path).toList();
      expect(paths, [
        '/emby/Shows/NextUp',
        '/emby/Items/movie/Similar',
        '/emby/Genres',
        '/emby/Years',
        '/emby/Persons',
      ]);
      expect(transport.requests[0].queryParameters['SeriesId'], 'series');
      expect(transport.requests[0].queryParameters['UserId'], 'user-1');
      expect(transport.requests[2].queryParameters['ParentId'], 'lib');
      expect(years, [2023, 2019]);
      expect(transport.requests[4].queryParameters['SearchTerm'], '张');
    },
  );

  test('item details parse people, genres, dates and stream facts', () {
    final item = EmbyItem.fromJson({
      'Id': 'm',
      'Name': '电影',
      'Type': 'Movie',
      'OfficialRating': 'PG-13',
      'CriticRating': 91,
      'CommunityRating': 7.8,
      'PremiereDate': '2014-11-05T00:00:00.0000000Z',
      'DateCreated': '2024-02-01T08:30:00.1234567Z',
      'Taglines': ['我们终将找到答案'],
      'Genres': ['科幻', '剧情'],
      'GenreItems': [
        {'Name': '科幻', 'Id': 'g1'},
      ],
      'Studios': [
        {'Name': 'Legendary', 'Id': 's1'},
      ],
      'People': [
        {'Name': '导演甲', 'Id': 'p1', 'Type': 'Director'},
        {'Name': '导演甲', 'Id': 'p1', 'Type': 'Writer'},
        {'Name': '演员乙', 'Id': 'p2', 'Type': 'Actor', 'Role': '库珀'},
        {'Name': '', 'Id': 'p3', 'Type': 'Actor'},
      ],
      'ImageTags': {'Primary': 'pt', 'Logo': 'lt', 'Thumb': 'tt'},
      'Chapters': [
        {'StartPositionTicks': 0, 'Name': '开场', 'ImageTag': 'c0'},
        {'StartPositionTicks': 600000000, 'Name': '第二章'},
      ],
      'MediaSources': [
        {
          'Id': 'src',
          'Size': 4294967296,
          'Path': '/media/film.mkv',
          'MediaStreams': [
            {
              'Index': 0,
              'Type': 'Video',
              'Codec': 'hevc',
              'Width': 3840,
              'Height': 2160,
              'BitDepth': 10,
              'VideoRange': 'HDR',
              'ExtendedVideoType': 'DolbyVision',
              'RealFrameRate': 23.976,
            },
            {
              'Index': 1,
              'Type': 'Audio',
              'Codec': 'truehd',
              'ChannelLayout': '7.1',
            },
            {'Index': 2, 'Type': 'Subtitle', 'Codec': 'ass', 'Language': 'chi'},
          ],
        },
      ],
    });

    expect(item.officialRating, 'PG-13');
    expect(item.criticRating, 91);
    expect(item.premiereDate, DateTime.utc(2014, 11, 5));
    expect(item.dateCreated?.toUtc().minute, 30);
    expect(item.tagline, '我们终将找到答案');
    expect(item.genreItems.single.id, 'g1');
    expect(item.studios.single.name, 'Legendary');
    expect(item.people, hasLength(3));
    expect(item.mediaSegments.first.imageTag, 'c0');
    expect(item.mediaSegments.last.index, 1);
    expect(item.hasChineseSubtitles, isTrue);
    final source = item.mediaSources.single;
    expect(source.size, 4294967296);
    expect(source.video?.bitDepth, 10);
    expect(source.video?.extendedVideoType, 'DolbyVision');
    expect(source.video?.frameRate, closeTo(23.976, 0.001));

    final credits = mergeCredits(item.people);
    expect(credits.map((entry) => entry.person.name), ['导演甲', '演员乙']);
    expect(credits.first.role, '导演 / 编剧');
    expect(credits.last.role, '库珀');
  });

  test('chinese subtitles are recognized by code or title only', () {
    EmbyMediaStream subtitle({String? language, String? title}) =>
        EmbyMediaStream(
          index: 1,
          type: 'Subtitle',
          language: language,
          title: title,
        );
    expect(isChineseSubtitle(subtitle(language: 'zho')), isTrue);
    expect(isChineseSubtitle(subtitle(title: '简体中文 (SRT)')), isTrue);
    expect(isChineseSubtitle(subtitle(title: 'CHS&ENG')), isTrue);
    expect(
      isChineseSubtitle(subtitle(language: 'eng', title: 'English')),
      isFalse,
    );
    expect(isChineseSubtitle(subtitle(language: 'jpn', title: '日本語')), isFalse);
    expect(
      isChineseSubtitle(
        const EmbyMediaStream(index: 0, type: 'Audio', language: 'chi'),
      ),
      isFalse,
    );
  });

  test('artwork falls back to the series or parent image', () {
    const episode = EmbyItem(
      id: 'e',
      name: '第一集',
      type: 'Episode',
      seriesId: 'series',
      seriesPrimaryImageTag: 'sp',
      parentThumbItemId: 'series',
      parentThumbImageTag: 'st',
      parentBackdropItemId: 'series',
      parentBackdropImageTag: 'sb',
    );
    expect(EmbyApi.imageSource(episode, 'Primary'), ('series', 'sp'));
    expect(EmbyApi.imageSource(episode, 'Thumb'), ('series', 'st'));
    expect(EmbyApi.imageSource(episode, 'Backdrop'), ('series', 'sb'));
    expect(EmbyApi.hasImage(episode, 'Logo'), isFalse);
    expect(artworkType(episode), 'Thumb');
    expect(
      artworkType(const EmbyItem(id: 'x', name: 'x', type: 'Movie')),
      'Primary',
    );
  });

  test('search history keeps recent unique terms per account', () async {
    final preferences = ClientPreferences(MemoryPreferenceStore());
    expect(await preferences.searchHistory(account), isEmpty);
    await preferences.rememberSearch(account, '星际穿越');
    await preferences.rememberSearch(account, '  ');
    await preferences.rememberSearch(account, 'Dune');
    final history = await preferences.rememberSearch(account, 'dune ');
    expect(history, ['dune', '星际穿越']);
    for (var index = 0; index < 20; index++) {
      await preferences.rememberSearch(account, 'q$index');
    }
    expect(
      await preferences.searchHistory(account),
      hasLength(ClientPreferences.searchHistoryLimit),
    );
    expect(
      await preferences.forgetSearch(account, 'q19'),
      isNot(contains('q19')),
    );
    await preferences.clearSearchHistory(account);
    expect(await preferences.searchHistory(account), isEmpty);

    await preferences.saveLibraryView(
      account,
      'lib',
      const LibraryView(sortBy: 'DateCreated', descending: true, tab: 'Series'),
    );
    final view = await preferences.libraryView(account, 'lib');
    expect(view?.sortBy, 'DateCreated');
    expect(view?.descending, isTrue);
    expect(view?.tab, 'Series');
    expect(await preferences.libraryView(account, 'other'), isNull);
  });
}

EmbyTransportResponse _json(Map<String, Object?> payload) =>
    EmbyTransportResponse(
      statusCode: 200,
      headers: const {
        'Content-Type': ['application/json'],
      },
      body: Uint8List.fromList(utf8.encode(jsonEncode(payload))),
    );

class _Transport implements EmbyTransport {
  _Transport(this.response);

  final EmbyTransportResponse Function(Uri) response;
  final requests = <Uri>[];

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    requests.add(uri);
    return response(uri);
  }

  @override
  void close() {}
}
