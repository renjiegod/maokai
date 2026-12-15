import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../cloud/library_sync.dart';
import '../emby/emby.dart';
import 'library_preferences.dart';
import 'library_views.dart';
import 'play_queue.dart';
import 'theme.dart';
import 'widgets.dart';

/// One way to order a list.
class SortChoice {
  const SortChoice(this.label, this.fields, {this.descendingFirst = false});

  final String label;

  /// Emby sort fields, applied in order.
  final List<String> fields;

  /// Newest, highest or longest first when the choice is picked.
  final bool descendingFirst;

  String get key => fields.join(',');
}

const nameSort = SortChoice('名称', ['SortName']);
const addedSort = SortChoice('加入时间', [
  'DateCreated',
  'SortName',
], descendingFirst: true);
const randomSort = SortChoice('随机', ['Random']);

/// Orders offered for movie and series lists.
const catalogSorts = [
  nameSort,
  addedSort,
  SortChoice('更新时间', [
    'DateLastContentAdded',
    'SortName',
  ], descendingFirst: true),
  SortChoice('发行年份', [
    'ProductionYear',
    'PremiereDate',
    'SortName',
  ], descendingFirst: true),
  SortChoice('首播日期', ['PremiereDate', 'SortName'], descendingFirst: true),
  SortChoice('评分', ['CommunityRating', 'SortName'], descendingFirst: true),
  SortChoice('影评评分', ['CriticRating', 'SortName'], descendingFirst: true),
  SortChoice('时长', ['Runtime', 'SortName']),
  SortChoice('播放时间', ['DatePlayed', 'SortName'], descendingFirst: true),
  SortChoice('播放次数', ['PlayCount', 'SortName'], descendingFirst: true),
  randomSort,
];

/// Orders that make sense inside folders.
const folderSorts = [
  SortChoice('名称', ['IsFolder', 'SortName']),
  SortChoice('加入时间', ['DateCreated', 'SortName'], descendingFirst: true),
];

SortChoice sortChoiceFor(List<SortChoice> choices, List<String> fields) {
  final key = fields.join(',');
  return choices.where((choice) => choice.key == key).firstOrNull ??
      choices.first;
}

/// Lets the user pick an order. Picking the current order again flips its
/// direction, and picking 随机 again reshuffles.
Future<({List<String> fields, bool descending})?> pickSort(
  BuildContext context, {
  required List<SortChoice> choices,
  required List<String> current,
  required bool descending,
}) {
  final selected = sortChoiceFor(choices, current);
  return showDialog<({List<String> fields, bool descending})>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('排序方式'),
      children: [
        for (final choice in choices)
          DialogOption(
            autofocus: choice.key == selected.key,
            onPressed: () => Navigator.pop(context, (
              fields: choice.fields,
              descending: choice.key == selected.key
                  ? !descending
                  : choice.descendingFirst,
            )),
            child: _SortRow(
              choice: choice,
              selected: choice.key == selected.key,
              descending: descending,
            ),
          ),
      ],
    ),
  );
}

class _SortRow extends StatelessWidget {
  const _SortRow({
    required this.choice,
    required this.selected,
    required this.descending,
  });

  final SortChoice choice;
  final bool selected;
  final bool descending;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        size: 18,
        color: selected ? MaokaiColors.accent : MaokaiColors.muted,
      ),
      const SizedBox(width: 12),
      Expanded(child: Text(choice.label)),
      if (selected && choice.key != randomSort.key)
        Text(
          descending ? '降序' : '升序',
          style: const TextStyle(color: MaokaiColors.muted, fontSize: 12),
        )
      else if (selected)
        const Icon(Icons.shuffle_rounded, size: 16, color: MaokaiColors.muted),
    ],
  );
}

/// Sort and filter buttons above a list, with the number of results.
class BrowseControls extends StatelessWidget {
  const BrowseControls({
    super.key,
    required this.sortLabel,
    required this.descending,
    required this.onSort,
    this.random = false,
    this.onFilter,
    this.narrowing = 0,
    this.total,
    this.noun = '部',
    this.leading = const [],
    this.trailing = const [],
  });

  final String sortLabel;
  final bool descending;
  final bool random;
  final VoidCallback onSort;
  final VoidCallback? onFilter;

