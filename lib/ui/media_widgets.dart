import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'theme.dart';
import 'widgets.dart';

typedef ItemAction = void Function(EmbyItem item);

/// The first artwork type in [preferred] that [item] or its series has.
String artworkType(
  EmbyItem item, [
  List<String> preferred = const ['Thumb', 'Backdrop', 'Primary'],
]) =>
    preferred.where((type) => EmbyApi.hasImage(item, type)).firstOrNull ??
    preferred.last;

/// Title row above a horizontal shelf, with an optional 查看全部 action.
class ShelfHeader extends StatelessWidget {
  const ShelfHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.onMore,
    this.television = false,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onMore;
  final bool television;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            if (subtitle != null)
              Text(
                subtitle!,
                style: const TextStyle(color: MaokaiColors.muted, fontSize: 12),
              ),
          ],
        ),
      ),
      ?trailing,
      if (onMore != null)
        TextButton(
          onPressed: onMore,
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('查看全部'),
              SizedBox(width: 2),
              Icon(Icons.chevron_right_rounded, size: 18),
            ],
          ),
        ),
    ],
  );
}

/// A titled horizontal row of posters, or of 16:9 cards when [landscape].
class PosterShelf extends StatelessWidget {
  const PosterShelf({
    super.key,
    required this.title,
    required this.items,
    required this.api,
    required this.account,
    required this.television,
    required this.onOpen,
    this.subtitle,
    this.onMore,
    this.landscape = false,
    this.onMenu,
    this.trailing,
    this.captionOf,
    this.autofocus = false,
  });

  final String title;
  final String? subtitle;
  final List<EmbyItem> items;
  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final ItemAction onOpen;
  final VoidCallback? onMore;
  final bool landscape;

  /// Secondary actions for one card, e.g. removing it from the row.
  final ItemAction? onMenu;

  /// Extra header action, such as 换一批.
  final Widget? trailing;

  /// Replaces the second line of landscape cards, e.g. with time left.
  final String? Function(EmbyItem item)? captionOf;

