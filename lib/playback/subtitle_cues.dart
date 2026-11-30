/// Parses SRT, WebVTT and ASS/SSA text into timed lines for the subtitle
/// timeline. Styling, positioning and karaoke tags are dropped.
library;

class SubtitleCue {
  const SubtitleCue({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;

  /// Plain text; lines are separated by `\n`.
  final String text;

  @override
  bool operator ==(Object other) =>
      other is SubtitleCue &&
      other.start == start &&
      other.end == end &&
      other.text == text;

  @override
  int get hashCode => Object.hash(start, end, text);

  @override
  String toString() => 'SubtitleCue($start → $end, $text)';
}

/// Subtitle codecs that are images; Emby cannot turn them into text.
const imageSubtitleCodecs = {
  'pgs',
  'pgssub',
  'hdmv_pgs_subtitle',
  'dvdsub',
  'dvd_subtitle',
  'vobsub',
  'dvbsub',
  'dvb_subtitle',
  'xsub',
};

bool isTextSubtitleCodec(String? codec) =>
    !imageSubtitleCodecs.contains(codec?.toLowerCase());

/// Parses [source], detecting the format from its content.
List<SubtitleCue> parseSubtitles(String source) {
  final text = source.replaceFirst('﻿', '').replaceAll('\r\n', '\n');
  final trimmed = text.trimLeft();
  final List<SubtitleCue> cues;
  if (trimmed.startsWith('WEBVTT')) {
    cues = _parseTimedBlocks(trimmed, vtt: true);
  } else if (RegExp(
    r'^\s*\[(?:Script Info|Events|V4\+? Styles)\]',
    multiLine: true,
    caseSensitive: false,
  ).hasMatch(trimmed)) {
    cues = _parseAss(trimmed);
  } else {
    cues = _parseTimedBlocks(trimmed, vtt: false);
  }
  return _normalize(cues);
}

final _timing = RegExp(
  r'((?:\d+:)?\d{1,2}:\d{2}[.,]\d{1,3})\s*-->\s*((?:\d+:)?\d{1,2}:\d{2}[.,]\d{1,3})',
);

/// SRT and WebVTT share the `start --> end` block layout.
List<SubtitleCue> _parseTimedBlocks(String text, {required bool vtt}) {
  final cues = <SubtitleCue>[];
  for (final block in text.split(RegExp(r'\n[ \t]*\n'))) {
    final lines = block.split('\n');
    final timingLine = lines.indexWhere(_timing.hasMatch);
    if (timingLine < 0) continue;
    if (vtt) {
      final head = lines.first.trimLeft();
      if (head.startsWith('NOTE') ||
          head.startsWith('STYLE') ||
          head.startsWith('REGION')) {
        continue;
      }
    }
    final match = _timing.firstMatch(lines[timingLine])!;
    final start = _clock(match.group(1)!);
    final end = _clock(match.group(2)!);
    if (start == null || end == null) continue;
    final body = lines
        .skip(timingLine + 1)
        .map(vtt ? _stripVttTags : _stripSrtTags)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
    cues.add(SubtitleCue(start: start, end: end, text: body));
  }
  return cues;
}

/// Parses `[hh:]mm:ss[.,]fff`.
Duration? _clock(String value) {
  final parts = value.replaceAll(',', '.').split(':');
  if (parts.length < 2 || parts.length > 3) return null;
  final hours = parts.length == 3 ? int.tryParse(parts[0]) : 0;
  final minutes = int.tryParse(parts[parts.length - 2]);
  final secondParts = parts.last.split('.');
  final seconds = int.tryParse(secondParts[0]);
  final fraction = secondParts.length > 1 ? secondParts[1] : '0';
  final millis = int.tryParse(fraction.padRight(3, '0').substring(0, 3));
  if (hours == null || minutes == null || seconds == null || millis == null) {
    return null;
  }
  return Duration(
    hours: hours,
    minutes: minutes,
    seconds: seconds,
    milliseconds: millis,
  );
}

String _stripSrtTags(String line) => line
    .replaceAll(RegExp(r'<[^>]*>'), '')
    .replaceAll(RegExp(r'\{\\[^}]*\}'), '')
    .replaceAll(RegExp(r'\{[^}]*\}'), '');

String _stripVttTags(String line) =>
    _decodeEntities(line.replaceAll(RegExp(r'<[^>]*>'), ''));

String _decodeEntities(String text) => text
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&lrm;', '')
    .replaceAll('&rlm;', '')
    .replaceAll('&amp;', '&');

List<SubtitleCue> _parseAss(String text) {
  final cues = <SubtitleCue>[];
  var inEvents = false;
  var fields = const [
    'layer',
    'start',
    'end',
    'style',
    'name',
    'marginl',
    'marginr',
    'marginv',
    'effect',
    'text',
  ];
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      inEvents = line.toLowerCase() == '[events]';
      continue;
    }
    if (!inEvents) continue;
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    final kind = line.substring(0, colon).trim().toLowerCase();
    final value = line.substring(colon + 1);
    if (kind == 'format') {
      fields = value
          .split(',')
          .map((field) => field.trim().toLowerCase())
          .toList();
      continue;
    }
    if (kind != 'dialogue') continue;
    final textField = fields.indexOf('text');
    final startField = fields.indexOf('start');
    final endField = fields.indexOf('end');
    if (textField < 0 || startField < 0 || endField < 0) continue;
    // Text is the last field and may contain commas.
    final values = <String>[];
    var rest = value;
    for (var index = 0; index < fields.length - 1; index++) {
      final comma = rest.indexOf(',');
      if (comma < 0) break;
      values.add(rest.substring(0, comma));
      rest = rest.substring(comma + 1);
    }
    values.add(rest);
    if (values.length != fields.length) continue;
    final start = _clock(values[startField].trim());
    final end = _clock(values[endField].trim());
    if (start == null || end == null) continue;
    // Vector drawings (\p1 and up) are shapes, not dialogue.
    if (RegExp(r'\{[^}]*\\p[1-9]').hasMatch(values[textField])) continue;
    final body = values[textField]
        .replaceAll(RegExp(r'\{[^}]*\}'), '')
        .replaceAll(RegExp(r'\\[Nn]'), '\n')
        .replaceAll(r'\h', ' ')
        .split('\n')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .join('\n');
    cues.add(SubtitleCue(start: start, end: end, text: body));
  }
  return cues;
}

