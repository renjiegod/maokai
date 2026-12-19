import 'dart:async';

import 'package:flutter/services.dart';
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
    this.count,
    this.subtitle,
    this.onMore,
    this.television = false,
    this.trailing,
  });

  final String title;
  final int? count;
  final String? subtitle;
  final VoidCallback? onMore;
  final bool television;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final actions = <Widget>[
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
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (television) ...[
                    Container(
                      width: 3.5,
                      height: 18,
                      margin: const EdgeInsets.only(right: 10),
                      decoration: BoxDecoration(
                        color: MaokaiColors.accent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontSize: television ? 21 : null,
                      ),
                    ),
                  ),
                  if (count != null) ...[
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: MaokaiColors.raised.withValues(alpha: 0.8),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        '$count 项',
                        style: const TextStyle(
                          color: MaokaiColors.muted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (subtitle != null)
                Text(
                  subtitle!,
                  style: const TextStyle(
                    color: MaokaiColors.muted,
                    fontSize: 12,
                  ),
                ),
            ],
          ),
        ),
        if (actions.isNotEmpty)
          television
              ? ControlRow(
                  leftTarget: TvRailScope.maybeOf(context)?.activeNavFocus,
                  child: Row(mainAxisSize: MainAxisSize.min, children: actions),
                )
              : Row(mainAxisSize: MainAxisSize.min, children: actions),
      ],
    );
  }
}

/// A titled horizontal row of posters, or of 16:9 cards when [landscape].
class PosterShelf extends StatefulWidget {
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
    this.onPlay,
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

  /// Quick play shortcut when pressing Play/Pause on a focused TV card.
  final ItemAction? onPlay;

  /// Extra header action, such as 换一批.
  final Widget? trailing;

  /// Replaces the second line of landscape cards, e.g. with time left.
  final String? Function(EmbyItem item)? captionOf;

  /// Focuses the first card, e.g. when TV search results arrive.
  final bool autofocus;

  @override
  State<PosterShelf> createState() => _PosterShelfState();
}