  /// Focuses the first card, e.g. when TV search results arrive.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final width = landscape
        ? (television ? 268.0 : 236.0)
        : (television ? 148.0 : 136.0);
    final height = landscape ? width * 9 / 16 + 60 : width * 1.5 + 61;
    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShelfHeader(
            title: title,
            subtitle: subtitle,
            onMore: onMore,
            television: television,
            trailing: trailing,
          ),
          const SizedBox(height: 9),
          SizedBox(
            height: height,
            child: ListView.separated(
              key: PageStorageKey('shelf-$title'),
              scrollDirection: Axis.horizontal,
              scrollCacheExtent: const ScrollCacheExtent.pixels(450),
              itemCount: items.length,
              findItemIndexCallback: (key) {
                if (key is! ValueKey<String>) return null;
                final index = items.indexWhere((item) => item.id == key.value);
                return index < 0 ? null : index;
              },
              separatorBuilder: (_, _) => const SizedBox(width: 9),
              itemBuilder: (context, index) {
                final item = items[index];
                return SizedBox(
                  key: ValueKey(item.id),
                  width: width,
                  child: landscape
                      ? LandscapeCard(
                          api: api,
                          account: account,
                          item: item,
                          television: television,
                          autofocus: autofocus && index == 0,
                          caption: captionOf?.call(item),
                          onTap: () => onOpen(item),
                          onMenu: onMenu == null ? null : () => onMenu!(item),
                        )
                      : MediaCard(
                          api: api,
                          account: account,
                          item: item,
                          television: television,
                          autofocus: autofocus && index == 0,
                          onTap: () => onOpen(item),
                          onMenu: onMenu == null ? null : () => onMenu!(item),
                        ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// A 16:9 card with progress, for continue watching, next up and episodes.
class LandscapeCard extends StatelessWidget {
  const LandscapeCard({
    super.key,
    required this.api,
    required this.account,
    required this.item,
    required this.television,
    required this.onTap,
    this.autofocus = false,
    this.title,
    this.caption,
    this.onMenu,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final bool television;
  final VoidCallback onTap;
  final bool autofocus;
  final VoidCallback? onMenu;

  /// Overrides the item name, e.g. with the series name for an episode.
  final String? title;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final runtime = item.runtimeTicks ?? 0;
    final progress = runtime > 0
        ? (item.userData.positionTicks / runtime).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final episode = item.type == 'Episode';
    final heading =
        title ?? (episode ? item.seriesName ?? item.name : item.name);
    final detail =
        caption ??
        (episode ? episodeLabel(item, withName: true) : mediaCaption(item));
    return FocusCard(
      label: heading,
      television: television,
      autofocus: autofocus,
      onTap: onTap,
      onMenu: onMenu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                EmbyArtwork(
                  api: api,
                  account: account,
                  item: item,
                  type: episode && item.primaryImageTag != null
                      ? 'Primary'
                      : artworkType(item),
                  width: 520,
                ),
                if (item.hasChineseSubtitles)
                  const Positioned(
                    top: 8,
                    left: 8,
                    child: MediaBadge(label: '中字', semanticLabel: '有中文字幕'),
                  ),
                if (progress > 0 && progress < 1 && !item.userData.played)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: progress,
                      color: MaokaiColors.accent,
                      backgroundColor: MaokaiColors.canvas.withValues(
                        alpha: 0.7,
                      ),
                      minHeight: 4,
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(7, 8, 7, 1),
            child: Text(
              heading,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: television ? 16 : 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (detail.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(7, 0, 7, 6),
              child: Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: television ? 13 : 12,
                  color: MaokaiColors.muted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// S1E3 · Name, or 第 3 集 when the season is unknown.
String episodeLabel(EmbyItem item, {bool withName = false}) {
  final season = item.seasonNumber;
  final episode = item.episodeNumber;
  final number = switch ((season, episode)) {
    (final int s, final int e) => 'S${s}E$e',
    (null, final int e) => '第 $e 集',
    _ => '',
  };
  if (!withName) return number;
  return [if (number.isNotEmpty) number, item.name].join(' · ');
}

/// A cast or crew portrait with name and role.
class PersonCard extends StatelessWidget {
  const PersonCard({
    super.key,
    required this.api,
    required this.account,
    required this.person,
    required this.television,
    required this.onTap,
    this.role,
    this.autofocus = false,
  });

  final EmbyApi api;
  final EmbyAccount account;

  /// A Person item, e.g. from [EmbyPerson.asItem] or a people search.
  final EmbyItem person;
  final String? role;
  final bool television;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => FocusCard(
    label: person.name,
    television: television,
    autofocus: autofocus,
    onTap: onTap,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: 1,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: ClipOval(
              child: EmbyArtwork(
                api: api,
                account: account,
                item: person,
                width: 240,
                alignment: Alignment.topCenter,
                placeholder: const ColoredBox(
                  color: MaokaiColors.raised,
                  child: Center(
                    child: Icon(
                      Icons.person_outline_rounded,
                      color: MaokaiColors.muted,
                      size: 30,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 3, 4, 0),
          child: Text(
            person.name,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: television ? 15 : 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (role?.isNotEmpty == true)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 1, 4, 5),
            child: Text(
              role!,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: television ? 12 : 11,
                color: MaokaiColors.muted,
              ),
            ),
          ),
      ],
    ),
  );
}

/// A titled horizontal row of [PersonCard]s.
class PersonShelf extends StatelessWidget {
  const PersonShelf({
    super.key,
    required this.title,
    required this.people,
    required this.api,
    required this.account,
    required this.television,
    required this.onOpen,
    this.onMore,
  });

  final String title;
  final List<({EmbyItem person, String? role})> people;
  final EmbyApi api;
  final EmbyAccount account;
  final bool television;
  final ItemAction onOpen;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final width = television ? 128.0 : 108.0;
    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShelfHeader(title: title, onMore: onMore, television: television),
          const SizedBox(height: 9),
          SizedBox(
            height: width + 50,
            child: ListView.separated(
              key: PageStorageKey('people-$title'),
              scrollDirection: Axis.horizontal,
              itemCount: people.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final entry = people[index];
                return SizedBox(
                  key: ValueKey(entry.person.id),
                  width: width,
                  child: PersonCard(
                    api: api,
                    account: account,
                    person: entry.person,
                    role: entry.role,
                    television: television,
                    onTap: () => onOpen(entry.person),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Merges a person's several credits on one item into a single entry, so a
/// director who also wrote the film appears once as 导演 / 编剧.
List<({EmbyItem person, String? role})> mergeCredits(List<EmbyPerson> people) {
  final order = <String>[];
  final roles = <String, List<String>>{};
  final byId = <String, EmbyPerson>{};
  for (final person in people) {
    if (!byId.containsKey(person.id)) {
      order.add(person.id);
      byId[person.id] = person;
      roles[person.id] = [];
    }
    final role = creditLabel(person);
    if (role != null && !roles[person.id]!.contains(role)) {
      roles[person.id]!.add(role);
    }
  }
  return [
    for (final id in order)
      (
        person: byId[id]!.asItem,
        role: roles[id]!.isEmpty ? null : roles[id]!.join(' / '),
      ),
  ];
}

/// The character for actors, otherwise the job in Chinese.
String? creditLabel(EmbyPerson person) {
  final role = person.role?.trim();
  return switch (person.type) {
    'Actor' || 'GuestStar' => role?.isNotEmpty == true ? role : null,
    'Director' => '导演',
    'Writer' => '编剧',
    'Producer' => '制片',
    'Composer' => '作曲',
    _ => role?.isNotEmpty == true ? role : null,
  };
}
