import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'library_views.dart';
import 'media_widgets.dart';
import 'navigation.dart';
import 'theme.dart';
import 'widgets.dart';

enum SearchKind {
  all('全部', []),
  movies('电影', ['Movie']),
  series('剧集', ['Series']),
  episodes('单集', ['Episode']),
  collections('合集', ['BoxSet']),
  people('演员', []);

  const SearchKind(this.label, this.types);

  final String label;
  final List<String> types;
}

/// Search with history, results grouped by type, people, and an optional
/// search across every signed-in server.
class SearchView extends StatefulWidget {
  const SearchView({super.key, required this.scope, required this.revision});

  final BrowseScope scope;
  final int revision;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  final _field = TextEditingController();
  Timer? _timer;
  String _query = '';
  SearchKind _kind = SearchKind.all;
  bool _everywhere = false;
  Set<String>? _servers;
  List<String> _history = const [];
  bool _focusResults = false;
  Future<List<List<EmbyItem>>>? _suggestions;

  BrowseScope get _scope => widget.scope;

  List<EmbyAccount> get _accounts => _scope.controller.accounts;

  bool get _canSearchEverywhere => _accounts.length > 1;

  Set<String> get _selectedServers =>
      _servers ?? _accounts.map((account) => account.key).toSet();

  @override
  void initState() {
    super.initState();
    unawaited(_loadHistory());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _field.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    try {
      final history = await _scope.controller.preferences.searchHistory(
        _scope.account,
      );
      if (mounted) setState(() => _history = history);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '读取搜索历史');
    }
  }

  Future<void> _remember(String term) async {
    if (term.trim().isEmpty) return;
    try {
      final history = await _scope.controller.preferences.rememberSearch(
        _scope.account,
        term,
      );
      if (mounted) setState(() => _history = history);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '保存搜索历史');
    }
  }

  Future<void> _forget(String term) async {
    try {
      final history = await _scope.controller.preferences.forgetSearch(
        _scope.account,
        term,
      );
      if (mounted) setState(() => _history = history);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '删除搜索历史');
    }
  }

  Future<void> _clearHistory() async {
    try {
      await _scope.controller.preferences.clearSearchHistory(_scope.account);
      if (mounted) setState(() => _history = const []);
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '清空搜索历史');
      if (mounted) showFailure(context, failure);
    }
  }

  void _change(String value) {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _submit(value, remember: false);
    });
    setState(() {});
  }

  void _submit(
    String value, {
    bool focusResults = false,
    bool remember = true,
  }) {
    _timer?.cancel();
    final query = value.trim();
    final focus = _scope.television && focusResults && query.isNotEmpty;
    if (remember) unawaited(_remember(query));
    if (_query != query || _focusResults != focus) {
      setState(() {
        _query = query;
        _focusResults = focus;
      });
    }
  }

  void _searchFor(String term) {
    _field.text = term;
    _submit(term, focusResults: true);
  }

  Future<void> _open(EmbyItem item, {BrowseScope? scope}) async {
    unawaited(_remember(_query));
    await openItem(context, scope ?? _scope, item);
  }

  Future<List<List<EmbyItem>>> _loadSuggestions() {
    final api = _scope.api;
    final account = _scope.account;
    Future<List<EmbyItem>> page(EmbyQuery query) =>
        api.browse(account, query, limit: 12).then((page) => page.items);
    return Future.wait([
      page(const EmbyQuery(sortBy: ['Random'], filters: {'IsUnplayed'})),
      page(const EmbyQuery(sortBy: ['Random'], minRating: 7.5)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, _scope.television);
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const PageHeading(title: '搜索'),
              const SizedBox(height: 17),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: TextField(
                  controller: _field,
                  textInputAction: TextInputAction.search,
                  onChanged: _change,
                  onSubmitted: (value) => _submit(value, focusResults: true),
                  decoration: InputDecoration(
                    labelText: '电影、剧集或演员',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _field.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空搜索',
                            onPressed: () {
                              _field.clear();
                              _submit('', remember: false);
                              setState(() {});
                            },
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _filters(),
            ],
          ),
        ),
        Expanded(child: _query.isEmpty ? _landing(gutter) : _results()),
      ],
    );
  }

  Widget _filters() => FocusTraversalGroup(
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final kind in SearchKind.values)
          if (!_everywhere || kind != SearchKind.people)
            ChoiceChip(
              label: Text(kind.label),
              selected: _kind == kind,
              onSelected: (_) => setState(() => _kind = kind),
            ),
        if (_canSearchEverywhere)
          FilterChip(
            avatar: const Icon(Icons.hub_outlined, size: 18),
            label: const Text('所有服务器'),
            selected: _everywhere,
            onSelected: (value) => setState(() {
              _everywhere = value;
              if (value && _kind == SearchKind.people) _kind = SearchKind.all;
            }),
          ),
      ],
    ),
  );

  Widget _landing(double gutter) {
    final suggestions = _suggestions ??= _loadSuggestions()..ignore();
    return ListView(
      key: const PageStorageKey('search-landing'),
      padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 34),
      children: [
        if (_everywhere) ...[
          _ServerPicker(
            accounts: _accounts,
            selected: _selectedServers,
            onChanged: (selected) => setState(() => _servers = selected),
          ),
          const SizedBox(height: 20),
        ],
        if (_history.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  '搜索历史',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              TextButton.icon(
                onPressed: _clearHistory,
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('清空'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FocusTraversalGroup(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final term in _history)
                  InputChip(
                    label: Text(term),
                    onPressed: () => _searchFor(term),
                    onDeleted: () => _forget(term),
                    deleteButtonTooltipMessage: '删除这条记录',
                  ),
              ],
            ),
          ),
          const SizedBox(height: 26),
        ],
        FutureBuilder<List<List<EmbyItem>>>(
          future: suggestions,
          builder: (context, snapshot) {
            final rows = snapshot.data;
            if (rows == null) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (title, items) in [
                  ('猜你想看', rows[0]),
                  ('高分推荐', rows[1]),
                ])
                  if (items.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 26),
                      child: PosterShelf(
                        title: title,
                        items: items,
                        api: _scope.api,
                        account: _scope.account,
                        television: _scope.television,
                        onOpen: (item) => openItem(context, _scope, item),
                      ),
                    ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _results() {
    if (_everywhere) {
      return _AggregateSearch(
        key: ValueKey('everywhere-$_query-${_kind.name}-${widget.revision}'),
        scope: _scope,
        accounts: _accounts
            .where((account) => _selectedServers.contains(account.key))
            .toList(),
        query: _query,
        kind: _kind,
        onOpen: (item, scope) => _open(item, scope: scope),
        picker: _ServerPicker(
          accounts: _accounts,
          selected: _selectedServers,
          onChanged: (selected) => setState(() => _servers = selected),
        ),
      );
    }
    return switch (_kind) {
      SearchKind.all => _GroupedResults(
        key: ValueKey('all-$_query-${widget.revision}'),
        scope: _scope,
        query: _query,
        autofocus: _focusResults,
        onOpen: _open,
        onKind: (kind) => setState(() => _kind = kind),
      ),
      SearchKind.people => PeopleGrid(
        key: ValueKey('people-$_query'),
        scope: _scope,
        emptyTitle: '没有找到匹配的演员',
        load: (offset, cancelToken) => _scope.api.people(
          _scope.account,
          searchTerm: _query,
          startIndex: offset,
          limit: PeopleGrid.pageSize,
          cancelToken: cancelToken,
        ),
      ),
      _ => CatalogView(
        key: ValueKey('${_kind.name}-$_query'),
        api: _scope.api,
        account: _scope.account,
        television: _scope.television,
        autofocus: _focusResults,
        revision: widget.revision,
        emptyTitle: '没有找到匹配的${_kind.label}',
        load: (offset, cancelToken) => _scope.api.browse(
          _scope.account,
          EmbyQuery(
            searchTerm: _query,
            includeTypes: _kind.types,
            sortBy: const [],
          ),
          startIndex: offset,
          cancelToken: cancelToken,
        ),
        onOpen: _open,
      ),
    };
  }
}

/// Search results on one server, one shelf per type.
class _GroupedResults extends StatefulWidget {
  const _GroupedResults({
    super.key,
    required this.scope,
    required this.query,
    required this.autofocus,
    required this.onOpen,
    required this.onKind,
  });

  final BrowseScope scope;
  final String query;
  final bool autofocus;
  final Future<void> Function(EmbyItem item) onOpen;
  final ValueChanged<SearchKind> onKind;

  @override
  State<_GroupedResults> createState() => _GroupedResultsState();
}

class _GroupedResultsState extends State<_GroupedResults> {
  static const _shelves = [
    SearchKind.movies,
    SearchKind.series,
    SearchKind.collections,
    SearchKind.episodes,
  ];

  final _request = CancelToken();
  late Future<List<EmbyPage>> _pages;
  late Future<List<EmbyItem>> _people;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final api = widget.scope.api;
    final account = widget.scope.account;
    _pages = Future.wait([
      for (final kind in _shelves)
        api.browse(
          account,
          EmbyQuery(
            searchTerm: widget.query,
            includeTypes: kind.types,
            sortBy: const [],
          ),
          limit: 16,
          cancelToken: _request,
        ),
    ]);
    _people = api.people(
      account,
      searchTerm: widget.query,
      limit: 16,
      cancelToken: _request,
    );
    _pages.ignore();
    _people.ignore();
  }

  @override
  void dispose() {
    _request.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = widget.scope;
    final gutter = pageGutter(context, scope.television);
    return FutureBuilder<List<EmbyPage>>(
      future: _pages,
      builder: (context, snapshot) {
        final pages = snapshot.data;
        if (pages == null) {
          return snapshot.hasError
              ? RetryMessage(
                  error: snapshot.error,
                  retry: () => setState(_load),
                )
              : const Center(child: CircularProgressIndicator());
        }
        return FutureBuilder<List<EmbyItem>>(
          future: _people,
          builder: (context, people) {
            final persons = people.data ?? const <EmbyItem>[];
            final empty =
                pages.every((page) => page.items.isEmpty) &&
                (people.connectionState == ConnectionState.done &&
                    persons.isEmpty);
            if (empty) {
              return const PageMessage(
                icon: Icons.search_off_rounded,
                title: '没有找到匹配的内容',
                description: '换个关键词，或者打开「所有服务器」试试。',
              );
            }
            final firstShelf = _shelves.indexed
                .where((entry) => pages[entry.$1].items.isNotEmpty)
                .firstOrNull
                ?.$1;
            return ListView(
              key: PageStorageKey('search-${widget.query}'),
              padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 34),
              children: [
                for (final (index, kind) in _shelves.indexed)
                  if (pages[index].items.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 26),
                      child: PosterShelf(
                        key: ValueKey('search-${kind.name}'),
                        title: kind.label,
                        subtitle: switch (pages[index].total) {
                          final int total => '共 $total 条',
                          null => null,
                        },
                        items: pages[index].items,
                        api: scope.api,
                        account: scope.account,
                        television: scope.television,
                        autofocus: widget.autofocus && index == firstShelf,
                        landscape: kind == SearchKind.episodes,
                        onMore:
                            (pages[index].total ?? 0) >
                                pages[index].items.length
                            ? () => widget.onKind(kind)
                            : null,
                        onOpen: widget.onOpen,
                      ),
                    ),
                if (persons.isNotEmpty)
                  PersonShelf(
                    title: '演员',
                    people: [
                      for (final person in persons)
                        (person: person, role: null),
                    ],
                    api: scope.api,
                    account: scope.account,
                    television: scope.television,
                    onMore: persons.length >= 16
                        ? () => widget.onKind(SearchKind.people)
                        : null,
                    onOpen: widget.onOpen,
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Chips choosing which signed-in servers a search covers.
class _ServerPicker extends StatelessWidget {
  const _ServerPicker({
    required this.accounts,
    required this.selected,
    required this.onChanged,
  });

  final List<EmbyAccount> accounts;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              '参与搜索的服务器',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          TextButton(
            onPressed: () => onChanged(
              selected.length == accounts.length
                  ? <String>{}
                  : accounts.map((account) => account.key).toSet(),
            ),
            child: Text(selected.length == accounts.length ? '全不选' : '全选'),
          ),
        ],
      ),
      const SizedBox(height: 6),
      FocusTraversalGroup(
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final account in accounts)
              FilterChip(
                label: Text(serverLabel(account, accounts)),
                selected: selected.contains(account.key),
                onSelected: (value) => onChanged(
                  value
                      ? {...selected, account.key}
                      : (selected.toSet()..remove(account.key)),
                ),
              ),
          ],
        ),
      ),
    ],
  );
}

