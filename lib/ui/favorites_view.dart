import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'account_results.dart';
import 'browse_controls.dart';
import 'library_views.dart';
import 'navigation.dart';
import 'play_queue.dart';
import 'widgets.dart';
import 'watch_history_page.dart';

enum FavoriteKind {
  all('全部', ['Movie', 'Series', 'Episode', 'BoxSet']),
  movies('电影', ['Movie']),
  series('剧集', ['Series']),
  episodes('单集', ['Episode']),
  collections('合集', ['BoxSet']),
  people('演员', []);

  const FavoriteKind(this.label, this.types);

  final String label;
  final List<String> types;
}

const _favoriteSorts = [
  nameSort,
  addedSort,
  SortChoice('发行年份', [
    'ProductionYear',
    'PremiereDate',
    'SortName',
  ], descendingFirst: true),
  SortChoice('评分', ['CommunityRating', 'SortName'], descendingFirst: true),
  SortChoice('播放时间', ['DatePlayed', 'SortName'], descendingFirst: true),
  randomSort,
];

const _playedSorts = [
  SortChoice('播放时间', ['DatePlayed'], descendingFirst: true),
  nameSort,
];

/// Favorites by type, favorite people, and the watch history.
class FavoritesView extends StatefulWidget {
  const FavoritesView({super.key, required this.scope, required this.revision});

  final BrowseScope scope;
  final int revision;

  @override
  State<FavoritesView> createState() => _FavoritesViewState();
}

class _FavoritesViewState extends State<FavoritesView> {
  bool _showPlayed = false;
  FavoriteKind _kind = FavoriteKind.all;
  int _revision = 0;

  BrowseScope get _scope => widget.scope;

  int get _combinedRevision => widget.revision + _revision;

  String? _sourceKey;
  CancelToken? _importing;

  List<EmbyAccount> get _accounts => _scope.controller.accounts;
  EmbyAccount? get _source =>
      _accounts.where((a) => a.key == _sourceKey).firstOrNull;

  @override
  void dispose() {
    _importing?.cancel();
    super.dispose();
  }

