import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show mergeSort;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import 'theme.dart';

double pageGutter(BuildContext context, bool television) => television
    ? 40
    : MediaQuery.sizeOf(context).width >= 900
    ? 34
    : 18;

class FocusCard extends StatefulWidget {
  const FocusCard({
    super.key,
    required this.child,
    required this.onTap,
    this.television = false,
    this.autofocus = false,
    this.focusNode,
    this.onFocus,
    this.radius = 13,
    this.label,
    this.onMenu,
  });

  final Widget child;
  final VoidCallback? onTap;
  final bool television;
  final bool autofocus;
  final FocusNode? focusNode;
  final void Function(bool)? onFocus;
  final double radius;
  final String? label;

  /// Secondary actions: long-press, right-click, or the remote's menu key.
  final VoidCallback? onMenu;

  @override
  State<FocusCard> createState() => _FocusCardState();
}

class _FocusCardState extends State<FocusCard> {
  bool _focused = false;

  void _onFocus(bool focused) {
    if (_focused != focused) setState(() => _focused = focused);
    widget.onFocus?.call(focused);
    if (focused && widget.television) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _focused && ModalRoute.of(context)?.isCurrent != false) {
          unawaited(
            Scrollable.ensureVisible(
              context,
              duration: const Duration(milliseconds: 140),
              alignment: 0.28,
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            ),
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(widget.radius);
    final menu = widget.onMenu;
    Widget card = Semantics(
      button: widget.onTap != null,
      label: widget.label,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        decoration: BoxDecoration(
          border: Border.all(
            color: _focused ? MaokaiColors.accent : Colors.transparent,
            width: 2,
          ),
          borderRadius: radius,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            onLongPress: menu,
            onSecondaryTap: menu,
            focusNode: widget.focusNode,
            onFocusChange: _onFocus,
            autofocus: widget.autofocus,
            borderRadius: radius,
            focusColor: MaokaiColors.accent.withValues(alpha: 0.16),
            hoverColor: MaokaiColors.accent.withValues(alpha: 0.08),
            child: widget.child,
          ),
        ),
      ),
    );
    if (menu != null) {
      card = CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): menu,
          const SingleActivator(LogicalKeyboardKey.gameButtonY): menu,
        },
        child: card,
      );
    }
    return card;
  }
}

/// A [SimpleDialogOption] that can take the focus as its dialog opens, so
/// a remote starts on the current or the first choice.
class DialogOption extends StatelessWidget {
  const DialogOption({
    super.key,
    required this.onPressed,
    required this.child,
    this.autofocus = false,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => InkWell(
    autofocus: autofocus,
    onTap: onPressed,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 24),
      child: child,
    ),
  );
}

/// Keeps the remote's left and right inside a group of controls, instead
/// of jumping diagonally to whatever lies beside the group.
///
/// Left and right stay on the visual line of the focused control, so
/// settings that a narrow layout wraps onto separate lines stay apart.
/// With [acrossLines], they continue on the next or the previous line in
/// reading order, so that every action of a wrapped row is reachable.
///
/// At either end they leave only sideways and only the page's scrolling
/// list, such as for the navigation rail beside it; otherwise they stop.
class ControlRow extends StatelessWidget {
  const ControlRow({
    super.key,
    required this.child,
    this.acrossLines = false,
    this.leftTarget,
  });

  final Widget child;
  final bool acrossLines;

  /// Where Left goes once there is no preceding control on this line.
  final FocusNode? leftTarget;

  /// Whether [a] and [b] share a line. Controls overlapping vertically do,
  /// even when a focus border shifts one by a pixel.
  static bool _sameLine(Rect a, Rect b) =>
      a.bottom > b.top + 1 && b.bottom > a.top + 1;