/// The server name, plus the user when one server has several accounts.
String serverLabel(EmbyAccount account, List<EmbyAccount> accounts) {
  final shared = accounts
      .where((other) => other.serverId == account.serverId)
      .length;
  return shared > 1
      ? '${account.serverName} · ${account.userName}'
      : account.serverName;
}

/// A title found on one or more servers.
class AggregateEntry {
  AggregateEntry(this.key, this.copies);

  final String key;
  final List<({EmbyAccount account, EmbyItem item})> copies;

  EmbyItem get item => copies.first.item;
}

/// Groups copies of the same title from several servers: by TMDb, IMDb or
/// TVDb ID, else by name and year; episodes by series, season and number.
/// Titles without a year are never merged by name.
List<AggregateEntry> mergeAcrossServers(
  List<({EmbyAccount account, List<EmbyItem> items})> results,
) {
  final entries = <String, AggregateEntry>{};
  for (final result in results) {
    for (final item in result.items) {
      final key = aggregateKey(item) ?? '${result.account.key}/${item.id}';
      final entry = entries[key];
      if (entry == null) {
        entries[key] = AggregateEntry(key, [
          (account: result.account, item: item),
        ]);
      } else if (!entry.copies.any(
        (copy) => copy.account.key == result.account.key,
      )) {
        entry.copies.add((account: result.account, item: item));
      }
    }
  }
  return entries.values.toList();
}

