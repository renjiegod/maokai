import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'media_widgets.dart';
import 'theme.dart';
import 'widgets.dart';

/// One of an item's own images shown under 剧照.
class EmbyStill {
  const EmbyStill({
    required this.itemId,
    required this.type,
    required this.index,
    required this.tag,
  });

  final String itemId;

  /// Backdrop, Thumb or Screenshot.
  final String type;

  /// Position among the item's images of [type].
  final int index;
  final String tag;
}

/// The stills of [item]: its backdrops in the server's order, then its thumb
/// and its screenshots. Images it shows from its series are left out.
List<EmbyStill> itemStills(EmbyItem item) => [
  for (final (index, tag) in item.backdropImageTags.indexed)
    EmbyStill(itemId: item.id, type: 'Backdrop', index: index, tag: tag),
  if (item.thumbImageTag case final String tag)
    EmbyStill(itemId: item.id, type: 'Thumb', index: 0, tag: tag),
  for (final (index, tag) in item.screenshotImageTags.indexed)
    EmbyStill(itemId: item.id, type: 'Screenshot', index: index, tag: tag),
];

Future<Uint8List?> _loadStill(
  EmbyApi api,
  EmbyAccount account,
  EmbyStill still,
  int width,
  CancelToken cancelToken,
) => api.indexedImage(
  account,
  still.itemId,
  type: still.type,
  index: still.index,
  tag: still.tag,
  width: width,
  cancelToken: cancelToken,
);

/// 剧照: a row of stills, each opening them full screen.
class StillsShelf extends StatefulWidget {
  const StillsShelf({
    super.key,
    required this.api,
    required this.account,
    required this.stills,
    required this.television,
  });

  /// Width the row loads; the viewer shows this copy until the full-size
  /// image arrives.
  static const previewWidth = 640;

  final EmbyApi api;
  final EmbyAccount account;
  final List<EmbyStill> stills;
  final bool television;

  @override
  State<StillsShelf> createState() => _StillsShelfState();
}

class _StillsShelfState extends State<StillsShelf> {
  static const _gap = 9.0;

  final _scroll = ScrollController();
  final _nodes = <FocusNode>[];

  double get _width => widget.television ? 268 : 236;

  FocusNode _node(int index) {
    while (_nodes.length <= index) {
      _nodes.add(FocusNode(debugLabel: 'still ${_nodes.length + 1}'));
    }
    return _nodes[index];
  }

  @override
  void dispose() {
    _scroll.dispose();
    for (final node in _nodes) {
      node.dispose();
    }
    super.dispose();
  }

