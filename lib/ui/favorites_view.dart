import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'browse_controls.dart';
import 'library_views.dart';
import 'navigation.dart';
import 'play_queue.dart';
import 'widgets.dart';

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

const _historySorts = [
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
  bool _history = false;
  FavoriteKind _kind = FavoriteKind.all;
  int _revision = 0;

  BrowseScope get _scope => widget.scope;

  int get _combinedRevision => widget.revision + _revision;

  Future<void> _open(EmbyItem item) => openItem(context, _scope, item);

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, _scope.television);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PageHeading(
                title: '收藏',
                action: IconButton(
                  tooltip: '刷新',
                  onPressed: () => setState(() => _revision++),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ),
              const SizedBox(height: 14),
              FocusTraversalGroup(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      autofocus: _scope.television,
                      avatar: const Icon(Icons.bookmark_outline_rounded),
                      label: const Text('我的收藏'),
                      selected: !_history,
                      onSelected: (_) => setState(() => _history = false),
                    ),
                    ChoiceChip(
                      avatar: const Icon(Icons.history_rounded),
                      label: const Text('观看记录'),
                      selected: _history,
                      onSelected: (_) => setState(() => _history = true),
                    ),
                  ],
                ),
              ),
              if (!_history) ...[
                const SizedBox(height: 10),
                FocusTraversalGroup(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final kind in FavoriteKind.values)
                        ChoiceChip(
                          label: Text(kind.label),
                          selected: _kind == kind,
                          onSelected: (_) => setState(() => _kind = kind),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(child: _body()),
      ],
    );
  }

  Widget _body() {
    if (_history) {
      return QueryCatalog(
        key: const ValueKey('history'),
        api: _scope.api,
        account: _scope.account,
        television: _scope.television,
        revision: _combinedRevision,
        sorts: _historySorts,
        filterable: false,
        emptyTitle: '还没有看过的内容',
        query: const EmbyQuery(
          includeTypes: ['Movie', 'Episode'],
          filters: {'IsPlayed'},
          sortBy: ['DatePlayed'],
          descending: true,
        ),
        onOpen: _open,
      );
    }
    if (_kind == FavoriteKind.people) {
      return ValueListenableBuilder<int>(
        valueListenable: _scope.activity.favoritesChanged,
        builder: (_, changes, _) => PeopleGrid(
          key: ValueKey('people-$_combinedRevision-$changes'),
          scope: _scope,
          emptyTitle: '还没有收藏演员',
          paged: false,
          load: (_, cancelToken) async => (await loadFavorites(
            _scope.api,
            _scope.account,
            const EmbyQuery(descending: true),
            _scope.activity.favoriteTimes,
            cancelToken,
            people: true,
          )).items,
        ),
      );
    }
    return QueryCatalog(
      key: ValueKey(_kind),
      api: _scope.api,
      account: _scope.account,
      television: _scope.television,
      revision: _combinedRevision,
      sorts: _favoriteSorts,
      favorites: _scope.activity,
      emptyTitle: '收藏列表为空',
      query: EmbyQuery(
        includeTypes: _kind.types,
        sortBy: addedSort.fields,
        descending: true,
        filters: const {'IsFavorite'},
      ),
      onOpen: _open,
      // Favorite series and collections are not videos themselves.
      onRandomPlay:
          _kind == FavoriteKind.series || _kind == FavoriteKind.collections
          ? null
          : (query) => playRandom(context, _scope, query),
    );
  }
}
