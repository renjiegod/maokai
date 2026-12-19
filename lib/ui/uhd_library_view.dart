import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../emby/uhd_account.dart';
import '../emby/uhd_library.dart';
import 'library_views.dart';
import 'navigation.dart';
import 'theme.dart';
import 'uhd_account_view.dart';
import 'widgets.dart';

class UhdLibraryPage extends StatefulWidget {
  const UhdLibraryPage({
    super.key,
    required this.scope,
    required this.calendar,
  });
  final BrowseScope scope;
  final bool calendar;

  @override
  State<UhdLibraryPage> createState() => _UhdLibraryPageState();
}

class _UhdLibraryPageState extends State<UhdLibraryPage> {
  late Future<List<UhdTitle>> _result;
  bool _movies = true;
  bool _anime = false;
  int _day = DateTime.now().weekday;
  bool _opening = false;
  final _images = <String, Future<Uint8List?>>{};

  BrowseScope get scope => widget.scope;
  static const days = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

  @override
  void initState() {
    super.initState();
    _result = _load();
  }

  Future<List<UhdTitle>> _load() async {
    final account = scope.account;
    final api = scope.api;
    final day = widget.calendar ? _day : null;
    final anime = _anime;
    final movies = _movies;
    final token = await scope.controller.store.uhdToken(account);
    if (token == null) {
      throw const UhdFailure('请先用 UHDNow 登录码授权，再查看片单。', expired: true);
    }
    return api.uhd.library(
      account.route,
      token,
      anime: anime,
      movies: movies,
      weekday: day,
    );
  }

  void _refresh() => setState(() {
    _images.clear();
    _result = _load();
  });