  /// How many filters are active, shown on the filter button.
  final int narrowing;
  final int? total;
  final String noun;
  final List<Widget> leading;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final activeFilterStyle = narrowing > 0
        ? OutlinedButton.styleFrom(
            foregroundColor: MaokaiColors.accent,
            backgroundColor: MaokaiColors.accent.withValues(alpha: 0.12),
          ).copyWith(
            side: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.focused)
                  ? const BorderSide(color: MaokaiColors.accent, width: 2)
                  : BorderSide(
                      color: MaokaiColors.accent.withValues(alpha: 0.65),
                    ),
            ),
          )
        : null;
    return ControlRow(
      leftTarget: TvRailScope.maybeOf(context)?.activeNavFocus,
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ...leading,
          OutlinedButton.icon(
            onPressed: onSort,
            icon: Icon(
              random
                  ? Icons.shuffle_rounded
                  : descending
                  ? Icons.arrow_downward_rounded
                  : Icons.arrow_upward_rounded,
              size: 18,
            ),
            label: Text(sortLabel),
          ),
          if (onFilter != null)
            OutlinedButton.icon(
              style: activeFilterStyle,
              onPressed: onFilter,
              icon: const Icon(Icons.tune_rounded, size: 18),
              label: Text(narrowing == 0 ? '筛选' : '筛选 · $narrowing'),
            ),
          ...trailing,
          if (total != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '共 $total $noun',
                style: const TextStyle(color: MaokaiColors.muted),
              ),
            ),
        ],
      ),
    );
  }
}

/// Edits the narrowing part of [query] as a draft: nothing changes until
/// 确定, and 恢复默认 clears every filter offered here.
Future<EmbyQuery?> pickFilters(
  BuildContext context, {
  required EmbyApi api,
  required EmbyAccount account,
  required EmbyQuery query,
  required bool television,
}) => showDialog<EmbyQuery>(
  context: context,
  builder: (context) => _FilterDialog(
    api: api,
    account: account,
    query: query,
    television: television,
  ),
);

