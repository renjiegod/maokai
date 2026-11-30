import 'dart:typed_data';

import '../playback/subtitle_cues.dart';
import 'text_encoding.dart';
import 'zip_reader.dart';

/// Largest subtitle download accepted, archives included.
const maxSubtitleBytes = 16 << 20;

/// Text subtitle formats the players can show.
const subtitleFormats = {'srt', 'ass', 'ssa', 'vtt'};

class SubtitleFileException implements Exception {
  const SubtitleFileException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A subtitle file as UTF-8 text.
class SubtitleFile {
  const SubtitleFile({
    required this.name,
    required this.format,
    required this.text,
    this.charset = SubtitleCharset.utf8,
  });

  final String name;

  /// srt, ass, ssa or vtt.
  final String format;
  final String text;

  /// The character set the download was in.
  final SubtitleCharset charset;
}

String? _extension(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return null;
  return name.substring(dot + 1).toLowerCase();
}

/// The format of subtitle [text], from its content or else [name].
String? subtitleFormatOf(String text, {String? name}) {
  final head = text.trimLeft();
  if (head.startsWith('WEBVTT')) return 'vtt';
  if (RegExp(r'^\[Script Info\]', caseSensitive: false).hasMatch(head) ||
      RegExp(r'^Dialogue:', multiLine: true).hasMatch(text)) {
    final extension = name == null ? null : _extension(name);
    return extension == 'ssa' ? 'ssa' : 'ass';
  }
  if (text.contains('-->')) return 'srt';
  final extension = name == null ? null : _extension(name);
  return subtitleFormats.contains(extension) ? extension : null;
}

bool _looksLikeHtml(Uint8List bytes, String? contentType) {
  if (contentType != null && contentType.toLowerCase().contains('html')) {
    return true;
  }
  final head = String.fromCharCodes(
    bytes.take(512).where((byte) => byte < 0x80),
  ).trimLeft().toLowerCase();
  return head.startsWith('<!doctype html') ||
      head.startsWith('<html') ||
      head.startsWith('<head') ||
      head.startsWith('<?xml') && head.contains('<html');
}

/// Turns downloaded bytes into a subtitle: unpacks the first subtitle in a
/// ZIP archive, refuses web pages, empty and unknown files, and converts
/// the text to UTF-8 from UTF-16, GBK, GB18030 or Big5.
SubtitleFile readSubtitleFile(
  Uint8List bytes, {
  required String name,
  String? contentType,
}) {
  if (bytes.isEmpty) throw const SubtitleFileException('下载的字幕是空文件。');
  if (bytes.length > maxSubtitleBytes) {
    throw const SubtitleFileException('字幕文件过大。');
  }
  var fileName = name;
  var data = bytes;
  if (isZip(bytes)) {
    try {
      final entry = readZipEntries(bytes)
          .where(
            (entry) =>
                !entry.isDirectory &&
                !entry.name.startsWith('__MACOSX/') &&
                subtitleFormats.contains(_extension(entry.name)),
          )
          .firstOrNull;
      if (entry == null) {
        throw const SubtitleFileException('压缩包里没有可用的文字字幕。');
      }
      data = extractZipEntry(bytes, entry, maxBytes: maxSubtitleBytes);
      fileName = entry.name.split('/').last;
    } on ZipFormatException catch (error) {
      throw SubtitleFileException(error.message);
    }
  } else if (_starts(bytes, 'Rar!') || _starts(bytes, '7z\xBC\xAF')) {
    throw const SubtitleFileException('暂不支持 RAR 和 7z 压缩包。');
  }
  if (data.isEmpty) throw const SubtitleFileException('下载的字幕是空文件。');
  if (_looksLikeHtml(data, isZip(bytes) ? null : contentType)) {
    throw const SubtitleFileException('服务器返回的是网页，而不是字幕文件。');
  }
  final decoded = decodeSubtitleBytes(data);
  final text = decoded.text.replaceFirst('﻿', '');
  final format = subtitleFormatOf(text, name: fileName);
  if (format == null) throw const SubtitleFileException('不是可识别的文字字幕。');
  if (parseSubtitles(text).isEmpty) {
    throw const SubtitleFileException('没有读到字幕内容。');
  }
  return SubtitleFile(
    name: fileName,
    format: format,
    text: text,
    charset: decoded.charset,
  );
}

bool _starts(Uint8List bytes, String magic) {
  if (bytes.length < magic.length) return false;
  for (var i = 0; i < magic.length; i++) {
    if (bytes[i] != magic.codeUnitAt(i)) return false;
  }
  return true;
}

String _srtTime(Duration time) {
  final value = time.isNegative ? Duration.zero : time;
  String two(int number) => number.toString().padLeft(2, '0');
  return '${two(value.inHours)}:${two(value.inMinutes.remainder(60))}:'
      '${two(value.inSeconds.remainder(60))},'
      '${value.inMilliseconds.remainder(1000).toString().padLeft(3, '0')}';
}

/// [cues] as SubRip, each moved by [offset]; cues that would end before
/// the start are dropped.
String cuesToSrt(List<SubtitleCue> cues, {Duration offset = Duration.zero}) {
  final out = StringBuffer();
  var number = 0;
  for (final cue in cues) {
    final end = cue.end + offset;
    if (end <= Duration.zero) continue;
    number++;
    out
      ..writeln(number)
      ..writeln('${_srtTime(cue.start + offset)} --> ${_srtTime(end)}')
      ..writeln(cue.text)
      ..writeln();
  }
  return out.toString();
}