  Future<void> _pickSource() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('收藏来源'),
        children: [
          DialogOption(
            autofocus: _source == null,
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('全部 Emby 账号'),
          ),
          for (final account in _accounts)
            DialogOption(
              autofocus: _source?.key == account.key,
              onPressed: () => Navigator.pop(context, account.key),
              child: Text(serverLabel(account, _accounts)),
            ),
        ],
      ),
    );
    if (mounted && selected != null) {
      setState(() => _sourceKey = selected.isEmpty ? null : selected);
    }
  }

  Future<void> _import() async {
    final owner = _scope.controller.cloudUserId;
    if (owner == null || _importing != null) return;
    final people = _kind == FavoriteKind.people;
    final query = _query;
    final source = await showDialog<EmbyAccount>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('从 Emby 导入收藏'),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
            child: Text(
              people
                  ? '选择一个账号，将其收藏的演员添加到当前 Maokai 账号。'
                  : '选择一个账号，将其「${_kind.label}」分类的影视收藏添加到当前 Maokai 账号。不会修改 Emby 收藏。',
            ),
          ),
          for (final (index, account) in _accounts.indexed)
            DialogOption(
              autofocus: index == 0,
              onPressed: () => Navigator.pop(context, account),
              child: Text(serverLabel(account, _accounts)),
            ),
        ],
      ),
    );
    if (!mounted || source == null || _scope.controller.cloudUserId != owner) {
      return;
    }
    final request = CancelToken();
    setState(() => _importing = request);
    try {
      final page = await loadFavorites(
        _scope.api,
        source,
        query,
        () async => const {},
        request,
        people: people,
      );
      if (!mounted || _scope.controller.cloudUserId != owner) return;
      final count = await _scope
          .withAccount(source)
          .activity
          .saveFavorites(owner, page.items, importing: true);
      if (mounted && _scope.controller.cloudUserId == owner) {
        setState(() => _sourceKey = null);
        showMessage(context, '已导入 $count 条新收藏');
      }
    } catch (error, stack) {
      if (!mounted || request.isCancelled) return;
      showFailure(context, recordFailure(error, stack, operation: '导入收藏'));
    } finally {
      if (mounted) setState(() => _importing = null);
    }
  }

  EmbyQuery get _query => EmbyQuery(
    includeTypes:
        _kind == FavoriteKind.all && _scope.controller.cloudUserId != null
        ? [..._kind.types, 'Video']
        : _kind.types,
    sortBy: addedSort.fields,
    descending: true,
    filters: const {'IsFavorite'},
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _scope.activity.favoritesChanged,
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    final gutter = pageGutter(context, _scope.television);
    return LayoutBuilder(
      builder: (context, bounds) {
        final short = bounds.maxHeight < 400;
        final buttons = <Widget>[
          ChoiceChip(
            autofocus: _scope.television,
            showCheckmark: false,
            avatar: const Icon(Icons.bookmark_outline_rounded),
            label: const Text('我的收藏'),
            selected: !_showPlayed,
            onSelected: (_) => setState(() => _showPlayed = false),
          ),
          ChoiceChip(
            showCheckmark: false,
            avatar: const Icon(Icons.check_circle_outline_rounded),
            label: const Text('Emby 已看'),
            selected: _showPlayed,
            onSelected: (_) => setState(() => _showPlayed = true),
          ),
          if (!_showPlayed && _scope.controller.cloudUserId != null)
            TextButton.icon(
              onPressed: _importing == null ? _import : null,
              icon: const Icon(Icons.download_outlined, size: 18),
              label: Text(_importing == null ? '从 Emby 导入' : '导入中…'),
            ),
        ];
        final filters = <Widget>[
          if (!_showPlayed) ...[
            for (final kind in FavoriteKind.values)
              ChoiceChip(
                label: Text(kind.label),
                selected: _kind == kind,
                onSelected: (_) => setState(() => _kind = kind),
              ),
            if (_accounts.length > 1)
              OutlinedButton.icon(
                onPressed: _pickSource,
                icon: const Icon(Icons.dns_outlined, size: 18),
                label: Text(
                  _source == null
                      ? '全部 Emby 账号'
                      : serverLabel(_source!, _accounts),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ];
        // On short windows the controls share one horizontal strip so they
        // can't push the catalog out of view. Keep TV controls in focus order.
        Widget controls(List<Widget> children, {bool scroll = false}) {
          final group = Wrap(spacing: 8, runSpacing: 8, children: children);
          if (_scope.television && !scroll) return group;
          return FocusTraversalGroup(
            policy: _scope.television ? LineTraversalPolicy() : null,
            child: scroll
                ? SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: group,
                  )
                : group,
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FocusTraversalGroup(
              policy: _scope.television ? LineTraversalPolicy() : null,
              child: Padding(
                padding: EdgeInsets.fromLTRB(gutter, short ? 6 : 18, gutter, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _heading(context),
                    SizedBox(height: short ? 4 : 12),
                    if (short)
                      controls([...buttons, ...filters], scroll: true)
                    else ...[
                      controls(buttons),
                      if (filters.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        controls(
                          filters,
                          scroll: bounds.maxWidth < 700 && !_scope.television,
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
            Expanded(child: _body()),
          ],
        );
      },
    );
  }

  Widget _heading(BuildContext context) => PageHeading(
    title: '收藏',
    action: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        OutlinedButton.icon(
          onPressed: () => openWatchHistory(context, _scope),
          style: OutlinedButton.styleFrom(
            shape: const StadiumBorder(),
            minimumSize: const Size(48, 42),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          icon: const Icon(Icons.history_rounded, size: 19),
          label: const Text('观看历史'),
        ),
        const SizedBox(width: 6),
        IconButton(
          tooltip: '刷新',
          onPressed: () => setState(() => _revision++),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
  );

  Widget _body() {
    if (_showPlayed) {
      return QueryCatalog(
        key: const ValueKey('emby-played'),
        api: _scope.api,
        account: _scope.account,
        television: _scope.television,
        revision: _combinedRevision,
        sorts: _playedSorts,
        filterable: false,
        emptyTitle: '还没有看过的内容',
        query: const EmbyQuery(
          includeTypes: ['Movie', 'Episode'],
          filters: {'IsPlayed'},
          sortBy: ['DatePlayed'],
          descending: true,
        ),
        onOpen: (item) => openItem(context, _scope, item),
      );
    }
    if (_accounts.length > 1 && _source == null) {
      return _CombinedFavorites(
        key: ValueKey((
          _scope.controller.cloudUserId,
          _kind,
          _scope.controller.connectionVersion,
          _accounts.map((a) => a.key).join(','),
        )),
        scope: _scope,
        revision: _combinedRevision,
        kind: _kind,
        query: _query,
      );
    }
    final scope = _scope.withAccount(_source ?? _scope.account);
    if (_kind == FavoriteKind.people) {
      return ValueListenableBuilder<int>(
        valueListenable: scope.activity.favoritesChanged,
        builder: (_, changes, _) => PeopleGrid(
          key: ValueKey((scope.account.key, _combinedRevision, changes)),
          scope: scope,
          emptyTitle: '还没有收藏演员',
          paged: false,
          load: (_, cancelToken) async => (await loadFavorites(
            scope.api,
            scope.account,
            _query,
            scope.activity.favoriteTimes,
            cancelToken,
            people: true,
            maokai: scope.activity.owner != null,
          )).items,
        ),
      );
    }
    return QueryCatalog(
      key: ValueKey((_kind, scope.account.key, scope.activity.owner)),
      api: scope.api,
      account: scope.account,
      television: scope.television,
      revision: _combinedRevision,
      sorts: _favoriteSorts,
      favorites: scope.activity,
      emptyTitle: '收藏列表为空',
      query: _query,
      onOpen: (item) => openItem(context, scope, item),
      // Favorite series and collections are not videos themselves.
      onRandomPlay:
          _kind == FavoriteKind.series || _kind == FavoriteKind.collections
          ? null
          : (query) => playRandom(context, scope, query),
    );
  }
}

/// Each account can finish or fail independently. Keep the other results
/// visible during a retry or when a remote edit refreshes just one account.
class _CombinedFavorites extends StatefulWidget {
  const _CombinedFavorites({
    super.key,
    required this.scope,
    required this.revision,
    required this.kind,
    required this.query,
  });

  final BrowseScope scope;
  final int revision;
  final FavoriteKind kind;
  final EmbyQuery query;

  @override
  State<_CombinedFavorites> createState() => _CombinedFavoritesState();
}

class _CombinedFavoritesState extends State<_CombinedFavorites> {
  late final _accounts = widget.scope.controller.accounts;
  late EmbyQuery _query = widget.query;
  final _requests = <String, CancelToken>{};
  final _listeners = <String, VoidCallback>{};
  final _items = <String, List<EmbyItem>>{};
  final _times = <String, Map<String, int>>{};
  final _failed = <String>{};
  List<AggregateEntry> _entries = [];

  bool get _people => widget.kind == FavoriteKind.people;

  @override
  void initState() {
    super.initState();
    for (final account in _accounts) {
      void refresh() => unawaited(_load(account));
      _listeners[account.key] = refresh;
      widget.scope
          .withAccount(account)
          .activity
          .favoritesChanged
          .addListener(refresh);
      refresh();
    }
  }

  @override
  void didUpdateWidget(_CombinedFavorites oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) {
      for (final account in _accounts) {
        unawaited(_load(account));
      }
    }
  }

  @override
  void dispose() {
    for (final request in _requests.values) {
      request.cancel();
    }
    for (final account in _accounts) {
      widget.scope
          .withAccount(account)
          .activity
          .favoritesChanged
          .removeListener(_listeners[account.key]!);
    }
    super.dispose();
  }

  Future<void> _load(EmbyAccount account) async {
    final key = account.key;
    final activity = widget.scope.withAccount(account).activity;
    final request = CancelToken();
    _requests[key]?.cancel();
    setState(() {
      _requests[key] = request;
      _failed.remove(key);
    });
    try {
      final maokai = activity.owner != null;
      final times = await activity.favoriteTimes();
      if (request.isCancelled) return;
      final page = await loadFavorites(
        widget.scope.api,
        account,
        widget.query,
        () async => times,
        request,
        people: _people,
        maokai: maokai,
      );
      if (request.isCancelled) return;
      _items[key] = page.items;
      _times[key] = times;
      _merge();
    } catch (error, stack) {
      if (request.isCancelled) return;
      recordFailure(error, stack, operation: '读取账号收藏');
      _failed.add(key);
      _items.remove(key);
      _merge();
    } finally {
      if (!request.isCancelled) setState(() => _requests.remove(key));
    }
  }

  void _merge() {
    final entries = mergeAcrossServers([
      for (final account in _accounts)
        if (_items[account.key] case final items?)
          (account: account, items: items),
    ]);
    _entries = sortFavorites(
      entries,
      _query,
      (entry) => entry.copies
          .map((copy) => favoriteTime(copy.item, _times[copy.account.key]!))
          .reduce((a, b) => a > b ? a : b),
      itemOf: (entry) => entry.item,
    );
  }

  Future<void> _sort() async {
    final picked = await pickSort(
      context,
      choices: _favoriteSorts,
      current: _query.sortBy,
      descending: _query.descending,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _query = _query.copyWith(
        sortBy: picked.fields,
        descending: picked.descending,
      );
      _merge();
    });
  }

  Future<void> _randomPlay() async {
    // A playback queue authenticates as a single Emby account.
    final candidates = [
      for (final entry in _entries)
        for (final copy in entry.copies)
          if (canQueue(copy.item)) copy,
    ]..shuffle();
    if (candidates.isEmpty) {
      showMessage(context, '没有可以播放的视频');
      return;
    }
    final source = candidates.first.account;
    final queue = candidates
        .where((copy) => copy.account.key == source.key)
        .map((copy) => copy.item)
        .take(randomPlayLimit)
        .toList();
    final scope = widget.scope.withAccount(source);
    await playQueue(context, scope, queue.first, queue);
    scope.changed();
  }

  @override
  Widget build(BuildContext context) {
    final scope = widget.scope;
    final gutter = pageGutter(context, scope.television);
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 12),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BrowseControls(
                  sortLabel: sortChoiceFor(_favoriteSorts, _query.sortBy).label,
                  descending: _query.descending,
                  random: _query.isRandom,
                  onSort: _sort,
                  total: _entries.length,
                  noun: _people ? '人' : '部',
                  trailing: [
                    if (!_people &&
                        widget.kind != FavoriteKind.series &&
                        widget.kind != FavoriteKind.collections)
                      RandomPlayButton(onPressed: _randomPlay),
                  ],
                ),
                if (_requests.isNotEmpty) const LinearProgressIndicator(),
                for (final account in _accounts)
                  if (_failed.contains(account.key))
                    TextButton.icon(
                      onPressed: () => _load(account),
                      icon: const Icon(Icons.refresh_rounded),
                      label: Text('${serverLabel(account, _accounts)} 加载失败，重试'),
                    ),
              ],
            ),
          ),
        ),
        if (_entries.isNotEmpty)
          AccountResultGrid(
            entries: _entries,
            scope: scope,
            people: _people,
            onOpen: (item, origin) => openItem(context, origin, item),
          )
        else if (_requests.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: PageMessage(
              icon: Icons.bookmark_outline_rounded,
              title: _failed.isNotEmpty
                  ? '部分收藏暂时无法读取'
                  : _people
                  ? '还没有收藏演员'
                  : '收藏列表为空',
            ),
          ),
      ],
    );
  }
}