  Future<void> _open(int index) async {
    final focused = _node(index).hasFocus;
    final last = await showStillsViewer(
      context,
      api: widget.api,
      account: widget.account,
      stills: widget.stills,
      initialIndex: index,
      television: widget.television,
    );
    if (!mounted || last == index) return;
    // Shows the still the viewer was closed on, and moves the remote's or
    // keyboard's focus to it.
    if (_scroll.hasClients) {
      final position = _scroll.position;
      final centered =
          last * (_width + _gap) - (position.viewportDimension - _width) / 2;
      _scroll.jumpTo(
        centered.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    }
    if (!focused) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node(last).requestFocus();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    final stills = widget.stills;
    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShelfHeader(
            title: '剧照',
            subtitle: '${stills.length} 张',
            television: widget.television,
          ),
          const SizedBox(height: 9),
          SizedBox(
            height: _width * 9 / 16 + 4,
            child: ListView.separated(
              key: PageStorageKey('stills-${stills.first.itemId}'),
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              itemCount: stills.length,
              separatorBuilder: (_, _) => const SizedBox(width: _gap),
              itemBuilder: (context, index) => SizedBox(
                width: _width,
                child: FocusCard(
                  focusNode: _node(index),
                  television: widget.television,
                  label: '剧照 ${index + 1} / ${stills.length}',
                  onTap: () => _open(index),
                  child: _StillImage(
                    api: widget.api,
                    account: widget.account,
                    still: stills[index],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A still in the row, with a placeholder until it arrives.
class _StillImage extends StatefulWidget {
  const _StillImage({
    required this.api,
    required this.account,
    required this.still,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyStill still;

  @override
  State<_StillImage> createState() => _StillImageState();
}

class _StillImageState extends State<_StillImage> {
  late Future<Uint8List?> _image;
  CancelToken? _request;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _StillImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account ||
        oldWidget.still.itemId != widget.still.itemId ||
        oldWidget.still.type != widget.still.type ||
        oldWidget.still.index != widget.still.index ||
        oldWidget.still.tag != widget.still.tag) {
      _load();
    }
  }

  void _load() {
    _request?.cancel();
    final request = CancelToken();
    _request = request;
    _image = _loadStill(
      widget.api,
      widget.account,
      widget.still,
      StillsShelf.previewWidth,
      request,
    );
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const placeholder = ColoredBox(
      color: MaokaiColors.raised,
      child: Center(
        child: Icon(Icons.image_outlined, color: MaokaiColors.muted, size: 26),
      ),
    );
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: FutureBuilder<Uint8List?>(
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
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.medium,
                  errorBuilder: (_, _, _) => placeholder,
                );
        },
      ),
    );
  }
}

/// Shows [stills] full screen from [initialIndex]. Back closes only the
/// viewer. Returns the index it was closed on once it is gone.
Future<int> showStillsViewer(
  BuildContext context, {
  required EmbyApi api,
  required EmbyAccount account,
  required List<EmbyStill> stills,
  required int initialIndex,
  required bool television,
}) async {
  var last = initialIndex;
  final route = PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 180),
    reverseTransitionDuration: const Duration(milliseconds: 150),
    pageBuilder: (_, _, _) => StillsViewer(
      api: api,
      account: account,
      stills: stills,
      initialIndex: initialIndex,
      television: television,
      onPage: (index) => last = index,
    ),
    transitionsBuilder: (_, animation, _, child) =>
        FadeTransition(opacity: animation, child: child),
  );
  await Navigator.of(context).push(route);
  await route.completed;
  return last;
}

/// Stills full screen. Swiping, the arrow keys or the remote's left and
/// right move between them; pinching, double-tapping or the mouse wheel
/// zooms on phones and computers.
class StillsViewer extends StatefulWidget {
  const StillsViewer({
    super.key,
    required this.api,
    required this.account,
    required this.stills,
    required this.initialIndex,
    required this.television,
    this.onPage,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final List<EmbyStill> stills;
  final int initialIndex;
  final bool television;

  /// Called with the index of each still shown.
  final ValueChanged<int>? onPage;

  @override
  State<StillsViewer> createState() => _StillsViewerState();
}

class _StillsViewerState extends State<StillsViewer> {
  late final _pages = PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;

  /// Where the keys are moving to; it runs ahead of [_index] while a page
  /// turn is animating, so pressing twice moves two stills.
  late int _target = widget.initialIndex;
  bool _turning = false;
  bool _zoomed = false;

  int get _count => widget.stills.length;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _step(int delta) async {
    final next = (_target + delta).clamp(0, _count - 1);
    if (next == _target || !_pages.hasClients) return;
    _target = next;
    _turning = true;
    await _pages.animateToPage(
      next,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    if (mounted && _target == next) _turning = false;
  }

  void _changed(int index) {
    setState(() {
      _index = index;
      _zoomed = false;
      if (!_turning) _target = index;
    });
    widget.onPage?.call(index);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.pageUp) {
      unawaited(_step(-1));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.pageDown) {
      unawaited(_step(1));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) unawaited(Navigator.of(context).maybePop());
      return KeyEventResult.handled;
    }
    // Nothing sits above or below a still.
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Full size for the screen, with room to zoom in on phones and computers.
  int _fullWidth(BuildContext context) {
    if (widget.television) return 1920;
    final pixels =
        MediaQuery.sizeOf(context).longestSide *
        MediaQuery.devicePixelRatioOf(context);
    return pixels <= 1280
        ? 1920
        : pixels <= 2048
        ? 2560
        : 3840;
  }

  @override
  Widget build(BuildContext context) {
    final television = widget.television;
    final arrows = !television && MediaQuery.sizeOf(context).width >= 700;
    final fullWidth = _fullWidth(context);
    return Focus(
      autofocus: true,
      onKeyEvent: _key,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Semantics(
              label: '剧照 ${_index + 1} / $_count',
              image: true,
              child: PageView.builder(
                controller: _pages,
                physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
                allowImplicitScrolling: true,
                itemCount: _count,
                onPageChanged: _changed,
                itemBuilder: (context, index) => _StillPage(
                  key: ValueKey(index),
                  api: widget.api,
                  account: widget.account,
                  still: widget.stills[index],
                  fullWidth: fullWidth,
                  active: index == _index,
                  zoomable: !television,
                  onZoom: (zoomed) {
                    if (index == _index && zoomed != _zoomed) {
                      setState(() => _zoomed = zoomed);
                    }
                  },
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    television ? 40 : 8,
                    television ? 24 : 6,
                    television ? 40 : 8,
                    0,
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 48,
                        child: television
                            ? null
                            : ExcludeFocus(
                                child: IconButton(
                                  tooltip: '关闭',
                                  color: Colors.white,
                                  onPressed: () =>
                                      Navigator.of(context).maybePop(),
                                  icon: const Icon(Icons.close_rounded),
                                ),
                              ),
                      ),
                      Expanded(
                        child: Center(
                          child: _Counter(
                            label: '${_index + 1} / $_count',
                            television: television,
                          ),
                        ),
                      ),
                      const SizedBox(width: 48),
                    ],
                  ),
                ),
              ),
            ),
            if (_count > 1 && (arrows || television)) ...[
              if (_index > 0)
                Positioned(
                  left: television ? 24 : 12,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: _Arrow(
                      icon: Icons.chevron_left_rounded,
                      tooltip: '上一张',
                      onPressed: television ? null : () => _step(-1),
                    ),
                  ),
                ),
              if (_index < _count - 1)
                Positioned(
                  right: television ? 24 : 12,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: _Arrow(
                      icon: Icons.chevron_right_rounded,
                      tooltip: '下一张',
                      onPressed: television ? null : () => _step(1),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Counter extends StatelessWidget {
  const _Counter({required this.label, required this.television});

  final String label;
  final bool television;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Text(
        label,
        style: TextStyle(
          color: Colors.white,
          fontSize: television ? 17 : 14,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    ),
  );
}

/// Previous or next: a button for the mouse, or on TV a hint that the
/// remote's left and right turn the page.
class _Arrow extends StatelessWidget {
  const _Arrow({required this.icon, required this.tooltip, this.onPressed});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final press = onPressed;
    if (press == null) {
      return ExcludeSemantics(
        child: Icon(icon, size: 40, color: Colors.white54),
      );
    }
    return ExcludeFocus(
      child: IconButton.filledTonal(
        tooltip: tooltip,
        onPressed: press,
        style: IconButton.styleFrom(
          backgroundColor: Colors.black.withValues(alpha: 0.45),
          foregroundColor: Colors.white,
        ),
        icon: Icon(icon, size: 30),
      ),
    );
  }
}

/// One still in the viewer: the row's small copy at once, then the
/// full-size image.
class _StillPage extends StatefulWidget {
  const _StillPage({
    super.key,
    required this.api,
    required this.account,
    required this.still,
    required this.fullWidth,
    required this.active,
    required this.zoomable,
    required this.onZoom,
  });

  final EmbyApi api;
  final EmbyAccount account;
  final EmbyStill still;
  final int fullWidth;
  final bool active;
  final bool zoomable;
  final ValueChanged<bool> onZoom;

  @override
  State<_StillPage> createState() => _StillPageState();
}

class _StillPageState extends State<_StillPage> {
  static const _doubleTapScale = 2.5;

  final _transform = TransformationController();
  final _request = CancelToken();
  Uint8List? _preview;
  Uint8List? _full;
  bool _loadingFull = true;
  bool _zoomed = false;
  Offset _tapped = Offset.zero;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant _StillPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A still turned away from starts unzoomed when it comes back.
    if (oldWidget.active && !widget.active && _zoomed) {
      _transform.value = Matrix4.identity();
      _zoomed = false;
    }
  }

  @override
  void dispose() {
    _request.cancel();
    _transform.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    unawaited(
      _loadStill(
        widget.api,
        widget.account,
        widget.still,
        StillsShelf.previewWidth,
        _request,
      ).then((bytes) {
        if (mounted && _full == null && bytes != null && bytes.isNotEmpty) {
          setState(() => _preview = bytes);
        }
      }, onError: (Object _) {}),
    );
    Uint8List? full;
    try {
      full = await _loadStill(
        widget.api,
        widget.account,
        widget.still,
        widget.fullWidth,
        _request,
      );
    } catch (_) {
      // The small copy stays when the full-size image cannot load.
    }
    if (!mounted) return;
    setState(() {
      if (full != null && full.isNotEmpty) _full = full;
      _loadingFull = false;
    });
  }

  void _zoomChanged() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
    widget.onZoom(zoomed);
  }

  void _toggleZoom() {
    if (_zoomed) {
      _transform.value = Matrix4.identity();
    } else {
      const scale = _doubleTapScale;
      _transform.value = Matrix4.diagonal3Values(scale, scale, 1)
        ..setTranslationRaw(
          -(scale - 1) * _tapped.dx,
          -(scale - 1) * _tapped.dy,
          0,
        );
    }
    _zoomChanged();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _full ?? _preview;
    if (bytes == null) {
      return Center(
        child: _loadingFull
            ? const CircularProgressIndicator(color: Colors.white70)
            : const _StillMissing(),
      );
    }
    Widget image = Image.memory(
      bytes,
      width: double.infinity,
      height: double.infinity,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, _, _) => const Center(child: _StillMissing()),
    );
    if (widget.zoomable) {
      image = GestureDetector(
        onDoubleTapDown: (details) => _tapped = details.localPosition,
        onDoubleTap: _toggleZoom,
        child: InteractiveViewer(
          transformationController: _transform,
          minScale: 1,
          maxScale: 5,
          panEnabled: _zoomed,
          onInteractionStart: (details) {
            // Two fingers on the screen zoom instead of turning the page.
            if (details.pointerCount > 1) widget.onZoom(true);
          },
          onInteractionEnd: (_) => _zoomChanged(),
          child: image,
        ),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        image,
        if (_loadingFull)
          const Positioned(
            right: 18,
            bottom: 18,
            child: SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white70,
                semanticsLabel: '正在载入原图',
              ),
            ),
          ),
      ],
    );
  }
}

class _StillMissing extends StatelessWidget {
  const _StillMissing();

  @override
  Widget build(BuildContext context) => const Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.broken_image_outlined, color: Colors.white54, size: 40),
      SizedBox(height: 10),
      Text('无法载入这张剧照', style: TextStyle(color: Colors.white70)),
    ],
  );
}