String? aggregateKey(EmbyItem item) {
  String normalize(String value) => value.toLowerCase().replaceAll(
    RegExp(r'[\s\p{P}\p{S}]+', unicode: true),
    '',
  );
  if (item.type == 'Episode') {
    final series = item.seriesName;
    final season = item.seasonNumber;
    final episode = item.episodeNumber;
    if (series == null || season == null || episode == null) return null;
    return 'episode:${normalize(series)}:$season:$episode';
  }
  for (final provider in const ['tmdb', 'imdb', 'tvdb']) {
    final id = item.providerIds[provider];
    if (id != null && id.isNotEmpty) return '${item.type}:$provider:$id';
  }
  final year = item.productionYear;
  if (year == null) return null;
  final name = normalize(item.name);
  return name.isEmpty ? null : '${item.type}:name:$name:$year';
}

enum _ServerState { running, done, failed }

enum _AggregateSort {
  match('匹配优先'),
  name('名称'),
  year('年份'),
  added('加入时间');

  const _AggregateSort(this.label);

  final String label;
}

/// Searches several servers at once, merges the copies of each title and
/// shows how every server answered.
class _AggregateSearch extends StatefulWidget {
  const _AggregateSearch({
    super.key,
    required this.scope,
    required this.accounts,
    required this.query,
    required this.kind,
    required this.onOpen,
    required this.picker,
  });

