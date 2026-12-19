import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'detail_widgets.dart';
import 'favorite_button.dart';
import 'library_views.dart';
import 'navigation.dart';
import 'theme.dart';
import 'tv_controls.dart';
import 'widgets.dart';

/// An actor's or director's biography and filmography on this server.
class PersonPage extends StatefulWidget {
  const PersonPage({super.key, required this.scope, required this.person});

  final BrowseScope scope;

  /// A Person item; its details load when the page opens.
  final EmbyItem person;

  @override
  State<PersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends State<PersonPage> {
  static const _types = [
    (label: '全部', types: ['Movie', 'Series']),
    (label: '电影', types: ['Movie']),
    (label: '剧集', types: ['Series']),
  ];
  static const _sorts = [
    (label: '年份', fields: ['ProductionYear', 'PremiereDate', 'SortName']),
    (label: '名称', fields: ['SortName']),
    (label: '评分', fields: ['CommunityRating', 'SortName']),
  ];

  late Future<EmbyItem> _details;
  final _request = CancelToken();
  final _filter = TextEditingController();
  Timer? _debounce;
  String _term = '';
  int _type = 0;
  int _sort = 0;
  bool _descending = true;
  int _revision = 0;
  int? _total;

  BrowseScope get _scope => widget.scope;

  EmbyQuery get _query => EmbyQuery(
    personIds: [widget.person.id],
    includeTypes: _types[_type].types,
    sortBy: _sorts[_sort].fields,
    descending: _descending,
    searchTerm: _term.isEmpty ? null : _term,
  );

  @override
  void initState() {
    super.initState();
    _details = _scope.api
        .detail(_scope.account, widget.person.id, cancelToken: _request)
        .catchError((Object _) => widget.person);
  }

  @override
  void dispose() {
    _request.cancel();
    _debounce?.cancel();
    _filter.dispose();
    super.dispose();
  }

  void _update(VoidCallback change) => setState(() {
    change();
    _total = null;
    _revision++;
  });

  void _changeFilter(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _applyFilter(value);
    });
    setState(() {});
  }

  void _applyFilter(String value) {
    _debounce?.cancel();
    final term = value.trim();
    if (term != _term) _update(() => _term = term);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.person.name),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: FutureBuilder<EmbyItem>(
            future: _details,
            builder: (_, snapshot) => FavoriteButton(
              scope: _scope,
              item: snapshot.data ?? widget.person,
            ),
          ),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: CatalogView(
        api: _scope.api,
        account: _scope.account,
        television: _scope.television,
        revision: _revision,
        autofocus: _scope.television,
        emptyTitle: _term.isEmpty ? '这个服务器上没有 TA 的作品' : '没有匹配的作品',
        header: _header(context),
        onTotal: (total) {
          if (mounted && total != _total) setState(() => _total = total);
        },
        load: (offset, cancelToken) => _scope.api.browse(
          _scope.account,
          _query,
          startIndex: offset,
          cancelToken: cancelToken,
        ),
        onOpen: (item) => openItem(context, _scope, item),
      ),
    ),
  );

  Widget _header(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      FutureBuilder<EmbyItem>(
        future: _details,
        builder: (context, snapshot) =>
            _biography(context, snapshot.data ?? widget.person),
      ),
      const SizedBox(height: 22),
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text('作品', style: Theme.of(context).textTheme.titleLarge),
          if (_total case final int total) ...[
            const SizedBox(width: 8),
            Text('$total 部', style: const TextStyle(color: MaokaiColors.muted)),
          ],
        ],
      ),
      const SizedBox(height: 10),
      FocusTraversalGroup(
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final (index, type) in _types.indexed)
              ChoiceChip(
                label: Text(type.label),
                selected: index == _type,
                onSelected: (_) {
                  if (index != _type) _update(() => _type = index);
                },
              ),
            const SizedBox(
              height: 24,
              child: VerticalDivider(width: 14, color: MaokaiColors.border),
            ),
            for (final (index, sort) in _sorts.indexed)
              ChoiceChip(
                label: Text(sort.label),
                selected: index == _sort,
                onSelected: (_) {
                  if (index != _sort) _update(() => _sort = index);
                },
              ),
            IconButton(
              tooltip: _descending ? '降序，点按改为升序' : '升序，点按改为降序',
              onPressed: () => _update(() => _descending = !_descending),
              icon: Icon(
                _descending
                    ? Icons.arrow_downward_rounded
                    : Icons.arrow_upward_rounded,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: DpadTextField.tv(
          enabled: _scope.television,
          child: TextField(
            controller: _filter,
            textInputAction: TextInputAction.search,
            onChanged: _changeFilter,
            onSubmitted: _applyFilter,
            decoration: InputDecoration(
              labelText: '在作品中筛选',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _filter.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清空筛选',
                      onPressed: () {
                        _filter.clear();
                        _applyFilter('');
                      },
                      icon: const Icon(Icons.close_rounded),
                    ),
            ),
          ),
        ),
      ),
    ],
  );

  Widget _biography(BuildContext context, EmbyItem person) {
    final television = _scope.television;
    final birth = person.premiereDate;
    final death = person.endDate;
    final place = person.productionLocations.firstOrNull;
    final facts = [
      if (birth != null) '出生于 ${dateLabel(birth)}',
      if (place != null && place.isNotEmpty) place,
      if (death != null) '逝世于 ${dateLabel(death)}',
    ];
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide = bounds.maxWidth >= 560;
        final portrait = SizedBox(
          width: wide ? 150 : 108,
          child: AspectRatio(
            aspectRatio: 2 / 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: EmbyArtwork(
                api: _scope.api,
                account: _scope.account,
                item: person,
                width: 420,
                alignment: Alignment.topCenter,
                placeholder: const ColoredBox(
                  color: MaokaiColors.raised,
                  child: Center(
                    child: Icon(
                      Icons.person_outline_rounded,
                      color: MaokaiColors.muted,
                      size: 38,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            portrait,
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    person.name,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  if (facts.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      facts.join(' · '),
                      style: const TextStyle(color: MaokaiColors.muted),
                    ),
                  ],
                  if (person.overview?.isNotEmpty == true) ...[
                    const SizedBox(height: 10),
                    ExpandableText(
                      person.overview!,
                      television: television,
                      maxLines: wide ? 5 : 4,
                      style: TextStyle(
                        height: 1.6,
                        fontSize: television ? 15 : 14,
                        color: MaokaiColors.muted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
