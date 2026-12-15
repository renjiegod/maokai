/// How a danmaku comment moves across the video.
enum DanmakuMode {
  /// Right to left across the screen.
  scroll,

  /// Centered near the top for a few seconds.
  top,

  /// Centered near the bottom for a few seconds.
  bottom,
}

class DanmakuComment {
  const DanmakuComment({
    required this.time,
    required this.text,
    this.mode = DanmakuMode.scroll,
    this.color = 0xFFFFFF,
  });

  /// When the comment appears, in media time.
  final Duration time;
  final String text;
  final DanmakuMode mode;

  /// RGB without alpha.
  final int color;
}

/// Reads the comments of a dandanplay `comment` response. Each has
/// `p` = "time,mode,color,user" and `m` = the text. Mode 1 scrolls, 4 is
/// bottom, 5 is top; reverse (6) is shown as a normal scrolling comment.
/// The result is sorted by time.
List<DanmakuComment> parseDandanComments(Object? json) {
  final list = json is Map ? json['comments'] : json;
  if (list is! List) return const [];
  final comments = <DanmakuComment>[];
  final spaces = RegExp(r'\s+');
  for (final entry in list) {
    if (entry is! Map) continue;
    final text = entry['m'];
    final p = entry['p'];
    if (text is! String || p is! String) continue;
    final trimmed = text.trim();
    if (trimmed.isEmpty) continue;
    final parts = p.split(',');
    final seconds = double.tryParse(parts.first);
    if (seconds == null || !seconds.isFinite || seconds < 0) continue;
    final mode = parts.length > 1 ? int.tryParse(parts[1]) : null;
    final color = parts.length > 2 ? int.tryParse(parts[2]) : null;
    comments.add(
      DanmakuComment(
        time: Duration(milliseconds: (seconds * 1000).round()),
        text: trimmed.replaceAll(spaces, ' '),
        mode: switch (mode) {
          4 => DanmakuMode.bottom,
          5 => DanmakuMode.top,
          _ => DanmakuMode.scroll,
        },
        color: (color ?? 0xFFFFFF) & 0xFFFFFF,
      ),
    );
  }
  comments.sort((a, b) => a.time.compareTo(b.time));
  return comments;
}

/// Splits the comma-separated block list of the settings, accepting
/// Chinese commas and line breaks too.
List<String> parseBlockWords(String raw) => [
  for (final word in raw.split(RegExp(r'[,，;；\n]')))
    if (word.trim().isNotEmpty) word.trim(),
];

/// The comments that contain none of [blockWords], ignoring case.
List<DanmakuComment> filterDanmaku(
  List<DanmakuComment> comments,
  List<String> blockWords,
) {
  final words = [
    for (final word in blockWords)
      if (word.trim().isNotEmpty) word.trim().toLowerCase(),
  ];
  if (words.isEmpty) return comments;
  return [
    for (final comment in comments)
      if (!words.any(comment.text.toLowerCase().contains)) comment,
  ];
}
