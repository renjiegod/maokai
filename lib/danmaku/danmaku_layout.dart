import 'dart:math' as math;

import 'danmaku_comment.dart';

/// Where and how comments are laid out. Sizes are logical pixels of the
/// video rectangle.
class DanmakuLayoutOptions {
  const DanmakuLayoutOptions({
    required this.width,
    required this.height,
    required this.lineHeight,
    this.area = 0.5,
    this.maxOnScreen = 30,
    this.preventOverlap = true,
    this.scrollDuration = const Duration(seconds: 8),
    this.fixedDuration = const Duration(seconds: 4),
    this.gap = 16,
  });

  final double width;
  final double height;
  final double lineHeight;

  /// The share of [height] that scrolling and top comments use.
  final double area;
  final int maxOnScreen;

  /// Drops comments that would cover others instead of overlapping them.
  final bool preventOverlap;

  /// How long a scrolling comment takes to cross the screen.
  final Duration scrollDuration;

  /// How long a top or bottom comment stays.
  final Duration fixedDuration;

  /// The space kept between comments in a lane.
  final double gap;

  int get laneCount => width <= 0 || height <= 0 || lineHeight <= 0
      ? 0
      : math.max(1, (height * area / lineHeight).floor());

  bool _sameGeometry(DanmakuLayoutOptions other) =>
      width == other.width &&
      height == other.height &&
      lineHeight == other.lineHeight &&
      area == other.area;
}

/// A comment on screen.
class DanmakuItem<T> {
  DanmakuItem._({
    required this.comment,
    required this.start,
    required this.end,
    required this.width,
    required this.lane,
    required this.y,
    required this.velocity,
    required this.payload,
  });

  final DanmakuComment comment;
  final Duration start;
  final Duration end;
  final double width;
  final int lane;

  /// The top edge in the video rectangle.
  final double y;

  /// Pixels per second to the left; 0 for top and bottom comments.
  final double velocity;

  /// What the renderer drew the text into, e.g. a laid-out paragraph.
  final T payload;

  /// The left edge at [now] on a screen [screenWidth] wide.
  double x(Duration now, double screenWidth) => velocity == 0
      ? (screenWidth - width) / 2
      : screenWidth - (now - start).inMicroseconds / 1e6 * velocity;
}

typedef DanmakuPrepare<T> = ({double width, T payload}) Function(
  DanmakuComment comment,
);

/// Assigns comments to lanes as time advances. It is driven by media time
/// only, so pausing stops it, seeking restarts it and playback speed scales
/// it. The renderer supplies [prepare] to lay text out once per comment and
/// [release] to drop it when the comment leaves.
class DanmakuLayout<T> {
  DanmakuLayout({required this.prepare, required this.release});

  /// A jump longer than this between two updates counts as a seek.
  static const jumpThreshold = Duration(milliseconds: 1500);

  final DanmakuPrepare<T> prepare;
  final void Function(T payload) release;

  final active = <DanmakuItem<T>>[];
  DanmakuLayoutOptions? _options;
  List<DanmakuComment> _comments = const [];
  int _cursor = 0;
  Duration? _time;
  var _scroll = <DanmakuItem<T>?>[];
  var _top = <DanmakuItem<T>?>[];
  var _bottom = <DanmakuItem<T>?>[];

  /// Comments skipped because the screen was full.
  int dropped = 0;

  Duration? get time => _time;
  DanmakuLayoutOptions? get options => _options;

  /// Replaces the comments, which must be sorted by time.
  void setComments(List<DanmakuComment> comments) {
    _comments = comments;
    final time = _time;
    clear();
    if (time != null) seek(time);
  }

  void configure(DanmakuLayoutOptions options) {
    final previous = _options;
    _options = options;
    if (previous != null && previous._sameGeometry(options)) return;
    clear();
    final time = _time;
    if (time != null) seek(time);
  }

  /// Removes everything from the screen.
  void clear() {
    for (final item in active) {
      release(item.payload);
    }
    active.clear();
    final lanes = _options?.laneCount ?? 0;
    _scroll = List.filled(lanes, null, growable: false);
    _top = List.filled(lanes, null, growable: false);
    _bottom = List.filled(lanes, null, growable: false);
  }