class _PosterShelfState extends State<PosterShelf> {
  final _scroll = ScrollController();
  bool _hovered = false;
  bool _canLeft = false;
  bool _canRight = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_updateArrows);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateArrows());
  }

  @override
  void didUpdateWidget(covariant PosterShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _updateArrows());
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_updateArrows);
    _scroll.dispose();
    super.dispose();
  }

  void _updateArrows() {
    if (!mounted || widget.television || !_scroll.hasClients) return;
    final position = _scroll.position;
    final canLeft = position.pixels > 4;
    final canRight = position.maxScrollExtent - position.pixels > 4;
    if (canLeft != _canLeft || canRight != _canRight) {
      setState(() {
        _canLeft = canLeft;
        _canRight = canRight;
      });
    }
  }

  void _scrollBy(int direction) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final delta = (position.viewportDimension * 0.72).clamp(240.0, 900.0);
    final target = (position.pixels + direction * delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    unawaited(
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  double _shelfHeight(BuildContext context, double cardWidth) {
    final scale = MediaQuery.textScalerOf(context);
    if (widget.landscape) {
      final titleSize = widget.television ? 16.0 : 14.0;
      final captionSize = widget.television ? 13.0 : 12.0;
      final art = (cardWidth - 4) * 9 / 16 + 4;
      return art +
          8 +
          scale.scale(titleSize) * 1.45 +
          1 +
          scale.scale(captionSize) * 1.45 +
          14;
    }
    return mediaCardExtent(context, cardWidth, television: widget.television) +
        8;
  }

  @override
  Widget build(BuildContext context) {
    final television = widget.television;
    final screen = MediaQuery.sizeOf(context).width;
    final desktop = !television && screen >= 900;
    final width = widget.landscape
        ? (television
              ? 276.0
              : desktop
              ? (screen * .222).clamp(244.0, 360.0)
              : 244.0)
        : (television
              ? 152.0
              : desktop
              ? (screen * .139).clamp(138.0, 212.0)
              : 138.0);
    final height = _shelfHeight(context, width);
    final artHeight = widget.landscape ? width * 9 / 16 : width * 1.5;
    final rail = television ? TvRailScope.maybeOf(context) : null;
    Widget list = SizedBox(
      height: height,
      child: ListView.separated(
        key: PageStorageKey('shelf-${widget.title}'),
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsets.symmetric(vertical: 4),
        scrollCacheExtent: ScrollCacheExtent.pixels(television ? 260 : 450),
        itemCount: widget.items.length,
        findItemIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = widget.items.indexWhere((item) => item.id == key.value);
          return index < 0 ? null : index;
        },
        separatorBuilder: (_, _) => SizedBox(
          width: desktop
              ? 16
              : television
              ? 12
              : 10,
        ),
        itemBuilder: (context, index) {
          final item = widget.items[index];
          Widget card = SizedBox(
            key: ValueKey(item.id),
            width: width,
            child: widget.landscape
                ? LandscapeCard(
                    api: widget.api,
                    account: widget.account,
                    item: item,
                    television: television,
                    autofocus: widget.autofocus && index == 0,
                    caption: widget.captionOf?.call(item),
                    onTap: () => widget.onOpen(item),
                    onMenu: widget.onMenu == null
                        ? null
                        : () => widget.onMenu!(item),
                    onPlay: widget.onPlay != null && item.isPlayable
                        ? () => widget.onPlay!(item)
                        : null,
                  )
                : MediaCard(
                    api: widget.api,
                    account: widget.account,
                    item: item,
                    television: television,
                    autofocus: widget.autofocus && index == 0,
                    onTap: () => widget.onOpen(item),
                    onMenu: widget.onMenu == null
                        ? null
                        : () => widget.onMenu!(item),
                    onPlay: widget.onPlay != null && item.isPlayable
                        ? () => widget.onPlay!(item)
                        : null,
                  ),
          );
          if (television && (index == 0 || index == widget.items.length - 1)) {
            final isFirst = index == 0;
            final isLast = index == widget.items.length - 1;
            card = Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) {
                if (event is KeyUpEvent) return KeyEventResult.ignored;
                if (isFirst &&
                    event.logicalKey == LogicalKeyboardKey.arrowLeft &&
                    rail != null) {
                  rail.focusActiveNav();
                  return KeyEventResult.handled;
                }
                if (isLast &&
                    event.logicalKey == LogicalKeyboardKey.arrowRight) {
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: card,
            );
          }
          return card;
        },
      ),
    );
    if (!television) {
      list = MouseRegion(
        onEnter: (_) {
          _updateArrows();
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            list,
            if (_canLeft)
              Positioned(
                left: 6,
                top: (artHeight - 38) / 2 + 4,
                child: AnimatedOpacity(
                  opacity: _hovered ? 1 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: IgnorePointer(
                    ignoring: !_hovered,
                    child: _ShelfScrollButton(
                      icon: Icons.chevron_left_rounded,
                      tooltip: '向左滚动',
                      onPressed: () => _scrollBy(-1),
                    ),
                  ),
                ),
              ),
            if (_canRight)
              Positioned(
                right: 6,
                top: (artHeight - 38) / 2 + 4,
                child: AnimatedOpacity(
                  opacity: _hovered ? 1 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: IgnorePointer(
                    ignoring: !_hovered,
                    child: _ShelfScrollButton(
                      icon: Icons.chevron_right_rounded,
                      tooltip: '向右滚动',
                      onPressed: () => _scrollBy(1),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return FocusTraversalGroup(
      policy: television
          ? LineTraversalPolicy(requestFocusCallback: requestTvFocus)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShelfHeader(
            title: widget.title,
            count: widget.items.length,
            subtitle: widget.subtitle,
            onMore: widget.onMore,
            television: television,
            trailing: widget.trailing,
          ),
          const SizedBox(height: 8),
          list,
        ],
      ),
    );
  }
}

class _ShelfScrollButton extends StatelessWidget {
  const _ShelfScrollButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: MaokaiColors.canvas.withValues(alpha: 0.86),
      shape: CircleBorder(
        side: BorderSide(color: MaokaiColors.border.withValues(alpha: 0.85)),
      ),
      elevation: 4,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(
          width: 38,
          height: 38,
          child: Icon(icon, color: MaokaiColors.foreground, size: 24),
        ),
      ),
    ),
  );
}

/// A 16:9 card with progress, for continue watching, next up and episodes.
class LandscapeCard extends StatefulWidget {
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
    this.compact = false,
    this.badge,
    this.artwork,
    this.onMenu,
    this.onPlay,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final bool television;
  final VoidCallback onTap;
  final bool autofocus;
  final VoidCallback? onMenu;
  final VoidCallback? onPlay;

  /// Overrides the item name, e.g. with the series name for an episode.
  final String? title;
  final String? caption;
  final bool compact;
  final String? badge;
  final Widget? artwork;

  @override
  State<LandscapeCard> createState() => _LandscapeCardState();
}

class _LandscapeCardState extends State<LandscapeCard> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final television = widget.television;
    final runtime = item.runtimeTicks ?? 0;
    final progress = runtime > 0
        ? (item.userData.positionTicks / runtime).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final episode = item.type == 'Episode';
    final heading =
        widget.title ?? (episode ? item.seriesName ?? item.name : item.name);
    final detail =
        widget.caption ??
        (episode ? episodeLabel(item, withName: true) : mediaCaption(item));
    final hasProgress = progress > 0 && progress < 1 && !item.userData.played;
    final showPlayOverlay = item.isPlayable && (_focused || _hovered);
    final art = AspectRatio(
      aspectRatio: 16 / 9,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.artwork ??
                EmbyArtwork(
                  api: widget.api,
                  account: widget.account,
                  item: item,
                  type: episode && item.primaryImageTag != null
                      ? 'Primary'
                      : artworkType(item),
                  width: television ? 440 : 520,
                ),
            if (hasProgress || showPlayOverlay)
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 44,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0xC20C1318)],
                      ),
                    ),
                  ),
                ),
              ),
            if (item.isPlayable)
              Center(
                child: AnimatedOpacity(
                  opacity: showPlayOverlay ? 1 : 0,
                  duration: const Duration(milliseconds: 140),
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: MaokaiColors.canvas.withValues(alpha: 0.78),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: MaokaiColors.accent.withValues(alpha: 0.85),
                        width: 1.5,
                      ),
                    ),
                    child: const Icon(
                      Icons.play_arrow_rounded,
                      color: MaokaiColors.accent,
                      size: 26,
                    ),
                  ),
                ),
              ),
            if (item.hasChineseSubtitles)
              const Positioned(
                top: 7,
                left: 7,
                child: MediaBadge(label: '中字', semanticLabel: '有中文字幕'),
              ),
            if (widget.badge case final badge?)
              Positioned(
                right: 8,
                top: 8,
                child: MediaBadge(label: badge, semanticLabel: badge),
              ),
            if (hasProgress)
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: LinearProgressIndicator(
                  value: progress,
                  color: MaokaiColors.accent,
                  backgroundColor: MaokaiColors.canvas.withValues(alpha: 0.78),
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
          ],
        ),
      ),
    );
    final labels = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(7, 8, 7, 1),
          child: Text(
            heading,
            maxLines: widget.compact ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: television || widget.compact ? 16 : 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (detail.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(7, 0, 7, 6),
            child: Text(
              detail,
              maxLines: widget.compact ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: television || widget.compact ? 13 : 12,
                color: MaokaiColors.muted,
              ),
            ),
          ),
      ],
    );
    return MouseRegion(
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: FocusCard(
        label: heading,
        television: television,
        autofocus: widget.autofocus,
        onFocus: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onTap: widget.onTap,
        onMenu: widget.onMenu,
        onPlay: widget.onPlay,
        child: widget.compact
            ? Row(
                children: [
                  Flexible(flex: 4, child: art),
                  const SizedBox(width: 5),
                  Expanded(flex: 5, child: labels),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [art, labels],
              ),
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
