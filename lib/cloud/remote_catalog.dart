import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../emby/emby.dart';
import 'remote.dart';

const remoteCatalogVersion = 1;

enum RemoteCatalogCommand {
  catalogHome,
  catalogList,
  catalogDetail,
  catalogOpen,
  catalogPlay;

  static final byName = values.asNameMap();
}

const _invalidReply = RemoteFailure('电视返回了无法识别的媒体资料。');
const _titleTypes = ['Movie', 'Series', 'Video'];
const _catalogTypes = [
  ..._titleTypes,
  'Season',
  'Episode',
  'CollectionFolder',
  'UserView',
];

EmbyItem readRemoteCatalogItem(Object? value) {
  if (value is! Map<String, Object?>) throw _invalidReply;
  final item = EmbyItem.fromJson(value);
  if (item.id.isEmpty || !_catalogTypes.contains(item.type)) {
    throw _invalidReply;
  }
  return item;
}

class RemoteCatalogPage {
  const RemoteCatalogPage(this.scope, this.items, this.nextStart);

  final String scope;
  final List<EmbyItem> items;
  final int? nextStart;

  factory RemoteCatalogPage.fromJson(Map<String, Object?> json) {
    final scope = json['scope'];
    final items = json['items'];
    final next = json['nextStart'];
    if (scope is! String ||
        scope.isEmpty ||
        items is! List ||
        (next != null && (next is! int || next <= 0))) {
      throw _invalidReply;
    }
    return RemoteCatalogPage(
      scope,
      items.map(readRemoteCatalogItem).toList(),
      next as int?,
    );
  }
}

typedef OpenRemoteCatalogItem = Future<void> Function(
  EmbyAccount account,
  EmbyItem item, {
  required bool play,
  required void Function() checkReady,
});

/// Serves the TV's active Emby library over the signed-in remote-control link.
/// Each host is bound to one library shell, and scopes expire when it changes.
class RemoteCatalogHost {
  RemoteCatalogHost({
    required this.api,
    required this.activeAccount,
    required this.isLocked,
    required this.open,
  });

  final EmbyApi api;
  final EmbyAccount? Function() activeAccount;
  final bool Function() isLocked;
  final OpenRemoteCatalogItem open;
  final _scope = const Uuid().v4();

  static const _pageSize = 16;
  static const _maxResultBytes = 32 * 1024;
  static const _invalidRequest = RemoteFailure('媒体库请求格式无效。');
  static const _expired = RemoteFailure('电视上的媒体库已切换，请返回并刷新列表。');

  Future<Map<String, Object?>?> execute(
    RemoteCatalogCommand command,
    Map<String, Object?> args,
  ) async {
    final requestedScope = args['scope'];
    final newList =
        command == RemoteCatalogCommand.catalogHome ||
        (command == RemoteCatalogCommand.catalogList &&
            !args.containsKey('parentId') &&
            (args['start'] ?? 0) == 0);
    if (requestedScope != _scope && !(requestedScope == null && newList)) {
      throw _expired;
    }
    if (isLocked()) throw const RemoteFailure('请先在电视上解锁 Maokai。');
    final account = activeAccount();
    if (account == null) throw const RemoteFailure('电视尚未打开 Emby 媒体库。');

    void checkReady() {
      if (isLocked()) throw const RemoteFailure('请先在电视上解锁 Maokai。');
      if (activeAccount()?.key != account.key) throw _expired;
    }

    try {
      if (command == RemoteCatalogCommand.catalogHome) {
        final home = await _home(account);
        checkReady();
        return _bounded(home);
      }
      if (command == RemoteCatalogCommand.catalogList) {
        final page = await _list(account, args);
        checkReady();
        return _bounded(page);
      }
      final id = _itemId(args['itemId']);
      final item = await api.detail(account, id);
      checkReady();
      if (item.id != id || !_catalogTypes.contains(item.type)) {
        throw const RemoteFailure('电视上找不到这个媒体条目。');
      }
      if (command == RemoteCatalogCommand.catalogDetail) {
        return _bounded({'item': _details(item)});
      }
      final play = command == RemoteCatalogCommand.catalogPlay;
      if (play && (!item.isPlayable || item.isVirtual)) {
        throw const RemoteFailure('这个条目无法直接播放。');
      }
      await open(account, item, play: play, checkReady: checkReady);
      return null;
    } on EmbyException {
      throw const RemoteFailure('电视无法读取 Emby，请在电视上检查连接后重试。');
    }
  }