  /// Starts again at [time] with an empty screen.
  void seek(Duration time) {
    clear();
    _time = time;
    var low = 0;
    var high = _comments.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_comments[middle].time < time) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    _cursor = low;
  }

  /// Moves to [time]: comments that ended leave, comments that started
  /// since the last update enter if there is room.
  void advance(Duration time) {
    final previous = _time;
    if (previous == null ||
        time < previous ||
        time - previous > jumpThreshold) {
      seek(time);
      return;
    }
    _time = time;
    active.removeWhere((item) {
      if (item.end > time) return false;
      release(item.payload);
      return true;
    });
    while (_cursor < _comments.length && _comments[_cursor].time <= time) {
      _place(_comments[_cursor], time);
      _cursor++;
    }
  }

  void _place(DanmakuComment comment, Duration now) {
    final options = _options;
    if (options == null ||
        options.laneCount == 0 ||
        active.length >= options.maxOnScreen) {
      dropped++;
      return;
    }
    final item = switch (comment.mode) {
      DanmakuMode.scroll => _placeScrolling(comment, now, options),
      DanmakuMode.top => _placeFixed(comment, now, options, _top, top: true),
      DanmakuMode.bottom => _placeFixed(
        comment,
        now,
        options,
        _bottom,
        top: false,
      ),
    };
    if (item == null) {
      dropped++;
    } else {
      active.add(item);
    }
  }

  double _tail(DanmakuItem<T> item, Duration now, double width) =>
      item.x(now, width) + item.width;

  DanmakuItem<T>? _placeScrolling(
    DanmakuComment comment,
    Duration now,
    DanmakuLayoutOptions options,
  ) {
    final width = options.width;
    // Lanes whose last comment has fully entered; cheap, before layout.
    final open = [
      for (var lane = 0; lane < _scroll.length; lane++)
        if (_scroll[lane] case final last
            when last == null ||
                last.end <= now ||
                _tail(last, now, width) <= width - options.gap)
          lane,
    ];
    if (open.isEmpty && options.preventOverlap) return null;
    final prepared = prepare(comment);
    final seconds = options.scrollDuration.inMicroseconds / 1e6;
    final velocity = (width + prepared.width) / seconds;
    final start = comment.time;
    final head = width - (now - start).inMicroseconds / 1e6 * velocity;
    int? chosen;
    for (final lane in open) {
      final last = _scroll[lane];
      if (last == null || last.end <= now) {
        chosen = lane;
        break;
      }
      // The new comment must not reach the last one, which is slower when
      // shorter, before that one has left the screen.
      final catchUp = (last.end - start).inMicroseconds / 1e6 * velocity;
      if (_tail(last, now, width) + options.gap <= head && catchUp <= width) {
        chosen = lane;
        break;
      }
    }
    if (chosen == null && !options.preventOverlap) {
      // Overlap where the last comment has moved furthest.
      var best = 0;
      var bestTail = double.infinity;
      for (var lane = 0; lane < _scroll.length; lane++) {
        final last = _scroll[lane];
        final tail = last == null
            ? double.negativeInfinity
            : _tail(last, now, width);
        if (tail < bestTail) {
          bestTail = tail;
          best = lane;
        }
      }
      chosen = best;
    }
    if (chosen == null) {
      release(prepared.payload);
      return null;
    }
    final item = DanmakuItem<T>._(
      comment: comment,
      start: start,
      end: start + options.scrollDuration,
      width: prepared.width,
      lane: chosen,
      y: chosen * options.lineHeight,
      velocity: velocity,
      payload: prepared.payload,
    );
    _scroll[chosen] = item;
    return item;
  }

  DanmakuItem<T>? _placeFixed(
    DanmakuComment comment,
    Duration now,
    DanmakuLayoutOptions options,
    List<DanmakuItem<T>?> lanes, {
    required bool top,
  }) {
    int? chosen;
    for (var lane = 0; lane < lanes.length; lane++) {
      final last = lanes[lane];
      if (last == null || last.end <= now) {
        chosen = lane;
        break;
      }
    }
    if (chosen == null) {
      if (options.preventOverlap) return null;
      var earliest = 0;
      for (var lane = 1; lane < lanes.length; lane++) {
        if (lanes[lane]!.end < lanes[earliest]!.end) earliest = lane;
      }
      chosen = earliest;
    }
    final prepared = prepare(comment);
    final item = DanmakuItem<T>._(
      comment: comment,
      start: comment.time,
      end: comment.time + options.fixedDuration,
      width: prepared.width,
      lane: chosen,
      y: top
          ? chosen * options.lineHeight
          : options.height - (chosen + 1) * options.lineHeight,
      velocity: 0,
      payload: prepared.payload,
    );
    lanes[chosen] = item;
    return item;
  }
}

/// Media time between player updates: it runs on the wall clock at the
/// playback rate while playing, and follows the player's reports.
class DanmakuClock {
  DanmakuClock([Stopwatch? watch]) : _watch = watch ?? (Stopwatch()..start());

  /// A difference beyond this from the player counts as a seek.
  static const seekDrift = Duration(milliseconds: 1500);

  final Stopwatch _watch;
  Duration _anchor = Duration.zero;
  int _anchorMicros = 0;
  double _rate = 1;
  bool _playing = false;

  bool get playing => _playing;

  Duration now() {
    if (!_playing) return _anchor;
    final elapsed = _watch.elapsedMicroseconds - _anchorMicros;
    return _anchor + Duration(microseconds: (elapsed * _rate).round());
  }

  /// Takes a report of the player's [position]; [fresh] when it is a new
  /// report rather than a repeat. Returns whether the time jumped, e.g.
  /// after a seek, so that the screen restarts.
  bool sync(
    Duration position, {
    required bool playing,
    required double rate,
    bool fresh = true,
  }) {
    final predicted = now();
    final drift = position - predicted;
    final jumped = drift.abs() > seekDrift;
    final Duration next;
    if (jumped || !playing || !_playing) {
      next = position;
    } else if (fresh) {
      // Ease towards the report instead of jumping on every update.
      next = predicted + drift * 0.25;
    } else {
      next = predicted;
    }
    _anchor = next;
    _anchorMicros = _watch.elapsedMicroseconds;
    _rate = rate <= 0 ? 1 : rate;
    _playing = playing;
    return jumped;
  }
}