  KeyEventResult _key(FocusNode row, KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => -1,
      LogicalKeyboardKey.arrowRight => 1,
      _ => 0,
    };
    final focused = FocusManager.instance.primaryFocus;
    if (step == 0 || event is KeyUpEvent || focused == null) {
      return KeyEventResult.ignored;
    }
    final items = [
      for (final node in row.traversalDescendants)
        if (acrossLines || _sameLine(node.rect, focused.rect)) node,
    ];
    // Reading order: line by line, then from left to right.
    mergeSort(
      items,
      compare: (a, b) => _sameLine(a.rect, b.rect)
          ? a.rect.left.compareTo(b.rect.left)
          : a.rect.top.compareTo(b.rect.top),
    );
    final index = items.indexOf(focused);
    if (index < 0) return KeyEventResult.ignored;
    final next = index + step;
    final target = next >= 0 && next < items.length
        ? items[next]
        : (step < 0 ? leftTarget : null) ?? _beside(row, focused, step);
    if (target != null) {
      _forgetDirections(focused);
      target.requestFocus();
      final context = target.context;
      if (context != null) {
        unawaited(
          Scrollable.ensureVisible(
            context,
            duration: const Duration(milliseconds: 140),
            alignmentPolicy: step > 0
                ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
                : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          ),
        );
      }
    }
    return KeyEventResult.handled;
  }

  /// The nearest control on [focused]'s line in the direction of [step]
  /// outside the row and outside the scrolling list around it, such as an
  /// item of the navigation rail.
  static FocusNode? _beside(FocusNode row, FocusNode focused, int step) {
    final scope = focused.nearestScope;
    final context = focused.context;
    if (scope == null || context == null) return null;
    ScrollableState? list(BuildContext context) =>
        Scrollable.maybeOf(context, axis: Axis.vertical);
    final page = list(context);
    final inRow = row.traversalDescendants.toSet();
    final from = focused.rect;
    FocusNode? nearest;
    double? distance;
    for (final node in scope.traversalDescendants) {
      final nodeContext = node.context;
      if (inRow.contains(node) || nodeContext == null) continue;
      if (page != null && list(nodeContext) == page) continue;
      final rect = node.rect;
      if (!_sameLine(rect, from)) continue;
      final gap = step > 0 ? rect.left - from.right : from.left - rect.right;
      if (gap < 0) continue;
      if (distance == null || gap < distance) {
        nearest = node;
        distance = gap;
      }
    }
    return nearest;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _key,
    child: child,
  );
}

/// Clears the moves Flutter's directional focus remembers around [node].
/// It sends a key back to where the opposite key came from, which is wrong
/// once focus moved without it.
void _forgetDirections(FocusNode node) {
  final scope = node.nearestScope;
  if (scope != null) {
    FocusTraversalGroup.maybeOfNode(node)?.invalidateScopeData(scope);
  }
}

/// Directional focus for wrapped groups such as rows of chips: up and down
/// go to the nearest line of controls, then to the control on it closest
/// to the focused one horizontally.
///
/// Flutter's own policy prefers controls in the focused one's column, so
/// from a wide button it can skip short rows that sit off to the side. As
/// there, a control in a scrolling list looks within that list first, and
/// controls scrolled out of sight count only from within their list.
class LineTraversalPolicy extends ReadingOrderTraversalPolicy {
  LineTraversalPolicy({super.requestFocusCallback, this.startOfLine = false});

  /// Goes to the first control of the next line instead of the closest
  /// one, as in a form whose last line holds its buttons.
  final bool startOfLine;

  static ScrollableState? _list(FocusNode node) {
    final context = node.context;
    return context == null
        ? null
        : Scrollable.maybeOf(context, axis: Axis.vertical);
  }