class _FilterDialog extends StatefulWidget {
  const _FilterDialog({
    required this.api,
    required this.account,
    required this.query,
    required this.television,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyQuery query;
  final bool television;

  @override
  State<_FilterDialog> createState() => _FilterDialogState();
}

class _FilterDialogState extends State<_FilterDialog> {
  static const _played = {'IsPlayed', 'IsUnplayed'};
  static const _ratings = [6.0, 7.0, 8.0, 9.0];

  late EmbyQuery _draft = widget.query;
  late final Future<({List<EmbyItem> genres, List<int> years})> _options;

  /// Loaded apart from genres and years, so either can fail alone.
  late final Future<({List<String> ratings, List<String> tags})> _labels;
  final _request = CancelToken();

  @override
  void initState() {
    super.initState();
    _options = _loadOptions();
    _options.ignore();
    _labels = _loadLabels();
    _labels.ignore();
  }

  Future<({List<String> ratings, List<String> tags})> _loadLabels() async {
    final query = widget.query;
    final results = await Future.wait([
      widget.api.officialRatings(
        widget.account,
        parentId: query.parentId,
        includeTypes: query.includeTypes,
        cancelToken: _request,
      ),
      widget.api.tags(
        widget.account,
        parentId: query.parentId,
        includeTypes: query.includeTypes,
        cancelToken: _request,
      ),
    ]);
    return (ratings: results[0], tags: results[1]);
  }

  Future<({List<EmbyItem> genres, List<int> years})> _loadOptions() async {
    final query = widget.query;
    final results = await Future.wait([
      widget.api.genres(
        widget.account,
        parentId: query.parentId,
        includeTypes: query.includeTypes,
        cancelToken: _request,
      ),
      widget.api.years(
        widget.account,
        parentId: query.parentId,
        includeTypes: query.includeTypes,
        cancelToken: _request,
      ),
    ]);
    return (
      genres: results[0] as List<EmbyItem>,
      years: results[1] as List<int>,
    );
  }

  @override
  void dispose() {
    _request.cancel();
    super.dispose();
  }

  String? get _playState => _draft.filters.where(_played.contains).firstOrNull;

  void _setPlayState(String? value) => setState(() {
    _draft = _draft.copyWith(
      filters: {
        ..._draft.filters.where((filter) => !_played.contains(filter)),
        ?value,
      },
    );
  });

  void _reset() => setState(() {
    _draft = _draft.copyWith(
      filters: _draft.filters
          .where((filter) => !_played.contains(filter))
          .toSet(),
      genreIds: const [],
      years: const [],
      clearResolution: true,
      clearMinRating: true,
      tags: const [],
      officialRatings: const [],
      clearHasSubtitles: true,
    );
  });

  /// Chips for names such as tags, keeping picked ones the server no
  /// longer lists, so they can still be cleared.
  List<Widget> _nameChips(
    List<String> options,
    List<String> Function(EmbyQuery draft) picked,
    EmbyQuery Function(List<String> values) update,
  ) => [
    for (final name in {...options, ...picked(_draft)})
      FilterChip(
        label: Text(name),
        selected: picked(_draft).contains(name),
        onSelected: (selected) => setState(() {
          final current = picked(_draft);
          _draft = update(
            selected
                ? [...current, name]
                : current.where((entry) => entry != name).toList(),
          );
        }),
      ),
  ];

  Widget _group(String title, List<Widget> chips) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: chips),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final playState = _playState;
    // Up and down move line by line, so short rows of chips off to the side
    // are not skipped on the way to and from the buttons.
    return FocusTraversalGroup(
      policy: LineTraversalPolicy(),
      child: AlertDialog(
        title: const Text('筛选'),
        scrollable: true,
        content: SizedBox(
          width: 520,
          child: FocusTraversalGroup(
            policy: LineTraversalPolicy(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _group('播放状态', [
                  for (final (value, label) in [
                    (null, '全部'),
                    ('IsUnplayed', '未看'),
                    ('IsPlayed', '已看'),
                  ])
                    ChoiceChip(
                      autofocus: widget.television && value == playState,
                      label: Text(label),
                      selected: playState == value,
                      onSelected: (_) => _setPlayState(value),
                    ),
                ]),
                _group('分辨率', [
                  ChoiceChip(
                    label: const Text('不限'),
                    selected: _draft.resolution == null,
                    onSelected: (_) => setState(
                      () => _draft = _draft.copyWith(clearResolution: true),
                    ),
                  ),
                  for (final resolution in EmbyResolution.values)
                    ChoiceChip(
                      label: Text(resolution.label),
                      selected: _draft.resolution == resolution,
                      onSelected: (_) => setState(
                        () => _draft = _draft.copyWith(resolution: resolution),
                      ),
                    ),
                ]),
                _group('评分', [
                  ChoiceChip(
                    label: const Text('不限'),
                    selected: _draft.minRating == null,
                    onSelected: (_) => setState(
                      () => _draft = _draft.copyWith(clearMinRating: true),
                    ),
                  ),
                  for (final rating in _ratings)
                    ChoiceChip(
                      label: Text('${rating.toStringAsFixed(0)} 分以上'),
                      selected: _draft.minRating == rating,
                      onSelected: (_) => setState(
                        () => _draft = _draft.copyWith(minRating: rating),
                      ),
                    ),
                ]),
                _group('字幕', [
                  for (final (value, label) in [
                    (null, '不限'),
                    (true, '有字幕'),
                    (false, '无字幕'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: _draft.hasSubtitles == value,
                      onSelected: (_) => setState(
                        () => _draft = value == null
                            ? _draft.copyWith(clearHasSubtitles: true)
                            : _draft.copyWith(hasSubtitles: value),
                      ),
                    ),
                ]),
                FutureBuilder(
                  future: _options,
                  builder: (context, snapshot) {
                    final options = snapshot.data;
                    if (options == null) {
                      return snapshot.hasError
                          ? const Text(
                              '类型和年份暂时无法载入。',
                              style: TextStyle(color: MaokaiColors.muted),
                            )
                          : const Padding(
                              padding: EdgeInsets.all(12),
                              child: Center(child: CircularProgressIndicator()),
                            );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (options.genres.isNotEmpty)
                          _group('类型', [
                            for (final genre in options.genres)
                              FilterChip(
                                label: Text(genre.name),
                                selected: _draft.genreIds.contains(genre.id),
                                onSelected: (selected) => setState(() {
                                  _draft = _draft.copyWith(
                                    genreIds: selected
                                        ? [..._draft.genreIds, genre.id]
                                        : _draft.genreIds
                                              .where((id) => id != genre.id)
                                              .toList(),
                                  );
                                }),
                              ),
                          ]),
                        if (options.years.isNotEmpty)
                          _group('年份', [
                            for (final year in options.years)
                              FilterChip(
                                label: Text('$year'),
                                selected: _draft.years.contains(year),
                                onSelected: (selected) => setState(() {
                                  _draft = _draft.copyWith(
                                    years: selected
                                        ? [..._draft.years, year]
                                        : _draft.years
                                              .where((entry) => entry != year)
                                              .toList(),
                                  );
                                }),
                              ),
                          ]),
                      ],
                    );
                  },
                ),
                FutureBuilder(
                  future: _labels,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          '分级和标签暂时无法载入。',
                          style: TextStyle(color: MaokaiColors.muted),
                        ),
                      );
                    }
                    final labels = snapshot.data;
                    if (labels == null) return const SizedBox.shrink();
                    final ratings = _nameChips(
                      labels.ratings,
                      (draft) => draft.officialRatings,
                      (values) => _draft.copyWith(officialRatings: values),
                    );
                    final tags = _nameChips(
                      labels.tags,
                      (draft) => draft.tags,
                      (values) => _draft.copyWith(tags: values),
                    );
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (ratings.isNotEmpty) _group('分级', ratings),
                        if (tags.isNotEmpty) _group('标签', tags),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: _reset, child: const Text('恢复默认')),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, _draft),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }
}

/// A sortable, filterable grid of the items matching a query.
class QueryCatalog extends StatefulWidget {
  const QueryCatalog({
    super.key,
    required this.api,
    required this.account,
    required this.television,
    required this.query,
    required this.onOpen,
    this.revision = 0,
    this.sorts = catalogSorts,
    this.filterable = true,
    this.onQueryChanged,
    this.emptyTitle = '这里还没有电影或剧集',
    this.leading = const [],
    this.trailing = const [],
    this.onMenu,
    this.autofocus = false,
    this.onRandomPlay,
    this.display,
    this.favorites,
  });

  final LibraryActivity? favorites;
  final EmbyApi api;
  final EmbyAccount account;
  final bool television;

  /// Focuses the first title once it loads.
  final bool autofocus;

  /// Shows 随机播放, which plays random videos matching the current
  /// filters.
  final Future<void> Function(EmbyQuery query)? onRandomPlay;

  /// Grid or list, card size and artwork. Null shows the standard posters.
  final LibraryDisplay? display;

  /// The starting query. A different query replaces the user's choices.
  final EmbyQuery query;
  final MediaSelection onOpen;
  final int revision;
  final List<SortChoice> sorts;
  final bool filterable;

  /// Reports sort and filter changes, e.g. to remember them.
  final ValueChanged<EmbyQuery>? onQueryChanged;
  final String emptyTitle;
  final List<Widget> leading;
  final List<Widget> trailing;
  final void Function(EmbyItem item)? onMenu;

  @override
  State<QueryCatalog> createState() => _QueryCatalogState();
}

class _QueryCatalogState extends State<QueryCatalog> {
  late EmbyQuery _query = widget.query;
  int _version = 0;
  int? _total;

  @override
  void didUpdateWidget(covariant QueryCatalog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query.signature != widget.query.signature) {
      _query = widget.query;
      _total = null;
      _version++;
    }
  }

  void _apply(EmbyQuery query) {
    setState(() {
      _query = query;
      _total = null;
      _version++;
    });
    widget.onQueryChanged?.call(query);
  }

  Future<void> _sort() async {
    final picked = await pickSort(
      context,
      choices: widget.sorts,
      current: _query.sortBy,
      descending: _query.descending,
    );
    if (picked != null && mounted) {
      _apply(
        _query.copyWith(sortBy: picked.fields, descending: picked.descending),
      );
    }
  }

  Future<void> _filter() async {
    final picked = await pickFilters(
      context,
      api: widget.api,
      account: widget.account,
      query: _query,
      television: widget.television,
    );
    if (picked != null && mounted) _apply(picked);
  }

  @override
  Widget build(BuildContext context) {
    final favorites = widget.favorites;
    if (favorites == null) return _catalog(0);
    return ValueListenableBuilder<int>(
      valueListenable: favorites.favoritesChanged,
      builder: (_, changes, _) => _catalog(changes),
    );
  }

  Widget _catalog(int changes) {
    final sort = sortChoiceFor(widget.sorts, _query.sortBy);
    return CatalogView(
      queryKey: (_version, widget.favorites?.owner),
      api: widget.api,
      account: widget.account,
      television: widget.television,
      revision: widget.revision + changes,
      autofocus: widget.autofocus,
      display: widget.display,
      emptyTitle: _query.narrowing > 0 ? '没有符合筛选条件的内容' : widget.emptyTitle,
      header: BrowseControls(
        sortLabel: sort.label,
        descending: _query.descending,
        random: _query.isRandom,
        onSort: _sort,
        onFilter: widget.filterable ? _filter : null,
        narrowing: _query.narrowing,
        total: _total,
        leading: widget.leading,
        trailing: [
          ...widget.trailing,
          if (widget.onRandomPlay case final play?)
            RandomPlayButton(onPressed: () => play(_query)),
        ],
      ),
      onTotal: (total) {
        if (mounted && total != _total) setState(() => _total = total);
      },
      load: (offset, cancelToken) => widget.favorites != null
          ? loadFavorites(
              widget.api,
              widget.account,
              _query,
              widget.favorites!.favoriteTimes,
              cancelToken,
              maokai: widget.favorites!.owner != null,
            )
          : widget.api.browse(
              widget.account,
              _query,
              startIndex: offset,
              cancelToken: cancelToken,
            ),
      onOpen: widget.onOpen,
      onMenu: widget.onMenu,
    );
  }
}