/// Sorts cues, drops empty ones and merges duplicates that ASS layers and
/// effects produce.
List<SubtitleCue> _normalize(List<SubtitleCue> cues) {
  final seen = <SubtitleCue>{};
  final result = [
    for (final cue in cues)
      if (cue.text.isNotEmpty && cue.end >= cue.start && seen.add(cue)) cue,
  ]..sort((a, b) => a.start.compareTo(b.start));
  return List.unmodifiable(result);
}

/// The cue to highlight at [time]: the last cue that has started, so the
/// list keeps its place in gaps between lines. -1 before the first cue.
int cueIndexAt(List<SubtitleCue> cues, Duration time) {
  var low = 0;
  var high = cues.length - 1;
  var found = -1;
  while (low <= high) {
    final middle = (low + high) >> 1;
    if (cues[middle].start <= time) {
      found = middle;
      low = middle + 1;
    } else {
      high = middle - 1;
    }
  }
  return found;
}

/// Indexes of cues whose text contains [query], ignoring case and spaces.
List<int> searchCues(List<SubtitleCue> cues, String query) {
  final needle = query.replaceAll(RegExp(r'\s+'), '').toLowerCase();
  if (needle.isEmpty) return [for (var i = 0; i < cues.length; i++) i];
  return [
    for (var i = 0; i < cues.length; i++)
      if (cues[i].text
          .replaceAll(RegExp(r'\s+'), '')
          .toLowerCase()
          .contains(needle))
        i,
  ];
}