  Future<void> _link() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => UhdAccountPage(
          account: scope.account,
          client: scope.api.uhd,
          store: scope.controller.store,
          television: scope.television,
        ),
      ),
    );
    if (mounted) _refresh();
  }

  Future<void> _open(UhdTitle title) async {
    if (_opening) return;
    final requested = _result;
    setState(() => _opening = true);
    try {
      final results = await scope.api.items(
        scope.account,
        searchTerm: title.title,
        includeTypes: [title.type],
      );
      if (!mounted ||
          requested != _result ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final match = title.match(results);
      if (match != null) {
        await openItem(context, scope, match);
      } else {
        final term = results.isEmpty
            ? title.original ?? title.title
            : title.title;
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => ItemBrowserPage(
              scope: scope,
              title: '搜索 · $term',
              query: EmbyQuery(searchTerm: term, includeTypes: [title.type]),
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) showMessage(context, '无法在当前媒体库查找片名，请稍后重试。');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Widget _filters() {
    Widget chip(
      String label,
      bool selected,
      VoidCallback choose, {
      bool first = false,
    }) => ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      autofocus: first && scope.television,
      onSelected: (_) {
        if (!selected) {
          choose();
          _refresh();
        }
      },
    );
    final today = DateTime.now().weekday;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            chip('影视', !_anime, () => _anime = false, first: true),
            chip('动漫', _anime, () => _anime = true),
            const SizedBox(width: 8),
            if (widget.calendar)
              Text(
                '今天是${days[today - 1]}',
                style: const TextStyle(color: MaokaiColors.muted),
              )
            else ...[
              chip('电影', _movies, () => _movies = true),
              chip('剧集', !_movies, () => _movies = false),
            ],
          ],
        ),
        if (widget.calendar) ...[
          const SizedBox(height: 10),
          DecoratedBox(
            decoration: BoxDecoration(
              color: MaokaiColors.panel,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                for (final (index, day) in days.indexed)
                  Expanded(
                    child: Semantics(
                      selected: _day == index + 1,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          padding: EdgeInsets.zero,
                          foregroundColor: _day == index + 1
                              ? MaokaiColors.ink
                              : today == index + 1
                              ? MaokaiColors.accent
                              : MaokaiColors.foreground,
                          backgroundColor: _day == index + 1
                              ? MaokaiColors.accent
                              : null,
                        ),
                        onPressed: () {
                          if (_day == index + 1) return;
                          _day = index + 1;
                          _refresh();
                        },
                        child: FittedBox(child: Text(day)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _artwork(UhdTitle title, int index) {
    final fallback = Center(
      child: widget.calendar
          ? Icon(
              title.estimated
                  ? Icons.schedule_rounded
                  : Icons.calendar_today_rounded,
              color: MaokaiColors.accent,
            )
          : Text(
              '${index + 1}'.padLeft(2, '0'),
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: index < 3 ? MaokaiColors.gold : MaokaiColors.muted,
                fontWeight: FontWeight.bold,
              ),
            ),
    );
    final url = title.poster;
    if (url == null) return fallback;
    return FutureBuilder<Uint8List?>(
      future: _images.putIfAbsent(url, () {
        if (_images.length >= 12) _images.remove(_images.keys.first);
        return scope.api.uhd.poster(scope.account.route, url);
      }),
      builder: (context, image) {
        if (image.connectionState != ConnectionState.done || !image.hasData) {
          return fallback;
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(
                image.data!,
                fit: BoxFit.cover,
                cacheWidth: 100,
                errorBuilder: (_, _, _) => fallback,
              ),
              if (!widget.calendar)
                Align(
                  alignment: Alignment.topLeft,
                  child: ColoredBox(
                    color: Colors.black87,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '${index + 1}',
                        style: TextStyle(
                          color: index < 3
                              ? MaokaiColors.gold
                              : MaokaiColors.foreground,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _results(
    BuildContext context,
    AsyncSnapshot<List<UhdTitle>> snapshot,
  ) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const Center(child: CircularProgressIndicator());
    }
    if (snapshot.hasError) {
      final error = snapshot.error;
      final link = error is UhdFailure && error.expired;
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error is UhdFailure ? error.message : '暂时无法读取 UHDNow 片单。'),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: link ? _link : _refresh,
                child: Text(link ? '前往授权' : '重试'),
              ),
            ],
          ),
        ),
      );
    }
    final titles = snapshot.requireData;
    if (titles.isEmpty) {
      return Center(child: Text(widget.calendar ? '这一天暂无更新安排' : '暂无上榜影片'));
    }
    return ListView.separated(
      key: ValueKey(_result),
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: titles.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final title = titles[index];
        final score = title.score;
        final date = title.airDate?.split('T').first;
        final details = [
          if (widget.calendar && date != null)
            '${title.estimated ? "预计" : "排期"} $date',
          if ((!widget.calendar || date == null) &&
              title.year != null &&
              title.year! > 0)
            '${title.year}',
          ...title.genres.take(
            widget.calendar && MediaQuery.sizeOf(context).width < 520 ? 1 : 3,
          ),
        ];
        return ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 5,
          ),
          leading: SizedBox(
            width: 40,
            height: 56,
            child: _artwork(title, index),
          ),
          title: Text(
            title.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: details.isEmpty
              ? null
              : Text(
                  details.join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: score != null && score > 0 && score <= 100
              ? Text(
                  '★ ${(score / 10).toStringAsFixed(1)}',
                  style: const TextStyle(color: MaokaiColors.gold),
                )
              : const Icon(Icons.chevron_right_rounded),
          onTap: () => _open(title),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.calendar ? '追剧日历' : 'UHD 热榜'),
      actions: [
        IconButton(
          tooltip: '刷新',
          onPressed: _refresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: pageGutter(context, scope.television),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _filters(),
                const SizedBox(height: 10),
                SizedBox(
                  height: 2,
                  child: _opening ? const LinearProgressIndicator() : null,
                ),
                Expanded(
                  child: FutureBuilder<List<UhdTitle>>(
                    future: _result,
                    builder: _results,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