  final BrowseScope scope;
  final List<EmbyAccount> accounts;
  final String query;
  final SearchKind kind;
  final Future<void> Function(EmbyItem item, BrowseScope scope) onOpen;
  final Widget picker;

  @override
  State<_AggregateSearch> createState() => _AggregateSearchState();
}

class _AggregateSearchState extends State<_AggregateSearch> {
  static const _timeout = Duration(seconds: 8);
  static const _concurrency = 4;
  static const _limit = 60;

  final _request = CancelToken();
  final _states = <String, _ServerState>{};
  final _counts = <String, int>{};
  final _errors = <String, Object>{};
  final _results = <String, List<EmbyItem>>{};
  _AggregateSort _sort = _AggregateSort.match;

  @override
  void initState() {
    super.initState();
    unawaited(_run(widget.accounts));
  }

  @override
  void dispose() {
    _request.cancel();
    super.dispose();
  }

  Future<void> _run(List<EmbyAccount> accounts) async {
    setState(() {
      for (final account in accounts) {
        _states[account.key] = _ServerState.running;
        _errors.remove(account.key);
      }
    });
    final queue = [...accounts];
    Future<void> worker() async {
      while (queue.isNotEmpty && mounted && !_request.isCancelled) {
        final account = queue.removeAt(0);
        await _search(account);
      }
    }

    await Future.wait([
      for (var index = 0; index < _concurrency; index++) worker(),
    ]);
  }