  static bool _inSight(FocusNode node, ScrollableState list) {
    final box = list.context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return true;
    return (box.localToGlobal(Offset.zero) & box.size).overlaps(node.rect);
  }

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    final up = direction == TraversalDirection.up;
    if (!up && direction != TraversalDirection.down) {
      return super.inDirection(currentNode, direction);
    }
    final scope = currentNode.nearestScope;
    final focused = scope?.focusedChild;
    if (scope == null || focused == null) {
      return super.inDirection(currentNode, direction);
    }
    final from = focused.rect;
    final list = _list(focused);
    var ahead = <FocusNode>[];
    for (final node in scope.traversalDescendants) {
      final center = node.rect.center.dy;
      if (node == focused ||
          (up ? center >= from.top : center <= from.bottom)) {
        continue;
      }
      final other = _list(node);
      if (other != null && other != list && !_inSight(node, other)) continue;
      ahead.add(node);
    }
    if (list != null) {
      final inside = [
        for (final node in ahead)
          if (_list(node) == list) node,
      ];
      if (inside.isNotEmpty) ahead = inside;
    }
    // Controls of this group come before those around it.
    final grouped = [
      for (final node in ahead)
        if (identical(FocusTraversalGroup.maybeOfNode(node), this)) node,
    ];
    if (grouped.isNotEmpty) ahead = grouped;
    if (ahead.isEmpty) return super.inDirection(currentNode, direction);
    double gap(FocusNode node) =>
        up ? from.top - node.rect.bottom : node.rect.top - from.bottom;
    final nearest = ahead.reduce((a, b) => gap(b) < gap(a) ? b : a);
    double offset(FocusNode node) => startOfLine
        ? node.rect.left
        : (node.rect.center.dx - from.center.dx).abs();
    final target = ahead
        .where((node) => ControlRow._sameLine(node.rect, nearest.rect))
        .reduce((a, b) => offset(b) < offset(a) ? b : a);
    invalidateScopeData(scope);
    requestFocusCallback(
      target,
      alignmentPolicy: up
          ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
          : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
    return true;
  }
}

class EmbyArtwork extends StatefulWidget {
  const EmbyArtwork({
    super.key,
    required this.api,
    required this.account,
    required this.item,
    this.type = 'Primary',
    this.width = 320,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.placeholder,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final String type;
  final int width;
  final BoxFit fit;
  final Alignment alignment;
  final Widget? placeholder;

  @override
  State<EmbyArtwork> createState() => _EmbyArtworkState();
}

class _EmbyArtworkState extends State<EmbyArtwork> {
  late Future<Uint8List?> _image;
  CancelToken? _request;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant EmbyArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.api != widget.api ||
        oldWidget.account != widget.account ||
        oldWidget.item.id != widget.item.id ||
        oldWidget.item.primaryImageTag != widget.item.primaryImageTag ||
        oldWidget.item.backdropImageTag != widget.item.backdropImageTag ||
        oldWidget.item.seriesPrimaryImageTag !=
            widget.item.seriesPrimaryImageTag ||
        oldWidget.item.parentBackdropImageTag !=
            widget.item.parentBackdropImageTag ||
        oldWidget.type != widget.type ||
        oldWidget.width != widget.width) {
      _load();
    }
  }

  void _load() {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    _image = widget.api.image(
      widget.account,
      widget.item,
      type: widget.type,
      width: widget.width,
      cancelToken: request,
    );
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final placeholder =
        widget.placeholder ??
        const ColoredBox(
          color: MaokaiColors.raised,
          child: Center(
            child: Icon(
              Icons.movie_outlined,
              color: MaokaiColors.muted,
              size: 26,
            ),
          ),
        );
    return FutureBuilder<Uint8List?>(
      key: ObjectKey(_image),
      future: _image,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        return bytes == null || bytes.isEmpty
            ? placeholder
            : Image.memory(
                bytes,
                width: double.infinity,
                height: double.infinity,
                fit: widget.fit,
                alignment: widget.alignment,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => placeholder,
              );
      },
    );
  }
}