  Future<Map<String, Object?>> _home(EmbyAccount account) async {
    final results = await Future.wait([
      api.views(account).catchError((Object _) => const <EmbyItem>[]),
      api.resume(account, limit: 8).catchError((Object _) => const <EmbyItem>[]),
      api.nextUp(account, limit: 8).catchError((Object _) => const <EmbyItem>[]),
      api.latest(account, limit: 12).catchError((Object _) => const <EmbyItem>[]),
    ]);
    List<Map<String, Object?>> encode(List<EmbyItem> items, {int limit = 12}) => [
      for (final item in items.take(limit))
        if (item.id.isNotEmpty && item.id.length <= 128) _summary(item),
    ];
    return {
      'scope': _scope,
      'serverName': _limit(account.serverName, 64),
      'libraries': encode(results[0], limit: 20),
      'resume': encode(results[1].where((i) => i.isPlayable).toList(), limit: 8),
      'nextUp': encode(results[2], limit: 8),
      'latest': encode(
        results[3]
            .where((i) => i.type == 'Movie' || i.type == 'Series')
            .toList(),
        limit: 12,
      ),
    };
  }

  Future<Map<String, Object?>> _list(
    EmbyAccount account,
    Map<String, Object?> args,
  ) async {
    final rawTerm = args['term'] ?? '';
    final start = args['start'] ?? 0;
    final parentId = args['parentId'];
    final parentType = args['parentType'];
    final libraryId = args['libraryId'];
    if (rawTerm is! String ||
        rawTerm.length > 512 ||
        start is! int ||
        start < 0 ||
        start > 0x7fffffff ||
        (parentId == null) != (parentType == null) ||
        (libraryId != null && parentId != null)) {
      throw _invalidRequest;
    }
    final term = rawTerm.trim();
    final types = switch (parentType) {
      null => term.isEmpty ? _titleTypes : [..._titleTypes, 'Episode'],
      'Series' => const ['Season', 'Episode'],
      'Season' => const ['Episode'],
      _ => throw _invalidRequest,
    };
    final effectiveParent = parentId != null
        ? _itemId(parentId)
        : libraryId != null
        ? _itemId(libraryId)
        : null;
    final page = await api.browse(
      account,
      EmbyQuery(
        parentId: effectiveParent,
        includeTypes: types,
        recursive: parentId == null,
        searchTerm: term,
        sortBy: term.isNotEmpty
            ? const []
            : parentId == null
            ? const ['SortName']
            : const ['IndexNumber', 'SortName'],
      ),
      startIndex: start,
      limit: _pageSize,
    );
    final items = page.items.take(_pageSize).toList();
    final next = start + items.length;
    final hasMore =
        items.isNotEmpty &&
        (page.total == null ? items.length == _pageSize : next < page.total!);
    return {
      'scope': _scope,
      'items': [
        for (final item in items)
          if (types.contains(item.type) &&
              item.id.isNotEmpty &&
              item.id.length <= 128)
            _summary(item),
      ],
      if (hasMore) 'nextStart': next,
    };
  }

  String _itemId(Object? value) {
    if (value is! String || value.isEmpty || value.length > 128) {
      throw _invalidRequest;
    }
    return value;
  }

  Map<String, Object?> _bounded(Map<String, Object?> data) {
    if (utf8.encode(jsonEncode(data)).length > _maxResultBytes) {
      throw const RemoteFailure('电视返回的媒体资料过长。');
    }
    return data;
  }
}

// Only send fields that appear in the remote UI. Emby credentials, connection
// addresses, media paths and playback URLs stay on the TV.
Map<String, Object?> _summary(EmbyItem item) => {
  'Id': item.id,
  'Name': _limit(item.name, 128),
  'Type': item.type,
  'CollectionType': ?item.collectionType,
  'ProductionYear': ?item.productionYear,
  'SeriesName': ?_limit(item.seriesName, 96),
  if (item.type == 'Season') 'IndexNumber': ?item.seasonNumber,
  if (item.type == 'Episode') ...{
    'ParentIndexNumber': ?item.seasonNumber,
    'IndexNumber': ?item.episodeNumber,
  },
  if (item.isVirtual) 'LocationType': 'Virtual',
};

Map<String, Object?> _details(EmbyItem item) => {
  ..._summary(item),
  'Overview': ?_limit(item.overview, 3600),
  'RunTimeTicks': ?item.runtimeTicks,
  'OfficialRating': ?_limit(item.officialRating, 32),
  if (item.communityRating?.isFinite == true)
    'CommunityRating': item.communityRating,
  'Genres': item.genres.take(8).map((genre) => _limit(genre, 56)).toList(),
};

String? _limit(String? value, int length) {
  if (value == null) return null;
  final runes = value.runes.take(length + 1).toList();
  return runes.length <= length
      ? value
      : '${String.fromCharCodes(runes.take(length))}…';
}
