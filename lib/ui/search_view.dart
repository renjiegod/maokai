import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'account_results.dart';
import 'library_views.dart';
import 'media_widgets.dart';
import 'navigation.dart';
import 'theme.dart';
import 'tv_controls.dart';
import 'widgets.dart';

export 'account_results.dart'
    show AggregateEntry, aggregateKey, mergeAcrossServers, serverLabel;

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

/// Search all signed-in accounts by default, with per-account history.
class SearchView extends StatefulWidget {
  const SearchView({
    super.key,
    required this.scope,
    required this.revision,
    this.remoteQuery,
  });

  final BrowseScope scope;
  final int revision;

  /// Optional external query triggered from the phone remote control.
  final ValueListenable<String?>? remoteQuery;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  final _field = TextEditingController();
  final _fieldFocus = FocusNode();
  Timer? _timer;
  String _query = '';
  SearchKind _kind = SearchKind.all;
  bool _allAccounts = true;
  bool get _everywhere => _canSearchEverywhere && _allAccounts;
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
    widget.remoteQuery?.addListener(_onRemoteQuery);
    final initial = widget.remoteQuery?.value;
    if (initial != null && initial.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFor(initial.trim());
      });
    }
  }

  @override
  void didUpdateWidget(covariant SearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.remoteQuery != widget.remoteQuery) {
      oldWidget.remoteQuery?.removeListener(_onRemoteQuery);
      widget.remoteQuery?.addListener(_onRemoteQuery);
    }
  }

  void _onRemoteQuery() {
    final term = widget.remoteQuery?.value?.trim();
    if (term != null && term.isNotEmpty && mounted) {
      _searchFor(term);
    }
  }

  @override
  void dispose() {
    widget.remoteQuery?.removeListener(_onRemoteQuery);
    _timer?.cancel();
    _field.dispose();
    _fieldFocus.dispose();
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final short = constraints.maxHeight < 440;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, short ? 8 : 22, gutter, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (short)
                    const SizedBox.shrink()
                  else
                    const Padding(
                      padding: EdgeInsets.only(bottom: 17),
                      child: PageHeading(title: '搜索'),
                    ),
                  ConstrainedBox(
                    key: const ValueKey('search-field'),
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: DpadTextField.tv(
                      enabled: _scope.television,
                      child: TextField(
                        controller: _field,
                        focusNode: _fieldFocus,
                        textInputAction: TextInputAction.search,
                        onChanged: _change,
                        onSubmitted: (value) =>
                            _submit(value, focusResults: true),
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
                  ),
                  if (constraints.maxHeight >= 180) ...[
                    SizedBox(height: short ? 6 : 12),
                    if (short)
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: _filters(),
                      )
                    else
                      _filters(),
                  ],
                ],
              ),
            ),
            Expanded(child: _query.isEmpty ? _landing(gutter) : _results()),
          ],
        );
      },
    );
  }

  Widget _filters() => FocusTraversalGroup(
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final kind in SearchKind.values)
          ChoiceChip(
            label: Text(kind.label),
            selected: _kind == kind,
            onSelected: (_) => setState(() => _kind = kind),
          ),
        if (_canSearchEverywhere)
          FilterChip(
            showCheckmark: false,
            avatar: const Icon(Icons.hub_outlined, size: 18),
            label: const Text('全部 Emby 账号'),
            selected: _everywhere,
            onSelected: (value) => setState(() {
              _allAccounts = value;
              _servers = null;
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
      final selected = _selectedServers;
      final accounts = _accounts
          .where((a) => selected.contains(a.key))
          .toList();
      return _AggregateSearch(
        key: ValueKey((
          _query,
          _kind,
          widget.revision,
          _scope.controller.connectionVersion,
          accounts.map((a) => a.key).join(','),
        )),
        scope: _scope,
        autofocus: _focusResults,
        accounts: accounts,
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
                description: '换个关键词，或者打开「全部 Emby 账号」试试。',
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
              '参与搜索的账号',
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
    required this.autofocus,
  });

  final BrowseScope scope;
  final List<EmbyAccount> accounts;
  final String query;
  final SearchKind kind;
  final Future<void> Function(EmbyItem item, BrowseScope scope) onOpen;
  final Widget picker;
  final bool autofocus;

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

  Future<EmbyPage> _fetch(EmbyAccount account) async {
    final api = widget.scope.api;
    if (widget.kind == SearchKind.people) {
      return EmbyPage(
        await api.people(
          account,
          searchTerm: widget.query,
          limit: _limit,
          cancelToken: _request,
        ),
      );
    }
    return api.browse(
      account,
      EmbyQuery(
        searchTerm: widget.query,
        includeTypes: widget.kind == SearchKind.all
            ? const ['Movie', 'Series', 'BoxSet', 'Episode']
            : widget.kind.types,
        sortBy: const [],
      ),
      limit: _limit,
      cancelToken: _request,
    );
  }

  Future<void> _search(EmbyAccount account) async {
    try {
      final page = await _fetch(account).timeout(_timeout);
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
    final compact = !scope.television && MediaQuery.sizeOf(context).width < 600;
    final controls = Column(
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
                label: serverLabel(account, scope.controller.accounts),
                state: _states[account.key] ?? _ServerState.running,
                count: _counts[account.key],
                error: _errors[account.key]?.toString(),
              ),
            if (!compact && failed.isNotEmpty && !running)
              TextButton.icon(
                onPressed: () => _run(failed),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重试失败的账号'),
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
    );
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 12),
          sliver: SliverToBoxAdapter(
            child: compact
                ? Column(
                    children: [
                      ExpansionTile(
                        key: PageStorageKey(('search-options', widget.query)),
                        tilePadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(
                          '已选 ${widget.accounts.length} 个账号 · ${_sort.label}',
                        ),
                        leading: const Icon(Icons.tune_rounded, size: 20),
                        initiallyExpanded: widget.accounts.isEmpty,
                        children: [controls],
                      ),
                      if (running) const LinearProgressIndicator(),
                      if (failed.isNotEmpty && !running)
                        TextButton.icon(
                          onPressed: () => _run(failed),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: Text('${failed.length} 个账号搜索失败，重试'),
                        ),
                    ],
                  )
                : controls,
          ),
        ),
        if (widget.accounts.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: PageMessage(icon: Icons.dns_outlined, title: '请至少选择一个账号'),
          )
        else if (entries.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: running
                ? const Center(child: CircularProgressIndicator())
                : const PageMessage(
                    icon: Icons.search_off_rounded,
                    title: '所选账号里没有找到匹配的内容',
                  ),
          )
        else
          AccountResultGrid(
            scope: scope,
            entries: entries,
            onOpen: widget.onOpen,
            autofocus: widget.autofocus,
            people: widget.kind == SearchKind.people,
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
