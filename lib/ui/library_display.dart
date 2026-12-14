import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'library_preferences.dart';
import 'media_widgets.dart';
import 'theme.dart';
import 'widgets.dart';

/// Phones choose columns, not card sizes, and list rows keep one size.
bool compactCatalog(BuildContext context, bool television) =>
    !television && MediaQuery.sizeOf(context).width < 600;

/// The cards in each row of a phone's grid: as many posters as chosen, or
/// one fewer of the landscape cards, which are about twice as wide.
int phoneColumns(LibraryDisplay display) =>
    display.wide ? (display.columns - 1).clamp(1, 3) : display.columns;

/// Columns, row height and cards of a catalog for a [LibraryDisplay].
class CatalogLayout {
  const CatalogLayout._({
    required this.display,
    required this.television,
    required this.columns,
    required this.extent,
    required this.thumbnail,
  });

  /// Fits [display] into [width], the space between the page gutters.
  factory CatalogLayout.of(
    BuildContext context,
    LibraryDisplay display, {
    required double width,
    required bool television,
  }) {
    final compact = compactCatalog(context, television);
    final scale = MediaQuery.textScalerOf(context);
    final titleSize = television ? 16.0 : 14.0;
    final captionSize = television ? 13.0 : 12.0;
    if (display.list) {
      final thumbnail = compact
          ? 84.0
          : switch (display.size) {
              CardSize.small => 72.0,
              CardSize.medium => 100.0,
              CardSize.large => 132.0,
            };
      final overview = thumbnail >= 100 ? 6 + scale.scale(13) * 1.45 * 2 : 0;
      final text =
          scale.scale(titleSize + 1) * 1.45 +
          4 +
          scale.scale(captionSize + 1) * 1.45 +
          overview;
      return CatalogLayout._(
        display: display,
        television: television,
        columns: 1,
        // The row's padding and the focus border around the taller part.
        extent: math.max(thumbnail, text) + 16 + 4 + 2,
        thumbnail: thumbnail,
      );
    }
    final int columns;
    if (compact) {
      columns = phoneColumns(display);
    } else {
      final (target, most) = display.wide
          ? switch (display.size) {
              CardSize.small => (television ? 220.0 : 200.0, 6),
              CardSize.medium => (television ? 268.0 : 236.0, 5),
              CardSize.large => (television ? 340.0 : 300.0, 4),
            }
          : switch (display.size) {
              CardSize.small => (television ? 128.0 : 118.0, 10),
              // The standard posters.
              CardSize.medium => (television ? 158.0 : 151.0, 8),
              CardSize.large => (television ? 200.0 : 190.0, 6),
            };
      columns = (width / target).floor().clamp(width >= 252 ? 2 : 1, most);
    }
    final cardWidth = (width - (columns - 1) * 12) / columns;
    final art = (cardWidth - 4) * (display.wide ? 9 / 16 : 3 / 2) + 4;
    final double extent;
    if (!display.titles) {
      extent = art;
    } else if (display.wide) {
      // Matches the text of [LandscapeCard].
      extent =
          art +
          8 +
          scale.scale(titleSize) * 1.45 +
          1 +
          scale.scale(captionSize) * 1.45 +
          6 +
          2;
    } else {
      extent = mediaCardExtent(context, cardWidth, television: television);
    }
    return CatalogLayout._(
      display: display,
      television: television,
      columns: columns,
      extent: extent,
      thumbnail: 0,
    );
  }

  final LibraryDisplay display;
  final bool television;
  final int columns;

  /// The height of each card or row.
  final double extent;

  /// The artwork height of list rows.
  final double thumbnail;

  double get spacing => display.list ? 8 : 12;