class MediaCard extends StatelessWidget {
  const MediaCard({
    super.key,
    required this.api,
    required this.account,
    required this.item,
    required this.onTap,
    required this.television,
    this.focusNode,
    this.autofocus = false,
    this.onFocus,
    this.onMenu,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyItem item;
  final VoidCallback onTap;
  final bool television;
  final FocusNode? focusNode;
  final bool autofocus;
  final void Function(bool)? onFocus;
  final VoidCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final detail = mediaCaption(item);
    final runtime = item.runtimeTicks ?? 0;
    final progress = runtime > 0
        ? (item.userData.positionTicks / runtime).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final unplayed = item.userData.unplayedItemCount ?? 0;
    return FocusCard(
      label: item.name,
      television: television,
      focusNode: focusNode,
      autofocus: autofocus,
      onFocus: onFocus,
      onTap: onTap,
      onMenu: onMenu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: Stack(
              fit: StackFit.expand,
              children: [
                EmbyArtwork(api: api, account: account, item: item),
                if (item.hasChineseSubtitles)
                  const Positioned(
                    top: 8,
                    left: 8,
                    child: MediaBadge(label: '中字', semanticLabel: '有中文字幕'),
                  ),
                if (item.userData.played)
                  const Positioned(
                    top: 8,
                    right: 8,
                    child: CircleAvatar(
                      backgroundColor: MaokaiColors.ink,
                      foregroundColor: MaokaiColors.accent,
                      radius: 13,
                      child: Icon(Icons.check, size: 17, semanticLabel: '已观看'),
                    ),
                  )
                else if (item.type == 'Series' && unplayed > 0)
                  Positioned(
                    top: 8,
                    right: 8,
                    child: MediaBadge(
                      label: unplayed > 99 ? '99+' : '$unplayed',
                      semanticLabel: '$unplayed 集未看',
                      strong: true,
                    ),
                  ),
                if (progress > 0 && progress < 1 && !item.userData.played)
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 8,
                    child: LinearProgressIndicator(
                      value: progress,
                      color: MaokaiColors.accent,
                      backgroundColor: MaokaiColors.canvas.withValues(
                        alpha: 0.85,
                      ),
                      minHeight: 3,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(7, 9, 7, 2),
            child: Text(
              item.name,
              style: TextStyle(
                fontSize: television ? 16 : 14,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (detail.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(7, 0, 7, 6),
              child: Text(
                detail,
                style: TextStyle(
                  fontSize: television ? 13 : 12,
                  color: MaokaiColors.muted,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }
}

/// A small label over artwork, such as 中字 or an unwatched count.
class MediaBadge extends StatelessWidget {
  const MediaBadge({
    super.key,
    required this.label,
    this.semanticLabel,
    this.strong = false,
  });

  final String label;
  final String? semanticLabel;

  /// Uses the accent fill for counts that need attention.
  final bool strong;

  @override
  Widget build(BuildContext context) => Semantics(
    label: semanticLabel ?? label,
    excludeSemantics: true,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: strong
            ? MaokaiColors.accent
            : MaokaiColors.canvas.withValues(alpha: 0.82),
        borderRadius: BorderRadius.circular(6),
        border: strong
            ? null
            : Border.all(color: MaokaiColors.accent.withValues(alpha: 0.55)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          height: 1.3,
          fontWeight: FontWeight.w700,
          color: strong ? MaokaiColors.ink : MaokaiColors.accent,
        ),
      ),
    ),
  );
}

/// The height a [MediaCard] of [width] needs, including both text lines at
/// the current text scale, so grid cells never clip the caption.
double mediaCardExtent(
  BuildContext context,
  double width, {
  required bool television,
}) {
  final scale = MediaQuery.textScalerOf(context);
  final title = scale.scale(television ? 16 : 14) * 1.45;
  final caption = scale.scale(television ? 13 : 12) * 1.45;
  // Poster inside the 2 px focus border, the text paddings, and 2 px for
  // glyph metrics that do not scale exactly with the text.
  return (width - 4) * 1.5 + 4 + 9 + title + 2 + caption + 6 + 2;
}

String mediaCaption(EmbyItem item) {
  if (item.type == 'Person') return '';
  if (item.type == 'Episode') {
    final season = item.seasonNumber;
    final episode = item.episodeNumber;
    final number = [
      if (season != null) '第 $season 季',
      if (episode != null) '第 $episode 集',
    ].join(' · ');
    return [
      if (item.seriesName?.isNotEmpty == true) item.seriesName!,
      if (number.isNotEmpty) number,
    ].join(' · ');
  }
  final year = item.productionYear;
  return [
    if (year != null) '$year',
    switch (item.type) {
      'Movie' => '电影',
      'Series' => '剧集',
      'Season' => '季',
      'BoxSet' => '合集',
      'Folder' || 'CollectionFolder' => '文件夹',
      'Video' => '视频',
      _ => '',
    },
  ].where((value) => value.isNotEmpty).join(' · ');
}

class PageHeading extends StatelessWidget {
  const PageHeading({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
  });

  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.headlineMedium),
            if (subtitle != null) ...[
              const SizedBox(height: 5),
              Text(
                subtitle!,
                style: const TextStyle(color: MaokaiColors.muted),
              ),
            ],
          ],
        ),
      ),
      if (action != null) ...[const SizedBox(width: 8), action!],
    ],
  );
}

class PageMessage extends StatelessWidget {
  const PageMessage({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: MaokaiColors.accent),
            const SizedBox(height: 15),
            Text(
              title,
              style: Theme.of(context).textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            if (description != null) ...[
              const SizedBox(height: 7),
              Text(
                description!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: MaokaiColors.muted, height: 1.5),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 17), action!],
          ],
        ),
      ),
    ),
  );
}

