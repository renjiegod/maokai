import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';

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

  ({EmbyApi api, _Transport transport}) setUp(
    EmbyTransportResponse Function(_Request request) respond,
  ) {
    final transport = _Transport(respond);
    final api = EmbyApi(transport: transport, diagnostics: DiagnosticLog());
    addTearDown(api.close);
    return (api: api, transport: transport);
  }

  test('playlists keep only video playlists from the user items', () async {
    final (:api, :transport) = setUp(
      (_) => _json({
        'Items': [
          {'Id': 'p1', 'Name': '周末片单', 'Type': 'Playlist', 'ChildCount': 3},
          {'Id': 'p2', 'Name': '歌单', 'Type': 'Playlist', 'MediaType': 'Audio'},
          // A server that ignores IncludeItemTypes sends libraries too.
          {'Id': 'lib', 'Name': '电影', 'Type': 'CollectionFolder'},
          {'Id': 'p3', 'Name': '追剧', 'Type': 'Playlist', 'MediaType': 'Video'},
        ],
      }),
    );

    final playlists = await api.playlists(account);

    expect(playlists.map((item) => item.id), ['p1', 'p3']);
    expect(playlists.first.childCount, 3);
    final request = transport.requests.single;
    expect(request.method, 'GET');
    expect(request.uri.path, '/emby/Users/user-1/Items');
    expect(request.uri.queryParameters, containsPair('Recursive', 'true'));
    expect(
      request.uri.queryParameters,
      containsPair('IncludeItemTypes', 'Playlist'),
    );
    expect(request.uri.queryParameters, containsPair('SortBy', 'SortName'));
  });

  test('playlist items come in order with their entry IDs', () async {
    final (:api, :transport) = setUp(
      (_) => _json({
        'Items': [
          {
            'Id': 'm1',
            'Name': '沙丘',
            'Type': 'Movie',
            'PlaylistItemId': 'entry-1',
          },
          {
            'Id': 'e5',
            'Name': '第五集',
            'Type': 'Episode',
            'SeriesName': '黑镜',
            'PlaylistItemId': 'entry-2',
          },
          {'Id': 'm1', 'Name': '沙丘', 'Type': 'Movie', 'PlaylistItemId': 9},
          {'Name': '无编号', 'Type': 'Movie', 'PlaylistItemId': 'entry-x'},
          // Some compatible servers give the place as Id.
          {
            'Id': 'place-7',
            'MediaItemId': 'm7',
            'Name': '银翼杀手',
            'Type': 'Movie',
          },
        ],
        'TotalRecordCount': 240,
      }),
    );

    final page = await api.playlistItems(
      account,
      'list 1',
      startIndex: 200,
      limit: 200,
    );

    expect(page.total, 240);
    expect(page.entries.map((entry) => entry.item.id), [
      'm1',
      'e5',
      'm1',
      'm7',
    ]);
    expect(page.entries.map((entry) => entry.entryId), [
      'entry-1',
      'entry-2',
      '9',
      'place-7',
    ]);
    final request = transport.requests.single;
    expect(request.method, 'GET');
    expect(request.uri.path, '/emby/Playlists/list%201/Items');
    expect(request.uri.queryParameters, containsPair('UserId', 'user-1'));
    expect(request.uri.queryParameters, containsPair('StartIndex', '200'));
    expect(request.uri.queryParameters, containsPair('Limit', '200'));
    expect(request.uri.queryParameters['Fields'], contains('MediaSources'));
    expect(request.uri.queryParameters['Fields'], contains('MediaItemId'));
  });

  test('creating, adding to and removing from playlists use the query '
      'string', () async {
    final (:api, :transport) = setUp(
      (request) =>
          request.method == 'POST' && request.uri.path.endsWith('/Playlists')
          ? _json({'Id': 'new-list'})
          : EmbyTransportResponse(
              statusCode: 204,
              headers: const {},
              body: Uint8List(0),
            ),
    );

    final id = await api.createPlaylist(
      account,
      ' 周末片单 ',
      itemIds: ['m1', 'e5'],
    );
    await api.addToPlaylist(account, 'p1', ['s1']);
    await api.removeFromPlaylist(account, 'p1', ['entry-1', 'entry-2']);

    expect(id, 'new-list');
    final [create, add, remove] = transport.requests;
    expect(create.method, 'POST');
    expect(create.uri.path, '/emby/Playlists');
    expect(create.uri.queryParameters, {
      'Name': '周末片单',
      'Ids': 'm1,e5',
      'MediaType': 'Video',
      'UserId': 'user-1',
    });
    expect(create.body, isNull);
    expect(add.method, 'POST');
    expect(add.uri.path, '/emby/Playlists/p1/Items');
    expect(add.uri.queryParameters, {'Ids': 's1', 'UserId': 'user-1'});
    expect(add.body, isNull);
    expect(remove.method, 'DELETE');
    expect(remove.uri.path, '/emby/Playlists/p1/Items');
    expect(remove.uri.queryParameters, {'EntryIds': 'entry-1,entry-2'});
  });

  test('a new playlist without an ID is an invalid response', () async {
    final (:api, transport: _) = setUp((_) => _json({'Name': 'x'}));
    await expectLater(
      api.createPlaylist(account, 'x'),
      throwsA(
        isA<EmbyException>().having(
          (error) => error.kind,
          'kind',
          EmbyErrorKind.invalidResponse,
        ),
      ),
    );
  });

  test('tags and official ratings list unique names below a library', () async {
    final (:api, :transport) = setUp((request) {
      if (request.uri.path.endsWith('/Tags')) {
        return _json({
          'Items': [
            {'Id': 't1', 'Name': '漫威'},
            {'Id': 't2', 'Name': ' 4K修复 '},
            {'Id': 't3', 'Name': '漫威'},
            {'Id': 't4', 'Name': ''},
          ],
        });
      }
      return _json({
        'Items': [
          {'Name': 'PG-13'},
          {'Name': 'R'},
          {'Name': 'TV-MA'},
        ],
      });
    });

    final tags = await api.tags(account, parentId: 'lib');
    final ratings = await api.officialRatings(
      account,
      parentId: 'lib',
      includeTypes: const ['Series'],
    );

    expect(tags, ['漫威', '4K修复']);
    expect(ratings, ['PG-13', 'R', 'TV-MA']);
    final [tagRequest, ratingRequest] = transport.requests;
    expect(tagRequest.uri.path, '/emby/Tags');
    expect(tagRequest.uri.queryParameters, containsPair('ParentId', 'lib'));
    expect(tagRequest.uri.queryParameters, containsPair('UserId', 'user-1'));
    expect(
      tagRequest.uri.queryParameters,
      containsPair('IncludeItemTypes', 'Movie,Series'),
    );
    expect(tagRequest.uri.queryParameters, containsPair('Recursive', 'true'));
    expect(ratingRequest.uri.path, '/emby/OfficialRatings');
    expect(
      ratingRequest.uri.queryParameters,
      containsPair('IncludeItemTypes', 'Series'),
    );
  });

  test('browse sends tag, rating, subtitle and video filters', () async {
    final (:api, :transport) = setUp((_) => _json({'Items': []}));
    const query = EmbyQuery(
      parentId: 'lib',
      tags: ['漫威', 'DC'],
      officialRatings: ['PG-13', 'R'],
      hasSubtitles: true,
      isFolder: false,
      mediaTypes: ['Video'],
    );

    await api.browse(account, query);
    await api.browse(
      account,
      query.copyWith(
        tags: const [],
        officialRatings: const [],
        clearHasSubtitles: true,
      ),
    );

    expect(query.narrowing, 3);
    final first = transport.requests[0].uri.queryParameters;
    expect(first['Tags'], '漫威|DC');
    expect(first['OfficialRatings'], 'PG-13|R');
    expect(first['HasSubtitles'], 'true');
    expect(first['IsFolder'], 'false');
    expect(first['MediaTypes'], 'Video');
    final cleared = transport.requests[1].uri.queryParameters;
    expect(cleared.containsKey('Tags'), isFalse);
    expect(cleared.containsKey('OfficialRatings'), isFalse);
    expect(cleared.containsKey('HasSubtitles'), isFalse);
    expect(cleared['IsFolder'], 'false');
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

typedef _Request = ({String method, Uri uri, Uint8List? body});

class _Transport implements EmbyTransport {
  _Transport(this.respond);

  final EmbyTransportResponse Function(_Request request) respond;
  final requests = <_Request>[];

  @override
  Future<EmbyTransportResponse> send(
    EmbyRoute route,
    Uri uri, {
    required String method,
    Map<String, String> headers = const {},
    Uint8List? body,
    CancelToken? cancelToken,
  }) async {
    final request = (method: method, uri: uri, body: body);
    requests.add(request);
    return respond(request);
  }

  @override
  void close() {}
}