  Widget card({
    required EmbyApi api,
    required EmbyAccount account,
    required EmbyItem item,
    required bool autofocus,
    required VoidCallback onTap,
    VoidCallback? onMenu,
  }) {
    final key = ValueKey(item.id);
    if (display.list) {
      return _CatalogRow(
        key: key,
        api: api,
        account: account,
        item: item,
        television: television,
        wide: display.wide,
        thumbnail: thumbnail,
        autofocus: autofocus,
        onTap: onTap,
        onMenu: onMenu,
      );
    }
    if (!display.titles) {
      return FocusCard(
        key: key,
        label: item.name,
        television: television,
        autofocus: autofocus,
        onTap: onTap,
        onMenu: onMenu,
        child: _Artwork(
          api: api,
          account: account,
          item: item,
          wide: display.wide,
        ),
      );
    }
    if (display.wide) {
      return LandscapeCard(
        key: key,
        api: api,
        account: account,
        item: item,
        television: television,
        autofocus: autofocus,
        onTap: onTap,
        onMenu: onMenu,
      );
    }
    return MediaCard(
      key: key,
      api: api,
      account: account,
      item: item,
      television: television,
      autofocus: autofocus,
      onTap: onTap,
      onMenu: onMenu,
    );
  }
}

/// A poster or landscape image with the 中字, watched and progress marks.
class _Artwork extends StatelessWidget {
  const _Artwork({
    required this.api,
    required this.account,
    required this.item,
    required this.wide,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final runtime = item.runtimeTicks ?? 0;
    final progress = runtime > 0 && !item.userData.played
        ? (item.userData.positionTicks / runtime).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final unplayed = item.userData.unplayedItemCount ?? 0;
    return AspectRatio(
      aspectRatio: wide ? 16 / 9 : 2 / 3,
      child: Stack(
        fit: StackFit.expand,
        children: [
          EmbyArtwork(
            api: api,
            account: account,
            item: item,
            type: wide ? artworkType(item) : 'Primary',
            width: wide ? 520 : 320,
          ),
          if (item.hasChineseSubtitles)
            const Positioned(
              top: 6,
              left: 6,
              child: MediaBadge(label: '中字', semanticLabel: '有中文字幕'),
            ),
          if (item.userData.played)
            const Positioned(
              top: 6,
              right: 6,
              child: CircleAvatar(
                backgroundColor: MaokaiColors.ink,
                foregroundColor: MaokaiColors.accent,
                radius: 12,
                child: Icon(Icons.check, size: 16, semanticLabel: '已观看'),
              ),
            )
          else if (item.type == 'Series' && unplayed > 0)
            Positioned(
              top: 6,
              right: 6,
              child: MediaBadge(
                label: unplayed > 99 ? '99+' : '$unplayed',
                semanticLabel: '$unplayed 集未看',
                strong: true,
              ),
            ),
          if (progress > 0 && progress < 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: LinearProgressIndicator(
                value: progress,
                color: MaokaiColors.accent,
                backgroundColor: MaokaiColors.canvas.withValues(alpha: 0.7),
                minHeight: 3,
              ),
            ),
        ],
      ),
    );
  }
}

/// One title of the 列表 layout: artwork, name, year and type, and the
/// start of the overview when the row is tall enough.
class _CatalogRow extends StatelessWidget {
  const _CatalogRow({
    super.key,
    required this.api,
    required this.account,
    required this.item,
    required this.television,
    required this.wide,
    required this.thumbnail,
    required this.autofocus,
    required this.onTap,
    this.onMenu,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final bool television;
  final bool wide;
  final double thumbnail;
  final bool autofocus;
  final VoidCallback onTap;
  final VoidCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final caption = [
      mediaCaption(item),
      if (item.communityRating case final rating? when rating > 0)
        '★ ${rating.toStringAsFixed(1)}',
    ].where((part) => part.isNotEmpty).join(' · ');
    final overview = item.overview?.trim() ?? '';
    return FocusCard(
      label: item.name,
      television: television,
      autofocus: autofocus,
      onTap: onTap,
      onMenu: onMenu,
      child: Container(
        color: MaokaiColors.panel,
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            SizedBox(
              height: thumbnail,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: _Artwork(
                  api: api,
                  account: account,
                  item: item,
                  wide: wide,
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: television ? 17 : 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (caption.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: MaokaiColors.muted,
                        fontSize: television ? 14 : 13,
                      ),
                    ),
                  ],
                  if (thumbnail >= 100 && overview.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Flexible(
                      child: Text(
                        overview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: MaokaiColors.muted,
                          fontSize: 13,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The 显示 button beside sort and filters.
class LibraryDisplayButton extends StatelessWidget {
  const LibraryDisplayButton({
    super.key,
    required this.display,
    required this.television,
    required this.onChanged,
  });

  final LibraryDisplay display;
  final bool television;
  final ValueChanged<LibraryDisplay> onChanged;

  @override
  Widget build(BuildContext context) {
    final customized = display != const LibraryDisplay();
    final style = customized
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
    return OutlinedButton.icon(
      style: style,
      onPressed: () async {
        final picked = await pickLibraryDisplay(
          context,
          display,
          television: television,
        );
        if (picked != null && picked != display) onChanged(picked);
      },
      icon: Icon(
        display.list ? Icons.view_list_rounded : Icons.grid_view_rounded,
        size: 18,
      ),
      label: const Text('显示'),
    );
  }
}

/// Edits [current] as a draft: nothing changes until 确定.
Future<LibraryDisplay?> pickLibraryDisplay(
  BuildContext context,
  LibraryDisplay current, {
  required bool television,
}) => showDialog<LibraryDisplay>(
  context: context,
  builder: (_) => _DisplayDialog(
    current: current,
    television: television,
    compact: compactCatalog(context, television),
  ),
);

class _DisplayDialog extends StatefulWidget {
  const _DisplayDialog({
    required this.current,
    required this.television,
    required this.compact,
  });

  final LibraryDisplay current;
  final bool television;
  final bool compact;

  @override
  State<_DisplayDialog> createState() => _DisplayDialogState();
}

class _DisplayDialogState extends State<_DisplayDialog> {
  late LibraryDisplay _draft = widget.current;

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

  Widget _choice(
    String label, {
    required bool selected,
    required LibraryDisplay Function() pick,
    bool autofocus = false,
  }) => ChoiceChip(
    autofocus: autofocus,
    label: Text(label),
    selected: selected,
    onSelected: (_) => setState(() => _draft = pick()),
  );

  @override
  Widget build(BuildContext context) {
    final draft = _draft;
    final compact = widget.compact;
    return FocusTraversalGroup(
      policy: LineTraversalPolicy(),
      child: AlertDialog(
        title: const Text('显示方式'),
        scrollable: true,
        content: SizedBox(
          width: 460,
          child: FocusTraversalGroup(
            policy: LineTraversalPolicy(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _group('布局', [
                  for (final (list, label) in [(false, '网格'), (true, '列表')])
                    _choice(
                      label,
                      autofocus: widget.television && draft.list == list,
                      selected: draft.list == list,
                      pick: () => _draft.copyWith(list: list),
                    ),
                ]),
                if (compact && !draft.list)
                  _group('每行显示', [
                    for (
                      var columns = LibraryDisplay.minColumns;
                      columns <= LibraryDisplay.maxColumns;
                      columns++
                    )
                      _choice(
                        // What the grid shows, also for landscape cards.
                        '${phoneColumns(draft.copyWith(columns: columns))} 个',
                        selected: draft.columns == columns,
                        pick: () => _draft.copyWith(columns: columns),
                      ),
                  ])
                else if (!compact)
                  _group('大小', [
                    for (final size in CardSize.values)
                      _choice(
                        size.label,
                        selected: draft.size == size,
                        pick: () => _draft.copyWith(size: size),
                      ),
                  ]),
                _group('图片', [
                  for (final (wide, label) in [(false, '海报'), (true, '横图')])
                    _choice(
                      label,
                      selected: draft.wide == wide,
                      pick: () => _draft.copyWith(wide: wide),
                    ),
                ]),
                if (!draft.list)
                  _group('标题', [
                    for (final (titles, label) in [(true, '显示'), (false, '隐藏')])
                      _choice(
                        label,
                        selected: draft.titles == titles,
                        pick: () => _draft.copyWith(titles: titles),
                      ),
                  ]),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => setState(() => _draft = const LibraryDisplay()),
            child: const Text('恢复默认'),
          ),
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
