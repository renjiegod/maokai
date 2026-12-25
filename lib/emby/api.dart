import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../diagnostics.dart';
import '../network/global_proxy.dart';
import 'maintenance.dart';
import 'models.dart';
import 'query.dart';
import 'transport.dart';
import 'uhd.dart';
import 'uhd_account.dart';

const _catalogFields =
    'Overview,SeriesPrimaryImage,ParentId,MediaSources,DateCreated,'
    'PremiereDate,Genres,OfficialRating,ProductionYear,CommunityRating,'
    'ChildCount,RecursiveItemCount,ProviderIds';
const _publicPath = 'System/Info/Public';
const _apiPrefix = 'emby';
const _maxRedirects = 4;

class EmbyApi {
  EmbyApi({
    EmbyTransport? transport,
    DiagnosticLog? diagnostics,
    this.maxImageCacheBytes = 32 * 1024 * 1024,
    this.maxImageCacheEntries = 192,
    this.imageQuality = 88,
  }) : _transport = transport ?? DioEmbyTransport(),
       _diagnostics = diagnostics ?? DiagnosticLog.shared;

  static const _appVersion = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '0.32.3',
  );
  final EmbyTransport _transport;
  late final uhd = UhdAccountClient(_transport, _appVersion);

  final DiagnosticLog _diagnostics;
  final int maxImageCacheBytes;
  final int maxImageCacheEntries;
  final int imageQuality;
  final _images = <String, Uint8List>{};
  int _imageBytes = 0;

  int get imageCacheBytes => _imageBytes;
  int get imageCacheCount => _images.length;

  /// Releases all cached raw image bytes, e.g. under Android memory pressure.
  void clearImageCache() {
    _images.clear();
    _imageBytes = 0;
  }

  /// Evicts oldest cached artwork until at most [keepFraction] of the byte
  /// budget remains.
  void trimImageCache({double keepFraction = 0.5}) {
    final target = (maxImageCacheBytes * keepFraction.clamp(0.0, 1.0)).round();
    while (_imageBytes > target && _images.isNotEmpty) {
      _imageBytes -= _images.remove(_images.keys.first)!.length;
    }
  }

  Future<EmbyServer> probe(
    String url, {
    EmbyProxy? proxy,
    CancelToken? cancelToken,
  }) async {
    final id = DiagnosticLog.newId();
    final Uri address;
    try {
      proxy?.validate();
      address = _serverAddress(url);
    } catch (error, stack) {
      _throwFailure(
        error,
        stack,
        operation: 'Emby 服务器探测',
        id: id,
        context: {'stage': 'validate_address'},
      );
    }
    final candidates = [
      if (address.pathSegments
              .lastWhere((segment) => segment.isNotEmpty, orElse: () => '')
              .toLowerCase() !=
          _apiPrefix)
        _endpoint(address, '$_apiPrefix/'),
      address,
    ];
    EmbyException? rejected;
    for (final (index, base) in candidates.indexed) {
      try {
        final route = EmbyRoute(baseUri: base, proxy: proxy);
        return await _request(
          route,
          _endpoint(base, _publicPath),
          _publicPath,
          (response, uri) => _readServer(response, uri, proxy),
          id: id,
          context: {
            'candidate': index + 1,
            'probePath': base == address ? 'supplied_path' : 'emby_subpath',
          },
          publicBase: address,
          cancelToken: cancelToken,
        );
      } on EmbyException catch (error) {
        if (error.kind != EmbyErrorKind.notFound &&
            error.kind != EmbyErrorKind.invalidResponse) {
          rethrow;
        }
        rejected = error;
      }
    }
    throw rejected ??
        const EmbyException(EmbyErrorKind.invalidAddress, '找不到 Emby 的服务端接口。');
  }

  Future<Map<Uri, String>> uhdDomains(EmbyAccount account) {
    if (!supportsUhdAccount(account.route.baseUri)) {
      throw const EmbyException(
        EmbyErrorKind.invalidAddress,
        '请先选择 UHDNow 官方线路。',
      );
    }
    return _call(account, 'System/Ext/ServerDomains', (response) {
      final payload = _jsonObject(response);
      if (payload['ok'] != true || payload['data'] is! List) {
        throw const EmbyException(
          EmbyErrorKind.invalidResponse,
          '暂时无法读取 UHDNow 线路。',
        );
      }
      final domains = <Uri, String>{};
      for (final item in embyObjects(payload['data'])) {
        final uri = Uri.tryParse(embyString(item['url']) ?? '');
        if (uri == null ||
            !const {'', '/', '/emby', '/emby/'}.contains(uri.path)) {
          continue;
        }
        final base = uri.replace(path: '/emby/');
        if (!supportsUhdAccount(base)) continue;
        domains[base] = embyString(item['name']) ?? base.host;
      }
      return domains;
    });
  }

  Future<Duration> measureRoute(
    EmbyRoute route, {
    required String serverId,
    CancelToken? cancelToken,
  }) async {
    final elapsed = Stopwatch()..start();
    await _request(
      route,
      _endpoint(route.baseUri, _publicPath),
      _publicPath,
      (response, uri) {
        final server = _readServer(response, uri, route.proxy);
        if (server.id != serverId) {
          throw const EmbyException(
            EmbyErrorKind.wrongServer,
            '此线路指向另一台 Emby 服务器。',
          );
        }
      },
      cancelToken: cancelToken,
      context: const {'purpose': 'route_latency'},
    );
    return elapsed.elapsed;
  }

  static EmbyServer _readServer(
    EmbyTransportResponse response,
    Uri uri,
    EmbyProxy? proxy,
  ) {
    final info = _jsonObject(response);
    final serverId = embyString(info['Id']);
    final version = embyString(info['Version']);
    final jellyfin =
        embyString(info['ProductName'])?.toLowerCase().contains('jellyfin') ??
        false;
    if (serverId == null || version == null || jellyfin) {
      throw EmbyException(
        EmbyErrorKind.invalidResponse,
        '这个地址没有返回有效的 Emby 服务器信息。',
        details: {
          if (serverId == null) 'missingId': true,
          if (version == null) 'missingVersion': true,
          if (jellyfin) 'serverProduct': 'jellyfin',
        },
      );
    }
    if (!uri.path.toLowerCase().endsWith('/${_publicPath.toLowerCase()}')) {
      throw const EmbyException(EmbyErrorKind.invalidAddress, '服务器探测跳转到了其它服务。');
    }
    final canonical = uri
        .replace(
          path: uri.path.substring(0, uri.path.length - _publicPath.length),
        )
        .normalizePath();
    return EmbyServer(
      route: EmbyRoute(baseUri: _withoutQuery(canonical), proxy: proxy),
      id: serverId,
      name: embyString(info['ServerName']) ?? canonical.host,
      version: version,
    );
  }

  Future<EmbyAccount> login(
    EmbyServer server, {
    required String username,
    required String password,
    required String deviceId,
    CancelToken? cancelToken,
  }) => _request(
    server.route,
    _endpoint(server.route.baseUri, 'Users/AuthenticateByName'),
    'Users/AuthenticateByName',
    (response, _) => _readLogin(response, server, username, deviceId),
    method: 'POST',
    headers: _headers(deviceId: deviceId),
    data: {'Username': username.trim(), 'Pw': password},
    cancelToken: cancelToken,
  );

  static EmbyAccount _readLogin(
    EmbyTransportResponse response,
    EmbyServer server,
    String username,
    String deviceId,
  ) {
    final info = _jsonObject(response);
    final user = embyObject(info['User']);
    final userId = embyString(user['Id']);
    final token = embyString(info['AccessToken']);
    final serverId = embyString(info['ServerId']) ?? server.id;
    if (serverId != server.id) {
      throw const EmbyException(
        EmbyErrorKind.wrongServer,
        '登录响应来自另一台 Emby 服务器。',
      );
    }
    if (userId == null || token == null) {
      throw EmbyException(
        EmbyErrorKind.invalidResponse,
        'Emby 登录响应缺少账号或访问令牌。',
        details: {
          if (userId == null) 'missingUserId': true,
          if (token == null) 'missingAccessToken': true,
        },
      );
    }
    return EmbyAccount(
      serverId: server.id,
      userId: userId,
      serverName: server.name,
      userName: embyString(user['Name']) ?? username.trim(),
      token: token,
      route: server.route,
      deviceId: deviceId,
      authenticatedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<void> logout(EmbyAccount account) async {
    await _call(account, 'Sessions/Logout', _ignore, method: 'POST');
  }

  Future<List<EmbyItem>> views(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) => _list(
    account,
    '${_user(account)}/Views',
    'Users/{userId}/Views',
    cancelToken: cancelToken,
  );

  Future<List<EmbyItem>> resume(
    EmbyAccount account, {
    int limit = 20,
    CancelToken? cancelToken,
  }) => _list(
    account,
    '${_user(account)}/Items/Resume',
    'Users/{userId}/Items/Resume',
    query: {
      'Limit': limit,
      'IncludeItemTypes': 'Movie,Episode',
      'Fields': _catalogFields,
      'EnableUserData': true,
    },
    cancelToken: cancelToken,
  );

  Future<List<EmbyItem>> latest(
    EmbyAccount account, {
    String? parentId,
    int limit = 20,
    CancelToken? cancelToken,
  }) => _list(
    account,
    '${_user(account)}/Items/Latest',
    'Users/{userId}/Items/Latest',
    query: {
      'ParentId': parentId,
      'Limit': limit,
      'IncludeItemTypes': 'Movie,Episode',
      'GroupItems': true,
      'Fields': _catalogFields,
      'EnableUserData': true,
    },
    cancelToken: cancelToken,
  );

  Future<List<EmbyItem>> items(
    EmbyAccount account, {
    String? parentId,
    String? searchTerm,
    List<String> includeTypes = const ['Movie', 'Series'],
    int startIndex = 0,
    int limit = 40,
    bool? isFavorite,
    CancelToken? cancelToken,
  }) => _list(
    account,
    '${_user(account)}/Items',
    'Users/{userId}/Items',
    query: {
      'ParentId': parentId,
      'SearchTerm': searchTerm,
      'IncludeItemTypes': includeTypes.isEmpty ? null : includeTypes.join(','),
      'Recursive': true,
      'StartIndex': startIndex,
      'Limit': limit,
      'SortBy': searchTerm == null ? 'SortName' : null,
      'SortOrder': searchTerm == null ? 'Ascending' : null,
      'Filters': isFavorite == true ? 'IsFavorite' : null,
      'IsFavorite': isFavorite == false ? false : null,
      'Fields': _catalogFields,
      'EnableUserData': true,
    },
    cancelToken: cancelToken,
  );

  /// One page of a filtered, sorted item list with its total size.
  Future<EmbyPage> browse(
    EmbyAccount account,
    EmbyQuery query, {
    int startIndex = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) => _call(
    account,
    '${_user(account)}/Items',
    _readPage,
    endpoint: 'Users/{userId}/Items',
    query: query.parameters(
      startIndex: startIndex,
      limit: limit,
      fields: _catalogFields,
    ),
    cancelToken: cancelToken,
  );

  /// The next unwatched episode of each series in progress, or of one series.
  Future<List<EmbyItem>> nextUp(
    EmbyAccount account, {
    String? seriesId,
    int limit = 20,
    CancelToken? cancelToken,
  }) => _list(
    account,
    'Shows/NextUp',
    'Shows/NextUp',
    query: {
      'UserId': account.userId,
      'SeriesId': seriesId,
      'Limit': limit,
      'Fields': _catalogFields,
      'EnableUserData': true,
      'EnableTotalRecordCount': false,
    },
    cancelToken: cancelToken,
  );

  Future<List<EmbyItem>> similar(
    EmbyAccount account,
    String itemId, {
    int limit = 16,
    CancelToken? cancelToken,
  }) => _list(
    account,
    'Items/${_id(itemId)}/Similar',
    'Items/{itemId}/Similar',
    query: {
      'UserId': account.userId,
      'Limit': limit,
      'Fields': _catalogFields,
      'EnableUserData': true,
    },
    cancelToken: cancelToken,
  );

  /// Genres used by the movies or series below [parentId].
  Future<List<EmbyItem>> genres(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) => _list(
    account,
    'Genres',
    'Genres',
    query: {
      'UserId': account.userId,
      'ParentId': parentId,
      'IncludeItemTypes': includeTypes.isEmpty ? null : includeTypes.join(','),
      'Recursive': true,
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'EnableTotalRecordCount': false,
    },
    cancelToken: cancelToken,
  );

  /// Release years present below [parentId], newest first.
  Future<List<int>> years(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) async {
    final items = await _list(
      account,
      'Years',
      'Years',
      query: {
        'UserId': account.userId,
        'ParentId': parentId,
        'IncludeItemTypes': includeTypes.isEmpty
            ? null
            : includeTypes.join(','),
        'Recursive': true,
        'SortBy': 'SortName',
        'SortOrder': 'Descending',
        'EnableTotalRecordCount': false,
      },
      cancelToken: cancelToken,
    );
    final years = items.map((item) => int.tryParse(item.name)).nonNulls;
    return {
      for (final year in years)
        if (year > 1800 && year < 3000) year,
    }.toList()..sort((a, b) => b.compareTo(a));
  }

  /// Tag names used below [parentId], for the 标签 filter.
  Future<List<String>> tags(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) => _names(
    account,
    'Tags',
    parentId: parentId,
    includeTypes: includeTypes,
    cancelToken: cancelToken,
  );

  /// Content ratings such as PG-13 used below [parentId], for the 分级
  /// filter.
  Future<List<String>> officialRatings(
    EmbyAccount account, {
    String? parentId,
    List<String> includeTypes = const ['Movie', 'Series'],
    CancelToken? cancelToken,
  }) => _names(
    account,
    'OfficialRatings',
    parentId: parentId,
    includeTypes: includeTypes,
    cancelToken: cancelToken,
  );

  /// The names an aggregate endpoint such as Tags lists, without repeats.
  Future<List<String>> _names(
    EmbyAccount account,
    String endpoint, {
    required String? parentId,
    required List<String> includeTypes,
    CancelToken? cancelToken,
  }) => _call(
    account,
    endpoint,
    (response) => {
      for (final item in _rawPage(response).items)
        if (embyString(item['Name'])?.trim() case final name?
            when name.isNotEmpty)
          name,
    }.toList(),
    query: {
      'UserId': account.userId,
      'ParentId': parentId,
      'IncludeItemTypes': includeTypes.isEmpty ? null : includeTypes.join(','),
      'Recursive': true,
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'EnableTotalRecordCount': false,
    },
    cancelToken: cancelToken,
  );

  /// The user's video playlists by name. Some servers ignore the type
  /// filter, so only items that are playlists are kept.
  Future<List<EmbyItem>> playlists(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) => _call(
    account,
    '${_user(account)}/Items',
    (response) => [
      for (final json in _rawPage(response).items)
        if (json['Type'] == 'Playlist' && json['MediaType'] != 'Audio')
          EmbyItem.fromJson(json),
    ].where((item) => item.id.isNotEmpty).toList(),
    endpoint: 'Users/{userId}/Items',
    query: {
      'IncludeItemTypes': 'Playlist',
      'Recursive': true,
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'Fields': _catalogFields,
      'EnableUserData': true,
      'EnableTotalRecordCount': false,
    },
    cancelToken: cancelToken,
  );

  /// One page of a playlist in its own order.
  Future<({List<EmbyPlaylistEntry> entries, int? total})> playlistItems(
    EmbyAccount account,
    String playlistId, {
    int startIndex = 0,
    int limit = 200,
    CancelToken? cancelToken,
  }) => _call(
    account,
    'Playlists/${_id(playlistId)}/Items',
    (response) {
      final page = _rawPage(response);
      return (
        entries: [for (final json in page.items) ?_playlistEntry(json)],
        total: page.total,
      );
    },
    endpoint: 'Playlists/{playlistId}/Items',
    query: {
      'UserId': account.userId,
      'StartIndex': startIndex,
      'Limit': limit,
      'Fields': '$_catalogFields,MediaItemId',
      'EnableUserData': true,
      'EnableTotalRecordCount': true,
    },
    cancelToken: cancelToken,
  );

  /// Emby gives the title's ID as Id and its place in the list as
  /// PlaylistItemId. Some compatible servers give the place as Id and the
  /// title as MediaItemId instead.
  static EmbyPlaylistEntry? _playlistEntry(Map<String, dynamic> json) {
    final mediaId = embyString(json['MediaItemId']);
    final item = EmbyItem.fromJson(
      mediaId == null ? json : {...json, 'Id': mediaId},
    );
    if (item.id.isEmpty) return null;
    final placeId =
        embyString(json['PlaylistItemId']) ??
        (mediaId == null ? null : embyString(json['Id']));
    return EmbyPlaylistEntry(item: item, entryId: placeId ?? '');
  }

  /// Creates a video playlist holding [itemIds] and returns its ID. Emby
  /// reads the values from the query string, not from a body.
  Future<String> createPlaylist(
    EmbyAccount account,
    String name, {
    List<String> itemIds = const [],
  }) => _call(
    account,
    'Playlists',
    (response) {
      final id = embyString(_jsonObject(response)['Id']);
      if (id == null) {
        throw const EmbyException(
          EmbyErrorKind.invalidResponse,
          'Emby 没有返回新建的播放列表。',
        );
      }
      return id;
    },
    method: 'POST',
    query: {
      'Name': name.trim(),
      'Ids': itemIds.isEmpty ? null : itemIds.join(','),
      'MediaType': 'Video',
      'UserId': account.userId,
    },
  );

  /// Appends [itemIds] to a playlist; series and seasons add their episodes.
  Future<void> addToPlaylist(
    EmbyAccount account,
    String playlistId,
    List<String> itemIds,
  ) async {
    await _call(
      account,
      'Playlists/${_id(playlistId)}/Items',
      _ignore,
      endpoint: 'Playlists/{playlistId}/Items',
      method: 'POST',
      query: {'Ids': itemIds.join(','), 'UserId': account.userId},
    );
  }

  /// Removes entries by [EmbyPlaylistEntry.entryId], not by item ID.
  Future<void> removeFromPlaylist(
    EmbyAccount account,
    String playlistId,
    List<String> entryIds,
  ) async {
    await _call(
      account,
      'Playlists/${_id(playlistId)}/Items',
      _ignore,
      endpoint: 'Playlists/{playlistId}/Items',
      method: 'DELETE',
      query: {'EntryIds': entryIds.join(',')},
    );
  }

  /// The item objects of a list response, for fields [EmbyItem] leaves out.
  static ({List<Map<String, dynamic>> items, int? total}) _rawPage(
    EmbyTransportResponse response,
  ) {
    final decoded = _json(response);
    final items = decoded is List ? decoded : embyObject(decoded)['Items'];
    if (items is! List) {
      throw const EmbyException(
        EmbyErrorKind.invalidResponse,
        'Emby 返回了无效的媒体列表。',
      );
    }
    return (
      items: embyObjects(items),
      total: decoded is List
          ? null
          : embyInt(embyObject(decoded)['TotalRecordCount']),
    );
  }

  /// People matching [searchTerm], appearing below [parentId], or marked as
  /// favorites.
  Future<List<EmbyItem>> people(
    EmbyAccount account, {
    String? searchTerm,
    String? parentId,
    List<String> personTypes = const [],
    bool favoritesOnly = false,
    int startIndex = 0,
    int limit = 24,
    CancelToken? cancelToken,
  }) {
    final term = searchTerm?.trim();
    return _list(
      account,
      'Persons',
      'Persons',
      query: {
        'UserId': account.userId,
        'SearchTerm': term == null || term.isEmpty ? null : term,
        'ParentId': parentId,
        'PersonTypes': personTypes.isEmpty ? null : personTypes.join(','),
        'IsFavorite': favoritesOnly ? true : null,
        'StartIndex': startIndex,
        'Limit': limit,
        'SortBy': term == null || term.isEmpty ? 'SortName' : null,
        'SortOrder': term == null || term.isEmpty ? 'Ascending' : null,
        'Fields': favoritesOnly
            ? 'PrimaryImageAspectRatio,ChildCount,DateCreated,ProviderIds'
            : 'PrimaryImageAspectRatio,ChildCount',
        'EnableUserData': true,
        'EnableTotalRecordCount': false,
      },
      cancelToken: cancelToken,
    );
  }

  Future<EmbyItem> detail(
    EmbyAccount account,
    String itemId, {
    CancelToken? cancelToken,
  }) => _call(
    account,
    '${_user(account)}/Items/${_id(itemId)}',
    (response) {
      final item = EmbyItem.fromJson(_jsonObject(response));
      if (item.id.isEmpty) {
        throw const EmbyException(EmbyErrorKind.invalidResponse, 'Emby 未返回条目。');
      }
      return item;
    },
    endpoint: 'Users/{userId}/Items/{itemId}',
    cancelToken: cancelToken,
  );

  Future<List<EmbyItem>> seasons(
    EmbyAccount account,
    String seriesId, {
    CancelToken? cancelToken,
  }) => _list(
    account,
    'Shows/${_id(seriesId)}/Seasons',
    'Shows/{seriesId}/Seasons',
    query: {
      'UserId': account.userId,
      'Fields': _catalogFields,
      'EnableUserData': true,
    },
    cancelToken: cancelToken,
  );

  Future<List<EmbyItem>> episodes(
    EmbyAccount account,
    String seriesId, {
    String? seasonId,
    CancelToken? cancelToken,
  }) => _list(
    account,
    'Shows/${_id(seriesId)}/Episodes',
    'Shows/{seriesId}/Episodes',
    query: {
      'UserId': account.userId,
      'SeasonId': seasonId,
      'Fields': _catalogFields,
      'EnableUserData': true,
    },
    cancelToken: cancelToken,
  );

  Future<void> setFavorite(
    EmbyAccount account,
    String itemId,
    bool favorite,
  ) async {
    await _call(
      account,
      '${_user(account)}/FavoriteItems/${_id(itemId)}',
      _ignore,
      endpoint: 'Users/{userId}/FavoriteItems/{itemId}',
      method: favorite ? 'POST' : 'DELETE',
    );
  }

  Future<void> setPlayed(
    EmbyAccount account,
    String itemId,
    bool played,
  ) async {
    await _call(
      account,
      '${_user(account)}/PlayedItems/${_id(itemId)}',
      _ignore,
      endpoint: 'Users/{userId}/PlayedItems/{itemId}',
      method: played ? 'POST' : 'DELETE',
    );
  }

  /// Removes a title from continue watching. Servers without the
  /// HideFromResume endpoint get the saved position cleared instead.
  Future<void> hideFromResume(EmbyAccount account, String itemId) async {
    try {
      await _call(
        account,
        '${_user(account)}/Items/${_id(itemId)}/HideFromResume',
        _ignore,
        endpoint: 'Users/{userId}/Items/{itemId}/HideFromResume',
        method: 'POST',
        query: {'Hide': true},
        ignoreNotFound: true,
      );
    } on EmbyException catch (error) {
      if (error.kind != EmbyErrorKind.notFound) rethrow;
      await _call(
        account,
        '${_user(account)}/Items/${_id(itemId)}/UserData',
        _ignore,
        endpoint: 'Users/{userId}/Items/{itemId}/UserData',
        method: 'POST',
        data: {'PlaybackPositionTicks': 0},
      );
    }
  }

  /// The folders above [itemId], from its library down to its parent.
  Future<List<EmbyItem>> ancestors(
    EmbyAccount account,
    String itemId, {
    CancelToken? cancelToken,
  }) async {
    final nearestFirst = await _list(
      account,
      'Items/${_id(itemId)}/Ancestors',
      'Items/{itemId}/Ancestors',
      query: {'UserId': account.userId},
      cancelToken: cancelToken,
    );
    // The server root and the user's view container are not browsable.
    return nearestFirst.reversed
        .where(
          (item) =>
              item.type != 'UserRootFolder' && item.type != 'AggregateFolder',
        )
        .toList();
  }

  /// Whether the signed-in user manages the server. Library scans and
  /// metadata changes need such an account.
  Future<bool> isAdministrator(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) => _call(
    account,
    _user(account),
    (response) =>
        embyObject(_jsonObject(response)['Policy'])['IsAdministrator'] == true,
    endpoint: 'Users/{userId}',
    cancelToken: cancelToken,
  );

  /// Has the server look at [itemId] and everything below it again, as
  /// [refresh] says. Emby queues the work and answers at once.
  Future<void> refreshItem(
    EmbyAccount account,
    String itemId,
    EmbyRefresh refresh, {
    CancelToken? cancelToken,
  }) => _call(
    account,
    'Items/${_id(itemId)}/Refresh',
    _ignore,
    endpoint: 'Items/{itemId}/Refresh',
    method: 'POST',
    query: {
      'Recursive': true,
      'MetadataRefreshMode': refresh.mode,
      'ImageRefreshMode': refresh.mode,
      'ReplaceAllMetadata': refresh.replaceMetadata,
      'ReplaceAllImages': refresh.replaceImages,
    },
    cancelToken: cancelToken,
  );

  /// Has the server scan every library for new, changed and removed files.
  Future<void> refreshLibraries(EmbyAccount account) =>
      _call(account, 'Library/Refresh', _ignore, method: 'POST');

  static const _metadataQuery = {
    'Fields': 'Overview,ProviderIds,ProductionYear,PremiereDate,Path',
    'EnableImageTypes': 'Primary',
    'ImageTypeLimit': 1,
    'EnableUserData': false,
  };

  /// One page of the [includeTypes] items below [parentId] with what
  /// [MissingMetadata] looks at, by name.
  Future<EmbyPage> metadataPage(
    EmbyAccount account, {
    required String parentId,
    required List<String> includeTypes,
    int startIndex = 0,
    int limit = 200,
    CancelToken? cancelToken,
  }) => _call(
    account,
    '${_user(account)}/Items',
    _readPage,
    endpoint: 'Users/{userId}/Items',
    query: {
      'ParentId': parentId,
      'IncludeItemTypes': includeTypes.join(','),
      'Recursive': true,
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'StartIndex': startIndex,
      'Limit': limit,
      'EnableTotalRecordCount': true,
      ..._metadataQuery,
    },
    cancelToken: cancelToken,
  );

  /// [ids] read again like [metadataPage] reads them. Items the server no
  /// longer has are left out.
  Future<List<EmbyItem>> metadataItems(
    EmbyAccount account,
    List<String> ids, {
    CancelToken? cancelToken,
  }) => _list(
    account,
    '${_user(account)}/Items',
    'Users/{userId}/Items',
    query: {'Ids': ids.join(','), ..._metadataQuery},
    cancelToken: cancelToken,
  );

  /// Titles the server's metadata providers find for [item], a Movie or
  /// Series, under [name] and [year].
  Future<List<EmbyRemoteMatch>> remoteSearch(
    EmbyAccount account,
    EmbyItem item, {
    required String name,
    int? year,
    CancelToken? cancelToken,
  }) => _call(
    account,
    'Items/RemoteSearch/${_id(item.type)}',
    (response) =>
        embyObjects(_json(response)).map(EmbyRemoteMatch.new).toList(),
    endpoint: 'Items/RemoteSearch/{type}',
    method: 'POST',
    data: {
      'SearchInfo': {
        'Name': name,
        'Year': ?year,
        'ProviderIds': const <String, String>{},
      },
      'ItemId': item.id,
    },
    cancelToken: cancelToken,
  );

  /// Matches [itemId] to [match] and has the server download its metadata
  /// over what the item has, and its images too with [replaceImages]. Emby
  /// answers when that is done, which can outlast the request timeout for
  /// a series.
  Future<void> applyRemoteMatch(
    EmbyAccount account,
    String itemId,
    EmbyRemoteMatch match, {
    required bool replaceImages,
    CancelToken? cancelToken,
  }) => _call(
    account,
    'Items/RemoteSearch/Apply/${_id(itemId)}',
    _ignore,
    endpoint: 'Items/RemoteSearch/Apply/{itemId}',
    method: 'POST',
    query: {'ReplaceAllImages': replaceImages},
    data: match.json,
    cancelToken: cancelToken,
  );

  /// The poster of [match], downloaded through the server the way Emby's
  /// own identify dialog shows it.
  Future<Uint8List?> remoteMatchImage(
    EmbyAccount account,
    EmbyRemoteMatch match, {
    CancelToken? cancelToken,
  }) async {
    final url = match.previewUrl;
    if (url == null) return null;
    try {
      final bytes = await _call(
        account,
        'Items/RemoteSearch/Image',
        (response) => response.body,
        endpoint: 'Items/RemoteSearch/Image',
        query: {'ImageUrl': url, 'ProviderName': match.provider},
        accept: 'image/*',
        ignoreNotFound: true,
        cancelToken: cancelToken,
      );
      return bytes.isEmpty ? null : bytes;
    } on EmbyException catch (error) {
      if (error.kind == EmbyErrorKind.notFound) return null;
      rethrow;
    }
  }

  Future<Uint8List?> image(
    EmbyAccount account,
    EmbyItem item, {
    String type = 'Primary',
    int width = 320,
    CancelToken? cancelToken,
  }) async {
    final (imageId, tag) = imageSource(item, type);
    return _image(
      account,
      imageId,
      type,
      tag: tag,
      width: width,
      cancelToken: cancelToken,
    );
  }

  /// The item and tag that hold [type] artwork for [item], falling back to
  /// its series or parent the way Emby clients do.
  static (String, String?) imageSource(EmbyItem item, String type) {
    switch (type) {
      case 'Backdrop':
        if (item.backdropImageTag != null) {
          return (item.id, item.backdropImageTag);
        }
        if (item.parentBackdropItemId != null &&
            item.parentBackdropImageTag != null) {
          return (item.parentBackdropItemId!, item.parentBackdropImageTag);
        }
      case 'Thumb':
        if (item.thumbImageTag != null) return (item.id, item.thumbImageTag);
        if (item.parentThumbItemId != null &&
            item.parentThumbImageTag != null) {
          return (item.parentThumbItemId!, item.parentThumbImageTag);
        }
        if (item.seriesId != null && item.seriesThumbImageTag != null) {
          return (item.seriesId!, item.seriesThumbImageTag);
        }
      case 'Logo':
        if (item.logoImageTag != null) return (item.id, item.logoImageTag);
        if (item.parentLogoItemId != null && item.parentLogoImageTag != null) {
          return (item.parentLogoItemId!, item.parentLogoImageTag);
        }
      case 'Primary':
        if (item.primaryImageTag != null) {
          return (item.id, item.primaryImageTag);
        }
        if (item.seriesId != null && item.seriesPrimaryImageTag != null) {
          return (item.seriesId!, item.seriesPrimaryImageTag);
        }
    }
    return (item.id, null);
  }

  /// Whether [item] or its series has [type] artwork, so callers can pick
  /// another image type before requesting a missing one.
  static bool hasImage(EmbyItem item, String type) =>
      imageSource(item, type).$2 != null;

  /// The still Emby extracted for a chapter.
  Future<Uint8List?> chapterImage(
    EmbyAccount account,
    EmbyItem item,
    EmbyMediaSegment chapter, {
    int width = 320,
    CancelToken? cancelToken,
  }) async {
    if (chapter.imageTag == null) return null;
    return _image(
      account,
      item.id,
      'Chapter/${chapter.index}',
      tag: chapter.imageTag,
      width: width,
      cancelToken: cancelToken,
    );
  }

  /// The video preview thumbnails Emby extracted for one version of an item,
  /// as a BIF file. Emby answers with a BIF without frames, or 404, when it
  /// has none; 320 is the width its thumbnail extraction produces.
  Future<Uint8List> thumbnailBif(
    EmbyAccount account,
    String itemId, {
    required String mediaSourceId,
    int width = 320,
    CancelToken? cancelToken,
  }) => _call(
    account,
    'Videos/${_id(itemId)}/index.bif',
    (response) => response.body,
    endpoint: 'Videos/{itemId}/index.bif',
    query: {'Width': width, 'MediaSourceId': mediaSourceId},
    accept: 'application/octet-stream, */*',
    // Not a failure: the version has no thumbnails.
    ignoreNotFound: true,
    cancelToken: cancelToken,
  );

  /// One of several images of [type] that [itemId] has, such as its third
  /// backdrop. [tag] is the tag of that image.
  Future<Uint8List?> indexedImage(
    EmbyAccount account,
    String itemId, {
    required String type,
    required int index,
    required String tag,
    int width = 640,
    CancelToken? cancelToken,
  }) => _image(
    account,
    itemId,
    '$type/$index',
    tag: tag,
    width: width,
    cancelToken: cancelToken,
  );

  Future<Uint8List?> _image(
    EmbyAccount account,
    String imageId,
    String type, {
    required String? tag,
    required int width,
    CancelToken? cancelToken,
  }) async {
    final key = embyStorageKey([
      account.key,
      account.route.key,
      imageId,
      type,
      width,
      tag,
    ]);
    final cached = _images.remove(key);
    if (cached != null) {
      _images[key] = cached;
      return cached;
    }
    try {
      final bytes = await _call(
        account,
        'Items/${_id(imageId)}/Images/${type.split('/').map(_id).join('/')}',
        (response) {
          if (!(response
                  .header('content-type')
                  ?.toLowerCase()
                  .startsWith('image/') ??
              false)) {
            throw const EmbyException(
              EmbyErrorKind.invalidResponse,
              'Emby 海报接口没有返回图片。',
            );
          }
          return response.body;
        },
        endpoint: 'Items/{itemId}/Images/{type}',
        query: {'MaxWidth': width, 'Quality': imageQuality, 'Tag': tag},
        accept: 'image/*',
        ignoreNotFound: true,
        cancelToken: cancelToken,
      );
      if (tag != null &&
          bytes.isNotEmpty &&
          bytes.length < maxImageCacheBytes) {
        _imageBytes -= _images.remove(key)?.length ?? 0;
        while (_imageBytes + bytes.length > maxImageCacheBytes ||
            _images.length >= maxImageCacheEntries) {
          _imageBytes -= _images.remove(_images.keys.first)!.length;
        }
        _images[key] = bytes;
        _imageBytes += bytes.length;
      }
      return bytes.isEmpty ? null : bytes;
    } on EmbyException catch (error) {
      if (error.kind == EmbyErrorKind.notFound ||
          (error.kind == EmbyErrorKind.invalidResponse &&
              error.diagnostic?.context['stage'] == 'decode_response')) {
        return null;
      }
      rethrow;
    }
  }

  Future<EmbyPlaybackInfo> playbackInfo(
    EmbyAccount account,
    String itemId, {
    required Map<String, Object?> deviceProfile,
    String? mediaSourceId,
    int? positionTicks,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    int? maxStreamingBitrate,
    bool allowTranscoding = true,
    bool directPlayOnly = false,
    bool forceTranscode = false,
    CancelToken? cancelToken,
    String? diagnosticId,
  }) {
    final properties = <String, Object?>{
      'UserId': account.userId,
      'MediaSourceId': mediaSourceId,
      'StartTimeTicks': positionTicks,
      'AudioStreamIndex': audioStreamIndex,
      'SubtitleStreamIndex': subtitleStreamIndex,
      'MaxStreamingBitrate': maxStreamingBitrate,
    }..removeWhere((_, value) => value == null);
    return _call(
      account,
      'Items/${_id(itemId)}/PlaybackInfo',
      _readPlaybackInfo,
      endpoint: 'Items/{itemId}/PlaybackInfo',
      diagnosticId: diagnosticId,
      method: 'POST',
      query: properties,
      data: {
        ...properties,
        'DeviceProfile': deviceProfile,
        'EnableDirectPlay': !forceTranscode,
        'EnableDirectStream': !directPlayOnly && !forceTranscode,
        'EnableTranscoding': !directPlayOnly && allowTranscoding,
        if (forceTranscode) 'AllowVideoStreamCopy': false,
        if (forceTranscode) 'AllowAudioStreamCopy': false,
        'IsPlayback': true,
        'AutoOpenLiveStream': false,
      },
      cancelToken: cancelToken,
    );
  }

  static EmbyPlaybackInfo _readPlaybackInfo(EmbyTransportResponse response) {
    final payload = _jsonObject(response);
    final error = embyString(payload['ErrorCode']);
    if (error != null && error != '0' && error.toLowerCase() != 'none') {
      throw EmbyException(
        EmbyErrorKind.server,
        'Emby 未能协商出可播放的片源。请检查转码权限或尝试其它版本。',
        details: {
          'serverErrorCode': switch (error) {
            'NotAllowed' ||
            'NoCompatibleStream' ||
            'RateLimitExceeded' => error,
            _ => int.tryParse(error) ?? 'unrecognized',
          },
        },
      );
    }
    return EmbyPlaybackInfo.fromJson(payload);
  }

  Future<void> report(
    EmbyAccount account,
    EmbyPlaybackEvent event,
    Map<String, Object?> payload, {
    String? diagnosticId,
    CancelToken? cancelToken,
  }) async {
    final suffix = switch (event) {
      EmbyPlaybackEvent.started => '',
      EmbyPlaybackEvent.progress => '/Progress',
      EmbyPlaybackEvent.stopped => '/Stopped',
    };
    await _call(
      account,
      'Sessions/Playing$suffix',
      _ignore,
      method: 'POST',
      data: payload,
      diagnosticId: diagnosticId,
      cancelToken: cancelToken,
    );
  }

  Future<void> stopEncodings(
    EmbyAccount account,
    String playSessionId, {
    String? diagnosticId,
    CancelToken? cancelToken,
  }) async {
    if (playSessionId.isEmpty) return;
    await _call(
      account,
      'Videos/ActiveEncodings',
      _ignore,
      method: 'DELETE',
      query: {'DeviceId': account.deviceId, 'PlaySessionId': playSessionId},
      diagnosticId: diagnosticId,
      cancelToken: cancelToken,
    );
  }

  Uri resolveMediaUri(EmbyAccount account, String path) {
    final route = account.route;
    final parsed = Uri.tryParse(path);
    if (parsed == null || parsed.path.isEmpty || parsed.hasFragment) {
      throw const EmbyException(
        EmbyErrorKind.invalidResponse,
        'Emby 返回了无效的媒体地址。',
      );
    }
    Uri resolved;
    if (parsed.hasScheme || parsed.hasAuthority) {
      resolved = route.baseUri.resolveUri(parsed);
    } else if (path.startsWith('/') &&
        route.allows(route.baseUri.resolveUri(parsed))) {
      resolved = route.baseUri.resolveUri(parsed);
    } else {
      final segments = parsed.pathSegments.toList();
      if (segments.firstOrNull?.toLowerCase() == _apiPrefix &&
          route.baseUri.pathSegments
                  .where((segment) => segment.isNotEmpty)
                  .lastOrNull
                  ?.toLowerCase() ==
              _apiPrefix) {
        segments.removeAt(0);
      }
      resolved = _endpoint(
        route.baseUri,
        segments.map(Uri.encodeComponent).join('/'),
      ).replace(query: parsed.hasQuery ? parsed.query : null);
    }
    if (!route.allows(resolved)) {
      throw const EmbyException(
        EmbyErrorKind.invalidAddress,
        '媒体地址超出了当前 Emby 服务器的受信范围。',
      );
    }
    return resolved;
  }

  Map<String, String> mediaHeaders(EmbyAccount account, Uri uri) {
    if (!account.route.allows(uri)) {
      throw const EmbyException(
        EmbyErrorKind.invalidAddress,
        '媒体地址超出了当前 Emby 服务器的受信范围。',
      );
    }
    return _headers(account: account);
  }

  Uri staticMediaUri(
    EmbyAccount account,
    String itemId, {
    required String mediaSourceId,
    required String playSessionId,
  }) => _endpoint(account.route.baseUri, 'Videos/${_id(itemId)}/stream', {
    'Static': true,
    'MediaSourceId': mediaSourceId,
    'PlaySessionId': playSessionId,
    'DeviceId': account.deviceId,
  });

  Future<List<EmbyItem>> _list(
    EmbyAccount account,
    String path,
    String endpoint, {
    Map<String, Object?> query = const {},
    CancelToken? cancelToken,
  }) => _call(
    account,
    path,
    _readList,
    endpoint: endpoint,
    query: query,
    cancelToken: cancelToken,
  );

  static List<EmbyItem> _readList(EmbyTransportResponse response) =>
      _readPage(response).items;

  static EmbyPage _readPage(EmbyTransportResponse response) {
    final decoded = _json(response);
    final items = decoded is List ? decoded : embyObject(decoded)['Items'];
    if (items is! List) {
      throw const EmbyException(
        EmbyErrorKind.invalidResponse,
        'Emby 返回了无效的媒体列表。',
      );
    }
    return EmbyPage(
      embyObjects(items)
          .map(EmbyItem.fromJson)
          .where((item) => item.id.isNotEmpty)
          .toList(),
      total: decoded is List
          ? null
          : embyInt(embyObject(decoded)['TotalRecordCount']),
    );
  }

  static void _ignore(EmbyTransportResponse _) {}

  final _verifiedRestoredRoutes =
      <(String, String, String?), Future<Duration>>{};

  Future<void> _verifyRestoredRoute(EmbyAccount account) async {
    final route = globalProxy.routeFor(account.route);
    final key = (account.serverId, route.key, route.proxy?.password);
    final probe = _verifiedRestoredRoutes.putIfAbsent(
      key,
      () => measureRoute(route, serverId: account.serverId),
    );
    try {
      await probe;
    } catch (_) {
      if (identical(_verifiedRestoredRoutes[key], probe)) {
        _verifiedRestoredRoutes.remove(key);
      }
      rethrow;
    }
  }

  Future<T> _call<T>(
    EmbyAccount account,
    String path,
    T Function(EmbyTransportResponse) read, {
    String? endpoint,
    String? diagnosticId,
    String method = 'GET',
    Map<String, Object?> query = const {},
    Map<String, Object?>? data,
    String accept = 'application/json',
    bool ignoreNotFound = false,
    CancelToken? cancelToken,
  }) async {
    if (account.restored) await _verifyRestoredRoute(account);
    final route = account.route;
    return _request(
      route,
      _endpoint(route.baseUri, path, query),
      endpoint ?? path,
      (response, _) => read(response),
      id: diagnosticId,
      method: method,
      headers: {
        ..._headers(account: account),
        'Accept': accept,
      },
      data: data,
      ignoreNotFound: ignoreNotFound,
      cancelToken: cancelToken,
    );
  }

  Future<T> _request<T>(
    EmbyRoute route,
    Uri uri,
    String endpoint,
    T Function(EmbyTransportResponse, Uri) read, {
    String method = 'GET',
    Map<String, String> headers = const {'Accept': 'application/json'},
    Map<String, Object?>? data,
    Uri? publicBase,
    CancelToken? cancelToken,
    String? id,
    Map<String, Object?> context = const {},
    bool ignoreNotFound = false,
  }) async {
    final elapsed = Stopwatch()..start();
    final proxyRevision = globalProxy.revision;
    var effectiveRoute = globalProxy.routeFor(route);
    var stage = 'prepare_request';
    var redirects = 0;
    EmbyTransportResponse? received;
    String? redirectReason;
    var anonymousArtwork = false;
    try {
      final requestHeaders = {
        ...headers,
        if (data != null) 'Content-Type': 'application/json; charset=utf-8',
      };
      final body = data == null
          ? null
          : Uint8List.fromList(utf8.encode(jsonEncode(data)));
      for (var hop = 0; hop <= _maxRedirects; hop++) {
        redirects = hop;
        received = null;
        stage = 'validate_route';
        if (!anonymousArtwork && !effectiveRoute.allows(uri)) {
          throw const EmbyException(
            EmbyErrorKind.invalidAddress,
            '请求地址超出了当前 Emby 服务器的受信范围。',
          );
        }
        stage = 'transport';
        final response = await _transport.send(
          effectiveRoute,
          uri,
          method: method,
          headers: anonymousArtwork
              ? const {'Accept': 'image/*'}
              : requestHeaders,
          body: body,
          cancelToken: cancelToken,
        );
        received = response;
        final status = response.statusCode;
        if (status >= 200 && status < 300) {
          stage = 'decode_response';
          return read(response, uri);
        }
        stage = 'http_response';
        if (const {301, 302, 303, 307, 308}.contains(status)) {
          stage = 'redirect';
          final location = response.header('location');
          final target = location == null ? null : Uri.tryParse(location);
          final next = target == null || target.hasFragment
              ? null
              : uri.resolveUri(target);
          final isSafeMethod =
              method == 'GET' ||
              method == 'HEAD' ||
              status == 307 ||
              status == 308;
          redirectReason = switch (next) {
            _ when anonymousArtwork => 'outside_trusted_route',
            _ when !isSafeMethod => 'method',
            null => 'location',
            _ when next == uri => 'self',
            _ when hop >= _maxRedirects => 'limit',
            _ => null,
          };
          if (redirectReason == null && next != null) {
            if (hop == 0 &&
                method == 'GET' &&
                endpoint == 'Items/{itemId}/Images/{type}' &&
                isUhdArtworkRedirect(uri, next)) {
              anonymousArtwork = true;
              uri = next;
              continue;
            }
            if (!effectiveRoute.allows(next) &&
                publicBase != null &&
                (uri.scheme != 'https' || next.scheme == 'https')) {
              final upgradesTls =
                  uri.host == next.host &&
                  next.scheme == 'https' &&
                  next.port == 443;
              final allowedBase = upgradesTls
                  ? Uri(
                      scheme: 'https',
                      host: publicBase.host,
                      path: publicBase.path,
                    )
                  : publicBase;
              final publicRoute = EmbyRoute(
                baseUri: allowedBase,
                proxy: effectiveRoute.proxy,
              );
              if (publicRoute.allows(next)) effectiveRoute = publicRoute;
            }
            if (effectiveRoute.allows(next)) {
              uri = next;
              continue;
            }
            redirectReason = 'outside_trusted_route';
          }
        }
        throw _httpError(status, redirectReason: redirectReason);
      }
      throw const EmbyException(EmbyErrorKind.invalidAddress, 'Emby 重定向次数过多。');
    } catch (error, stack) {
      if (error is EmbyException &&
          (error.kind == EmbyErrorKind.cancelled ||
              (ignoreNotFound && error.kind == EmbyErrorKind.notFound))) {
        rethrow;
      }
      if (proxyRevision == globalProxy.revision &&
          globalProxy.active != null &&
          error is EmbyException &&
          const {
            EmbyErrorKind.proxyUnreachable,
            EmbyErrorKind.proxyAuth,
            EmbyErrorKind.network,
            EmbyErrorKind.timeout,
          }.contains(error.kind)) {
        globalProxy.checkAfterFailure();
      }
      _throwFailure(
        error,
        stack,
        operation: 'Emby $method $endpoint',
        id: id,
        statusCode: received?.statusCode,
        context: {
          ...effectiveRoute.diagnosticContext,
          ...context,
          'stage': stage,
          'elapsedMs': elapsed.elapsedMilliseconds,
          if (redirects > 0) 'redirects': redirects,
          'redirectReason': ?redirectReason,
          if (received != null) ...{
            'responseBytes': received.body.length,
            'responseType': ?_responseType(received),
          },
        },
      );
    }
  }

  static String? _responseType(EmbyTransportResponse response) {
    final mime = response
        .header('content-type')
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    return switch (mime) {
      null || '' => null,
      'text/html' => 'html',
      'application/json' => 'json',
      _ when mime.startsWith('image/') => 'image',
      _ => 'other',
    };
  }

  Never _throwFailure(
    Object error,
    StackTrace stack, {
    required String operation,
    String? id,
    int? statusCode,
    Map<String, Object?> context = const {},
  }) {
    final failure = recordFailure(
      error,
      stack,
      operation: operation,
      id: id,
      statusCode: statusCode,
      context: context,
      log: _diagnostics,
    );
    Error.throwWithStackTrace(
      error is EmbyException
          ? EmbyException(
              error.kind,
              error.message,
              statusCode: failure.statusCode,
              diagnostic: failure,
            )
          : failure,
      stack,
    );
  }

  static String _id(String id) => Uri.encodeComponent(id);
  static String _user(EmbyAccount account) => 'Users/${_id(account.userId)}';

  static Map<String, String> _headers({
    EmbyAccount? account,
    String? deviceId,
  }) {
    final device = Uri.encodeComponent(Platform.operatingSystem);
    final id = Uri.encodeComponent(account?.deviceId ?? deviceId ?? 'unknown');
    return {
      'X-Emby-Authorization':
          'MediaBrowser Client="Maokai", Device="$device", '
          'DeviceId="$id", Version="$_appVersion"${account == null ? '' : ', UserId="${Uri.encodeComponent(account.userId)}"'}',
      if (account != null) 'X-Emby-Token': account.token,
    };
  }

  static Uri _serverAddress(String value) {
    final trimmed = value.trim();
    final candidate = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    final uri = Uri.tryParse(candidate);
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.port < 1 ||
        uri.port > 65535) {
      throw const EmbyException(
        EmbyErrorKind.invalidAddress,
        '请输入完整的 Emby 地址，例如 https://emby.example.com 或 http://192.168.1.20:8096。',
      );
    }
    final path = uri.normalizePath().path.replaceFirst(RegExp(r'/+$'), '');
    return uri.replace(path: '$path/');
  }

  static Uri _withoutQuery(Uri uri) => Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  );

  static Uri _endpoint(
    Uri base,
    String path, [
    Map<String, Object?> query = const {},
  ]) {
    final basePath = base.path.endsWith('/') ? base.path : '${base.path}/';
    final baseUri = base.replace(path: basePath);
    final uri = baseUri.resolve(path);
    return query.isEmpty
        ? uri
        : uri.replace(
            queryParameters: {
              for (final entry in query.entries)
                if (entry.value != null) entry.key: entry.value.toString(),
            },
          );
  }

  static Object? _json(EmbyTransportResponse response) {
    try {
      return jsonDecode(utf8.decode(response.body));
    } on FormatException catch (error) {
      throw EmbyException(
        EmbyErrorKind.invalidResponse,
        '服务器没有返回有效的 Emby JSON 数据。',
        details: {'exception': 'FormatException', 'dataOffset': error.offset},
      );
    }
  }

  static Map<String, dynamic> _jsonObject(EmbyTransportResponse response) {
    final decoded = _json(response);
    if (decoded is Map<String, dynamic>) return decoded;
    throw const EmbyException(
      EmbyErrorKind.invalidResponse,
      '服务器返回的 Emby 数据格式无效。',
    );
  }

  static EmbyException _httpError(int status, {String? redirectReason}) {
    final (kind, message) = switch (status) {
      401 => (EmbyErrorKind.unauthorized, 'Emby 登录无效，请检查账号或重新登录。'),
      403 => (EmbyErrorKind.forbidden, 'Emby 账号没有执行此操作的权限。'),
      404 => (EmbyErrorKind.notFound, 'Emby 没有这个条目或接口。'),
      407 => (EmbyErrorKind.proxyAuth, '代理认证失败。请检查电脑 Clash 的代理用户名和密码。'),
      408 || 504 => (EmbyErrorKind.timeout, 'Emby 或代理响应超时。'),
      >= 300 && < 400 => (
        EmbyErrorKind.invalidAddress,
        switch (redirectReason) {
          'limit' || 'self' => 'Emby 返回了循环跳转或跳转次数过多。',
          'location' => 'Emby 跳转响应未提供有效地址。',
          'method' => 'Emby 返回了无法用于当前请求的跳转。',
          'outside_trusted_route' => 'Emby 重定向超出了受信范围。',
          _ => 'Emby 返回了无法处理的跳转响应。',
        },
      ),
      _ => (EmbyErrorKind.server, 'Emby 请求失败（HTTP $status）。'),
    };
    return EmbyException(kind, message, statusCode: status);
  }

  /// The text of one subtitle stream, converted by Emby to [format] (srt or
  /// vtt), for the subtitle timeline. Embedded text streams are extracted by
  /// the server.
  Future<String> subtitleText(
    EmbyAccount account, {
    required String itemId,
    required String mediaSourceId,
    required int streamIndex,
    required String format,
    CancelToken? cancelToken,
  }) => _call(
    account,
    'Videos/${_id(itemId)}/${_id(mediaSourceId)}/Subtitles/$streamIndex/'
    'Stream.${_id(format)}',
    (response) => _subtitleText(response.body),
    endpoint:
        'Videos/{itemId}/{mediaSourceId}/Subtitles/{index}/Stream.{format}',
    accept: 'text/*, application/x-subrip, */*',
    cancelToken: cancelToken,
  );

  static String _subtitleText(Uint8List body) {
    // Converted subtitles are UTF-8; tolerate stray bytes from source files.
    final text = utf8.decode(body, allowMalformed: true);
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  }

  /// The original file of [itemId] as stored on the server, for offline
  /// copies. Requests need [mediaHeaders].
  Uri downloadUri(
    EmbyAccount account,
    String itemId, {
    String? mediaSourceId,
  }) => _endpoint(account.route.baseUri, 'Items/${_id(itemId)}/Download', {
    'MediaSourceId': ?mediaSourceId,
  });

  /// Saves how far [itemId] was watched, e.g. progress made offline. Null
  /// fields are left out of the request.
  Future<void> updateUserData(
    EmbyAccount account,
    String itemId, {
    required int positionTicks,
    required bool played,
    int? playCount,
    bool? isFavorite,
    DateTime? lastPlayedDate,
  }) async {
    await _call(
      account,
      '${_user(account)}/Items/${_id(itemId)}/UserData',
      _ignore,
      endpoint: 'Users/{userId}/Items/{itemId}/UserData',
      method: 'POST',
      data: {
        'PlaybackPositionTicks': positionTicks,
        'Played': played,
        'PlayCount': ?playCount,
        'IsFavorite': ?isFavorite,
        'LastPlayedDate': ?lastPlayedDate?.toUtc().toIso8601String(),
      },
    );
  }

  /// Subtitles that the server's own subtitle providers find for an item,
  /// as Emby RemoteSubtitleInfo objects. [language] is a three-letter code.
  Future<List<Map<String, dynamic>>> searchRemoteSubtitles(
    EmbyAccount account, {
    required String itemId,
    required String language,
    CancelToken? cancelToken,
  }) => _call(
    account,
    'Items/${_id(itemId)}/RemoteSearch/Subtitles/${_id(language)}',
    (response) => embyObjects(_json(response)),
    endpoint: 'Items/{itemId}/RemoteSearch/Subtitles/{language}',
    cancelToken: cancelToken,
  );

  /// Has the server download a subtitle found by [searchRemoteSubtitles];
  /// it then shows up as an external subtitle stream of the item.
  Future<void> downloadRemoteSubtitle(
    EmbyAccount account, {
    required String itemId,
    required String subtitleId,
    CancelToken? cancelToken,
  }) => _call(
    account,
    'Items/${_id(itemId)}/RemoteSearch/Subtitles/${_id(subtitleId)}',
    _ignore,
    endpoint: 'Items/{itemId}/RemoteSearch/Subtitles/{subtitleId}',
    method: 'POST',
    cancelToken: cancelToken,
  );

  void close() {
    _verifiedRestoredRoutes.clear();
    _images.clear();
    _imageBytes = 0;
    _transport.close();
  }
}
