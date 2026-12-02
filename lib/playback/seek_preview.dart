import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'player_panels.dart';
import 'seek_thumbnails.dart';

/// How wide the thumbnail above the seek position is drawn.
double seekPreviewWidth(BuildContext context, {bool television = false}) {
  if (television) return 256;
  return MediaQuery.sizeOf(context).width < 600 ? 168 : 216;
}

/// The thumbnail nearest to [position]. The previous frame stays up until
/// the next one is decoded, so scrubbing does not flicker.
class SeekThumbnailImage extends StatefulWidget {
  const SeekThumbnailImage({
    super.key,
    required this.thumbnails,
    required this.position,
    required this.width,
  });

  final SeekThumbnails thumbnails;
  final Duration position;
  final double width;

  @override
  State<SeekThumbnailImage> createState() => _SeekThumbnailImageState();
}

class _SeekThumbnailImageState extends State<SeekThumbnailImage> {
  ui.Image? _image;
  int? _index;
  int? _revision;
  int _requests = 0;
  int _shown = 0;

  @override
  void initState() {
    super.initState();
    _request();
  }

  @override
  void didUpdateWidget(SeekThumbnailImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _request();
  }

  void _request() {
    final thumbnails = widget.thumbnails;
    final index = thumbnails.frameAt(widget.position);
    if (index == _index && thumbnails.revision == _revision) return;
    _index = index;
    _revision = thumbnails.revision;
    if (index < 0) return;
    final request = ++_requests;
    unawaited(
      thumbnails.image(index).then((image) {
        // Frames decoded out of order never replace a later one.
        if (!mounted || image == null || request < _shown) {
          image?.dispose();
          return;
        }
        setState(() {
          _image?.dispose();
          _image = image;
          _shown = request;
        });
      }),
    );
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: widget.width,
    height: widget.width / widget.thumbnails.aspectRatio,
    child: switch (_image) {
      final ui.Image image => RawImage(
        image: image,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
      ),
      null => const ColoredBox(color: Colors.black45),
    },
  );
}

/// A thumbnail and, unless [showTime] is off, the time it shows.
class SeekPreviewCard extends StatelessWidget {
  const SeekPreviewCard({
    super.key,
    required this.thumbnails,
    required this.position,
    required this.width,
    this.showTime = true,
  });

  final SeekThumbnails thumbnails;
  final Duration position;
  final double width;
  final bool showTime;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.78),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: Colors.white24),
    ),
    child: Padding(
      padding: const EdgeInsets.all(3),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: SeekThumbnailImage(
              thumbnails: thumbnails,
              position: position,
              width: width - 6,
            ),
          ),
          if (showTime)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 3),
              child: Text(
                playerClock(position),
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// Wraps the seek bar and, while [target] is set, shows the thumbnail
/// nearest to it above that point of the bar.
class SeekBarPreview extends StatefulWidget {
  const SeekBarPreview({
    super.key,
    required this.thumbnails,
    required this.target,
    required this.duration,
    required this.child,
    this.television = false,
  });

  final SeekThumbnails thumbnails;

  /// Where the viewer is seeking to, or null while not seeking.
  final Duration? target;
  final Duration duration;
  final bool television;

  /// The seek bar, a [Slider] with the default track.
  final Widget child;

  @override
  State<SeekBarPreview> createState() => _SeekBarPreviewState();
}

class _SeekBarPreviewState extends State<SeekBarPreview> {
  @override
  void initState() {
    super.initState();
    if (widget.target != null) _prepare();
  }

  @override
  void didUpdateWidget(SeekBarPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.target != null && oldWidget.target == null) _prepare();
  }

  /// Fetches the thumbnails if seeking starts before they were due; after
  /// the build, as fetching may notify listeners.
  void _prepare() => scheduleMicrotask(() {
    if (mounted) unawaited(widget.thumbnails.prepare());
  });

  /// Where the default slider track starts and ends inside the bar.
  static double _trackInset(BuildContext context) {
    final theme = SliderTheme.of(context);
    if (theme.padding != null) return 0;
    final thumb = (theme.thumbShape ?? const RoundSliderThumbShape())
        .getPreferredSize(true, false)
        .width;
    final overlay = (theme.overlayShape ?? const RoundSliderOverlayShape())
        .getPreferredSize(true, false)
        .width;
    return math.max(thumb, overlay) / 2;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.thumbnails,
    // The bar keeps its place in the tree, so a drag is never interrupted
    // when the preview appears.
    builder: (context, bar) => LayoutBuilder(
      builder: (context, constraints) {
        final target = widget.target;
        final total = widget.duration.inMilliseconds;
        final width = constraints.maxWidth;
        final show =
            target != null &&
            total > 0 &&
            width.isFinite &&
            widget.thumbnails.available;
        Widget? preview;
        if (show) {
          final inset = _trackInset(context);
          final fraction = (target.inMilliseconds / total).clamp(0.0, 1.0);
          final x = inset + fraction * math.max(0.0, width - inset * 2);
          final cardWidth = seekPreviewWidth(
            context,
            television: widget.television,
          );
          preview = Positioned(
            left: (x - cardWidth / 2).clamp(
              0.0,
              math.max(0.0, width - cardWidth),
            ),
            top: 0,
            width: cardWidth,
            child: IgnorePointer(
              child: FractionalTranslation(
                translation: const Offset(0, -1),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: SeekPreviewCard(
                    thumbnails: widget.thumbnails,
                    position: target,
                    width: cardWidth,
                  ),
                ),
              ),
            ),
          );
        }
        return Stack(clipBehavior: Clip.none, children: [bar!, ?preview]);
      },
    ),
    child: widget.child,
  );
}

/// The thumbnail above the time while a phone swipe seeks. Empty until the
/// thumbnails are ready.
class SwipeSeekPreview extends StatefulWidget {
  const SwipeSeekPreview({
    super.key,
    required this.thumbnails,
    required this.position,
  });

  final SeekThumbnails thumbnails;
  final Duration position;

  @override
  State<SwipeSeekPreview> createState() => _SwipeSeekPreviewState();
}

class _SwipeSeekPreviewState extends State<SwipeSeekPreview> {
  @override
  void initState() {
    super.initState();
    scheduleMicrotask(() {
      if (mounted) unawaited(widget.thumbnails.prepare());
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.thumbnails,
    builder: (context, _) => widget.thumbnails.available
        ? Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: SeekPreviewCard(
              thumbnails: widget.thumbnails,
              position: widget.position,
              width: seekPreviewWidth(context),
              showTime: false,
            ),
          )
        : const SizedBox.shrink(),
  );
}

/// The 「进度条缩略图」 switch of the playback settings.
class SeekThumbnailSwitch extends StatefulWidget {
  const SeekThumbnailSwitch({super.key, this.settings});

  /// The app's settings if null.
  final SeekThumbnailSettings? settings;

  @override
  State<SeekThumbnailSwitch> createState() => _SeekThumbnailSwitchState();
}

class _SeekThumbnailSwitchState extends State<SeekThumbnailSwitch> {
  SeekThumbnailSettings get _settings =>
      widget.settings ?? SeekThumbnailSettings.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_settings.load());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _settings,
    builder: (context, _) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('进度条缩略图'),
      subtitle: const Text('拖动进度条或快进快退时预览画面，需要 Emby 媒体库已生成视频预览缩略图'),
      value: _settings.enabled,
      onChanged: (enabled) => unawaited(_settings.setEnabled(enabled)),
    ),
  );
}