  Future<void> _search(EmbyAccount account) async {
    try {
      final page = await widget.scope.api
          .browse(
            account,
            EmbyQuery(
              searchTerm: widget.query,
              includeTypes: widget.kind == SearchKind.all
                  ? const ['Movie', 'Series', 'BoxSet']
                  : widget.kind.types,
              sortBy: const [],
            ),
            limit: _limit,
            cancelToken: _request,
          )
          .timeout(_timeout);
      if (!mounted) return;
      setState(() {
        _results[account.key] = page.items;
        _counts[account.key] = page.total ?? page.items.length;
        _states[account.key] = _ServerState.done;
      });
    } catch (error, stack) {
      if (!mounted || _request.isCancelled) return;
      setState(() {
        _errors[account.key] = error is TimeoutException
            ? '响应超时'
            : recordFailure(
                error,
                stack,
                operation: '跨服务器搜索',
                context: {'server': account.serverName},
              ).message;
        _states[account.key] = _ServerState.failed;
      });
    }
  }

  List<AggregateEntry> get _entries {
    final merged = mergeAcrossServers([
      for (final account in widget.accounts)
        if (_results[account.key] case final List<EmbyItem> items)
          (account: account, items: items),
    ]);
    int byName(AggregateEntry a, AggregateEntry b) =>
        a.item.name.toLowerCase().compareTo(b.item.name.toLowerCase());
    switch (_sort) {
      case _AggregateSort.match:
        // Titles on more servers first, then the servers' own ranking.
        merged.sort((a, b) => b.copies.length.compareTo(a.copies.length));
      case _AggregateSort.name:
        merged.sort(byName);
      case _AggregateSort.year:
        merged.sort(
          (a, b) => (b.item.productionYear ?? 0).compareTo(
            a.item.productionYear ?? 0,
          ),
        );
      case _AggregateSort.added:
        DateTime added(AggregateEntry entry) =>
            entry.copies
                .map((copy) => copy.item.dateCreated)
                .nonNulls
                .fold<DateTime?>(
                  null,
                  (latest, date) =>
                      latest == null || date.isAfter(latest) ? date : latest,
                ) ??
            DateTime(0);
        merged.sort((a, b) => added(b).compareTo(added(a)));
    }
    return merged;
  }

