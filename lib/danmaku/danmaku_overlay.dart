import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../playback/playback_controller.dart';
import '../playback/player_engine.dart';
import 'danmaku_comment.dart';
import 'danmaku_layout.dart';
import 'danmaku_session.dart';

/// The part of [box] the picture covers, so that comments stay on the
/// video: letterboxed for [VideoFit.contain] and forced ratios, the whole
/// box when the picture fills it or its shape is unknown.
Rect danmakuVideoRect(Size box, {double? aspectRatio, VideoFit? fit}) {
  final full = Offset.zero & box;
  final ratio = fit?.aspectRatio ?? aspectRatio;
  if (fit == VideoFit.cover ||
      fit == VideoFit.fill ||
      ratio == null ||
      ratio <= 0 ||
      box.isEmpty) {
    return full;
  }
  final Size size = box.width / box.height > ratio
      ? Size(box.height * ratio, box.height)
      : Size(box.width, box.width / ratio);
  return Alignment.center.inscribe(size, full);
}

/// Scrolling, top and bottom comments over the video, driven by the
/// player's position: they stop while paused, restart after a seek and
/// follow the playback speed.
class DanmakuOverlay extends StatefulWidget {
  const DanmakuOverlay({
    super.key,
    required this.session,
    required this.player,
  });

  final DanmakuSession session;
  final PlaybackController player;