class RetryMessage extends StatelessWidget {
  const RetryMessage({
    super.key,
    required this.error,
    required this.retry,
    this.autofocus = true,
  });

  final Object? error;
  final VoidCallback retry;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final failure = failureDiagnostic(error);
    return PageMessage(
      icon: Icons.cloud_off_outlined,
      title: '载入失败',
      description:
          failure?.message ??
          switch (error) {
            EmbyException(:final message) => message,
            _ => '操作未完成，请稍后重试。',
          },
      action: Wrap(
        spacing: 8,
        alignment: WrapAlignment.center,
        children: [
          OutlinedButton.icon(
            onPressed: retry,
            autofocus: autofocus,
            icon: const Icon(Icons.refresh),
            label: const Text('重试'),
          ),
          if (failure != null) FailureDetailsButton(failure: failure),
        ],
      ),
    );
  }
}

class FailureDetailsButton extends StatelessWidget {
  const FailureDetailsButton({super.key, required this.failure});

  final AppDiagnostic failure;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => showFailureDetails(context, failure),
    child: const Text('错误详情'),
  );
}

Future<void> showFailureDetails(
  BuildContext context,
  AppDiagnostic failure,
) async {
  final copy = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('错误详情'),
      content: SelectableText(failure.description),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('复制错误和日志'),
        ),
      ],
    ),
  );
  if (copy != true) return;
  try {
    final log = await failure.relatedLog();
    await Clipboard.setData(
      ClipboardData(text: '${failure.description}\n\n$log'),
    );
    if (context.mounted) showMessage(context, '已复制错误和关联日志');
  } catch (error, stack) {
    final copyFailure = recordFailure(
      error,
      stack,
      operation: '复制诊断信息',
      message: '无法复制诊断信息。',
    );
    if (context.mounted) showFailure(context, copyFailure);
  }
}

void showFailure(BuildContext context, AppDiagnostic failure) =>
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(failure.message),
        action: SnackBarAction(
          label: '错误详情',
          onPressed: () {
            if (context.mounted) showFailureDetails(context, failure);
          },
        ),
      ),
    );

void showMessage(BuildContext context, String message) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