  Future<void> _openEntry(AggregateEntry entry) async {
    var copy = entry.copies.first;
    if (entry.copies.length > 1) {
      final picked = await showDialog<({EmbyAccount account, EmbyItem item})>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text('${entry.item.name} · ${entry.copies.length} 个服务器'),
          children: [
            for (final (index, option) in entry.copies.indexed)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, option),
                child: ListTile(
                  autofocus: widget.scope.television && index == 0,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(serverLabel(option.account, widget.accounts)),
                  subtitle: Text(_copyDetail(option.item)),
                ),
              ),
          ],
        ),
      );
      if (picked == null || !mounted) return;
      copy = picked;
    }
    if (copy.account.key != widget.scope.account.key && mounted) {
      showMessage(
        context,
        '在 ${serverLabel(copy.account, widget.accounts)} 打开',
      );
    }
    await widget.onOpen(copy.item, widget.scope.withAccount(copy.account));
  }

  static String _copyDetail(EmbyItem item) {
    final source = item.mediaSources.firstOrNull;
    final video = source?.video;
    final size = source?.size;
    return [
      if (item.productionYear case final int year) '$year',
      if (video?.height case final int height) '${height}p',
      if (size != null && size > 0)
        '${(size / (1 << 30)).toStringAsFixed(size >= 10 << 30 ? 0 : 1)} GB',
      if (item.mediaSources.length > 1) '${item.mediaSources.length} 个版本',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final scope = widget.scope;
    final gutter = pageGutter(context, scope.television);
    final entries = _entries;
    final running = _states.values.any(
      (state) => state == _ServerState.running,
    );
    final failed = widget.accounts
        .where((account) => _states[account.key] == _ServerState.failed)
        .toList();
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 12),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                widget.picker,
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final account in widget.accounts)
                      _ServerStatus(
                        label: serverLabel(account, widget.accounts),
                        state: _states[account.key] ?? _ServerState.running,
                        count: _counts[account.key],
                        error: _errors[account.key]?.toString(),
                      ),
                    if (failed.isNotEmpty && !running)
                      TextButton.icon(
                        onPressed: () => _run(failed),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('重试失败的服务器'),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final sort in _AggregateSort.values)
                      ChoiceChip(
                        label: Text(sort.label),
                        selected: _sort == sort,
                        onSelected: (_) => setState(() => _sort = sort),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (widget.accounts.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: PageMessage(icon: Icons.dns_outlined, title: '请至少选择一个服务器'),
          )
        else if (entries.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: running
                ? const Center(child: CircularProgressIndicator())
                : const PageMessage(
                    icon: Icons.search_off_rounded,
                    title: '所有服务器都没有找到匹配的内容',
                  ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 30),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: scope.television ? 170 : 160,
                mainAxisExtent: (scope.television ? 170 : 160) * 1.5 + 62,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              delegate: SliverChildBuilderDelegate((context, index) {
                final entry = entries[index];
                final copy = entry.copies.first;
                return Stack(
                  key: ValueKey(entry.key),
                  children: [
                    Positioned.fill(
                      child: MediaCard(
                        api: scope.api,
                        account: copy.account,
                        item: copy.item,
                        television: scope.television,
                        onTap: () => _openEntry(entry),
                      ),
                    ),
                    Positioned(
                      left: 8,
                      bottom: 70,
                      child: IgnorePointer(
                        child: MediaBadge(
                          label: entry.copies.length > 1
                              ? '${entry.copies.length} 个服务器'
                              : serverLabel(copy.account, widget.accounts),
                          strong: entry.copies.length > 1,
                        ),
                      ),
                    ),
                  ],
                );
              }, childCount: entries.length),
            ),
          ),
      ],
    );
  }
}

class _ServerStatus extends StatelessWidget {
  const _ServerStatus({
    required this.label,
    required this.state,
    this.count,
    this.error,
  });

  final String label;
  final _ServerState state;
  final int? count;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final (icon, detail, color) = switch (state) {
      _ServerState.running => (Icons.sync_rounded, '搜索中', MaokaiColors.muted),
      _ServerState.done when (count ?? 0) == 0 => (
        Icons.remove_circle_outline_rounded,
        '无结果',
        MaokaiColors.muted,
      ),
      _ServerState.done => (
        Icons.check_circle_outline_rounded,
        '$count 条',
        MaokaiColors.accent,
      ),
      _ServerState.failed => (
        Icons.error_outline_rounded,
        error ?? '失败',
        const Color(0xFFFFB4AB),
      ),
    };
    return Tooltip(
      message: '$label · $detail',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: MaokaiColors.panel,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: MaokaiColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Text(
                '$label · $detail',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
