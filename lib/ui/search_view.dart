import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'library_views.dart';
import 'widgets.dart';

class SearchView extends StatefulWidget {
  const SearchView({
    super.key,
    required this.api,
    required this.account,
    required this.television,
    required this.revision,
    required this.onMedia,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final int revision;
  final MediaSelection onMedia;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  final _field = TextEditingController();
  Timer? _timer;
  String _query = '';
  bool _focusResults = false;

  @override
  void dispose() {
    _timer?.cancel();
    _field.dispose();
    super.dispose();
  }

  void _change(String value) {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _submit(value);
    });
    setState(() {});
  }

  void _submit(String value, {bool focusResults = false}) {
    _timer?.cancel();
    final query = value.trim();
    final focus = widget.television && focusResults && query.isNotEmpty;
    if (_query != query || _focusResults != focus) {
      setState(() {
        _query = query;
        _focusResults = focus;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, widget.television);
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 13),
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
                    labelText: '电影或剧集名称',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _field.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空搜索',
                            onPressed: () {
                              _field.clear();
                              _submit('');
                              setState(() {});
                            },
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _query.isEmpty
              ? const SizedBox.shrink()
              : CatalogView(
                  key: ValueKey(_query),
                  api: widget.api,
                  account: widget.account,
                  television: widget.television,
                  autofocus: _focusResults,
                  revision: widget.revision,
                  emptyTitle: '没有找到匹配的影片',
                  load: (offset, cancelToken) => widget.api.browse(
                    widget.account,
                    EmbyQuery(searchTerm: _query, sortBy: const []),
                    startIndex: offset,
                    cancelToken: cancelToken,
                  ),
                  onOpen: widget.onMedia,
                ),
        ),
      ],
    );
  }
}