  @override
  State<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _DanmakuOverlayState extends State<DanmakuOverlay>
    with SingleTickerProviderStateMixin {
  static const _checkEvery = Duration(milliseconds: 250);

  late final Ticker _ticker = createTicker(_tick);
  final _texts = _TextCache();
  late final _layout = DanmakuLayout<_Text>(
    prepare: _texts.acquire,
    release: _texts.release,
  );
  final _repaint = _Repaint();
  final _clock = DanmakuClock();
  int _revision = -1;
  Duration _offset = Duration.zero;
  Duration _lastCheck = Duration.zero;
  Duration? _lastPosition;

  DanmakuSession get _session => widget.session;
  PlaybackController get _player => widget.player;

  @override
  void initState() {
    super.initState();
    _player.addListener(_onPlayer);
    _session.addListener(_onSession);
    _onSession();
    _onPlayer();
  }

  @override
  void didUpdateWidget(DanmakuOverlay old) {
    super.didUpdateWidget(old);
    if (old.player != widget.player) {
      old.player.removeListener(_onPlayer);
      widget.player.addListener(_onPlayer);
    }
    if (old.session != widget.session) {
      old.session.removeListener(_onSession);
      widget.session.addListener(_onSession);
      _revision = -1;
      _onSession();
    }
  }

  @override
  void dispose() {
    _player.removeListener(_onPlayer);
    _session.removeListener(_onSession);
    _ticker.dispose();
    _layout.clear();
    _texts.dispose();
    _repaint.dispose();
    super.dispose();
  }

  bool get _playing =>
      _player.snapshot.state == EngineState.playing && !_player.loading;

  double get _rate {
    final reported = _player.snapshot.speed;
    return reported > 0 ? reported : _player.rate;
  }

  Duration get _time => _clock.now() - _offset;

  void _onSession() {
    if (_session.revision != _revision) {
      _revision = _session.revision;
      _layout.setComments(_session.comments);
    }
    if (_session.offset != _offset) {
      _offset = _session.offset;
      _layout.seek(_time);
    }
    _updateTicker();
    _repaint.notify();
  }

  void _onPlayer() {
    final position = _player.position;
    final jumped = _clock.sync(
      position,
      playing: _playing,
      rate: _rate,
      fresh: position != _lastPosition,
    );
    _lastPosition = position;
    if (jumped) {
      _layout.seek(_time);
      _repaint.notify();
    }
    _updateTicker();
  }

  void _updateTicker() {
    final run =
        _session.enabled && _session.comments.isNotEmpty && _clock.playing;
    if (run && !_ticker.isActive) {
      _lastCheck = Duration.zero;
      _ticker.start();
    } else if (!run && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _tick(Duration elapsed) {
    if (elapsed - _lastCheck >= _checkEvery) {
      _lastCheck = elapsed;
      // Catches drifts that the player's own reports did not, e.g. a stall.
      final position = _player.position;
      if ((position - _clock.now()).abs() > DanmakuClock.seekDrift &&
          _clock.sync(position, playing: _playing, rate: _rate)) {
        _layout.seek(_time);
      }
    }
    _layout.advance(_time);
    _repaint.notify();
  }

  void _configure(Size size) {
    final settings = _session.settings;
    final fontSize = (size.height / 20).clamp(14.0, 30.0) * settings.fontScale;
    if (_texts.style(fontSize, settings.opacity)) {
      // Text laid out in the old style must go before the cache resets.
      _layout.clear();
      _texts.reset();
      final time = _layout.time;
      if (time != null) _layout.seek(time);
    }
    _layout.configure(
      DanmakuLayoutOptions(
        width: size.width,
        height: size.height,
        lineHeight: fontSize * 1.3,
        area: settings.area,
        maxOnScreen: settings.density.maxOnScreen,
        preventOverlap: settings.preventOverlap,
        scrollDuration: Duration(milliseconds: (8000 / settings.speed).round()),
        fixedDuration: Duration(milliseconds: (4000 / settings.speed).round()),
        gap: fontSize,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => ListenableBuilder(
      listenable: Listenable.merge([_session.store, _player]),
      builder: (context, _) {
        final video = _player.plan?.source.video;
        final width = video?.width;
        final height = video?.height;
        final rect = danmakuVideoRect(
          constraints.biggest,
          aspectRatio: width != null && height != null && height > 0
              ? width / height
              : null,
          fit: _player.fit,
        );
        _configure(rect.size);
        return Stack(
          children: [
            Positioned.fromRect(
              rect: rect,
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _DanmakuPainter(_layout, _repaint),
                  size: rect.size,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class _Repaint extends ChangeNotifier {
  void notify() => notifyListeners();
}

class _DanmakuPainter extends CustomPainter {
  _DanmakuPainter(this.layout, Listenable repaint) : super(repaint: repaint);

  final DanmakuLayout<_Text> layout;

  @override
  void paint(Canvas canvas, Size size) {
    final now = layout.time;
    final width = layout.options?.width;
    if (now == null || width == null) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (final item in layout.active) {
      canvas.drawParagraph(
        item.payload.paragraph,
        Offset(item.x(now, width), item.y),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DanmakuPainter old) => true;
}

class _Text {
  _Text(this.paragraph, this.width);

  final ui.Paragraph paragraph;
  final double width;
  int users = 0;
}

/// Laid-out comment text, shared by identical comments and kept for a
/// while after they leave, so busy scenes do not lay text out again.
class _TextCache {
  static const _keep = 160;

  final _entries = <String, _Text>{};
  double _fontSize = 0;
  double _opacity = 1;

  /// Sets the text style; returns whether it changed.
  bool style(double fontSize, double opacity) {
    if (fontSize == _fontSize && opacity == _opacity) return false;
    _fontSize = fontSize;
    _opacity = opacity;
    return true;
  }

  ({double width, _Text payload}) acquire(DanmakuComment comment) {
    final key = '${comment.color}|${comment.text}';
    final text = _entries.remove(key) ?? _build(comment);
    _entries[key] = text;
    text.users++;
    _trim();
    return (width: text.width, payload: text);
  }

  void release(_Text text) {
    text.users--;
  }

  _Text _build(DanmakuComment comment) {
    final color = Color(0xFF000000 | comment.color);
    final dark = color.computeLuminance() < 0.15;
    final outline = (dark ? Colors.white : Colors.black).withValues(
      alpha: _opacity * 0.85,
    );
    final text = comment.text.length > 80
        ? '${comment.text.substring(0, 80)}…'
        : comment.text;
    final builder = ui.ParagraphBuilder(ui.ParagraphStyle(maxLines: 1))
      ..pushStyle(
        ui.TextStyle(
          color: color.withValues(alpha: _opacity),
          fontSize: _fontSize,
          fontWeight: FontWeight.w600,
          shadows: [
            Shadow(color: outline, offset: const Offset(1, 1)),
            Shadow(color: outline, offset: const Offset(-1, -1)),
          ],
        ),
      )
      ..addText(text);
    final paragraph = builder.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
    return _Text(paragraph, paragraph.maxIntrinsicWidth.ceilToDouble());
  }

  void _trim() {
    if (_entries.length <= _keep) return;
    final unused = [
      for (final entry in _entries.entries)
        if (entry.value.users <= 0) entry.key,
    ];
    for (final key in unused.take(_entries.length - _keep)) {
      _entries.remove(key)!.paragraph.dispose();
    }
  }

  /// Drops every text; callers release all comments first.
  void reset() {
    for (final text in _entries.values) {
      text.paragraph.dispose();
    }
    _entries.clear();
  }

  void dispose() => reset();
}
