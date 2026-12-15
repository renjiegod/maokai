import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'media_widgets.dart';
import 'navigation.dart';
import 'widgets.dart';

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

  String get sourceCount {
    final servers = copies.map((copy) => copy.account.serverId).toSet();
    return servers.length == copies.length
        ? '${copies.length} 个服务器'
        : '${copies.length} 个账号';
  }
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
    final id = item.providerIds[provider]?.trim().toLowerCase();
    if (id != null && id.isNotEmpty && id != '0') {
      return '${item.type}:$provider:$id';
    }
  }
  if (item.type == 'Person') return null;
  final year = item.productionYear;
  if (year == null) return null;
  final name = normalize(item.name);
  return name.isEmpty ? null : '${item.type}:name:$name:$year';
}

Future<void> openAccountResult(
  BuildContext context,
  BrowseScope scope,
  AggregateEntry entry,
  Future<void> Function(EmbyItem, BrowseScope) onOpen,
) async {
  final accounts = scope.controller.accounts;
  var copy = entry.copies.first;
  if (entry.copies.length > 1) {
    final picked = await showDialog<({EmbyAccount account, EmbyItem item})>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('${entry.item.name} · ${entry.sourceCount}'),
        children: [
          for (final (index, option) in entry.copies.indexed)
            DialogOption(
              autofocus: scope.television && index == 0,
              onPressed: () => Navigator.pop(context, option),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.dns_outlined),
                title: Text(serverLabel(option.account, accounts)),
                subtitle: Text(_copyDetail(option.item)),
              ),
            ),
        ],
      ),
    );
    if (picked == null || !context.mounted) return;
    copy = picked;
  }
  if (copy.account.key != scope.account.key && context.mounted) {
    showMessage(context, '在 ${serverLabel(copy.account, accounts)} 打开');
  }
  await onOpen(copy.item, scope.withAccount(copy.account));
}

String _copyDetail(EmbyItem item) {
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

/// Keep the originating account on the artwork, detail page and player.
class AccountResultGrid extends StatelessWidget {
  const AccountResultGrid({
    super.key,
    required this.scope,
    required this.entries,
    required this.onOpen,
    this.autofocus = false,
    this.people = false,
  });

  final BrowseScope scope;
  final List<AggregateEntry> entries;
  final Future<void> Function(EmbyItem, BrowseScope) onOpen;
  final bool autofocus;
  final bool people;

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, scope.television);
    final width = scope.television ? 170.0 : 160.0;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 30),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: width,
          mainAxisExtent: people
              ? width + 64
              : mediaCardExtent(context, width, television: scope.television),
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
        ),
        delegate: SliverChildBuilderDelegate((context, index) {
          final entry = entries[index];
          final copy = entry.copies.first;
          final label = entry.copies.length > 1
              ? entry.sourceCount
              : serverLabel(copy.account, scope.controller.accounts);
          void open() => openAccountResult(context, scope, entry, onOpen);
          if (people) {
            return PersonCard(
              key: ValueKey(entry.key),
              api: scope.api,
              account: copy.account,
              person: copy.item,
              role: label,
              television: scope.television,
              autofocus: index == 0 && autofocus,
              onTap: open,
            );
          }
          return MediaCard(
            key: ValueKey(entry.key),
            api: scope.api,
            account: copy.account,
            item: copy.item,
            television: scope.television,
            autofocus: index == 0 && autofocus,
            sourceLabel: label,
            onTap: open,
          );
        }, childCount: entries.length),
      ),
    );
  }
}
