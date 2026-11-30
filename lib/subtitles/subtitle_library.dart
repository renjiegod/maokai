import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../playback/subtitle_cues.dart';
import 'subtitle_file.dart';

/// A downloaded subtitle kept for an item.
class SavedSubtitle {
  const SavedSubtitle({
    required this.id,
    required this.file,
    required this.name,
    required this.format,
    required this.provider,
    required this.addedAt,
    this.origin,
    this.offset = Duration.zero,
    this.preferred = false,
  });

  factory SavedSubtitle.fromJson(Map<String, Object?> json) => SavedSubtitle(
    id: json['id'] as String,
    file: json['file'] as String,
    name: json['name'] is String ? json['name'] as String : '字幕',
    format: json['format'] is String ? json['format'] as String : 'srt',
    provider: json['provider'] is String ? json['provider'] as String : '',
    origin: json['origin'] is String ? json['origin'] as String : null,
    offset: Duration(milliseconds: (json['offsetMs'] as num?)?.toInt() ?? 0),
    preferred: json['preferred'] == true,
    addedAt:
        DateTime.tryParse(json['addedAt'] as String? ?? '') ?? DateTime(2000),
  );

  final String id;

  /// The file name in the item's folder.
  final String file;
  final String name;
  final String format;

  /// The provider ID it came from.
  final String provider;

  /// Where it was downloaded from, if a public address.
  final String? origin;

  /// Positive shows the subtitle later.
  final Duration offset;

  /// Attached by itself the next time the item plays.
  final bool preferred;
  final DateTime addedAt;

  SavedSubtitle copyWith({Duration? offset, bool? preferred}) => SavedSubtitle(
    id: id,
    file: file,
    name: name,
    format: format,
    provider: provider,
    origin: origin,
    offset: offset ?? this.offset,
    preferred: preferred ?? this.preferred,
    addedAt: addedAt,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'file': file,
    'name': name,
    'format': format,
    'provider': provider,
    'origin': ?origin,
    'offsetMs': offset.inMilliseconds,
    'preferred': preferred,
    'addedAt': addedAt.toIso8601String(),
  };
}

/// Downloaded subtitles on this device, in
/// `online_subtitles/<serverKey>-<itemId>/` under the app support folder,
/// each folder with an `index.json`.
class OnlineSubtitleLibrary {
  OnlineSubtitleLibrary({Future<Directory> Function()? root})
    : _root = root ?? _defaultRoot;

  static Future<Directory> _defaultRoot() async => Directory(
    '${(await getApplicationSupportDirectory()).path}'
    '${Platform.pathSeparator}online_subtitles',
  );

  final Future<Directory> Function() _root;
  Future<void> _lastWrite = Future.value();

  static String _safe(String value) {
    final cleaned = value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (cleaned.isNotEmpty && cleaned.length <= 48 && cleaned == value) {
      return cleaned;
    }
    return sha1.convert(utf8.encode(value)).toString().substring(0, 20);
  }

  Future<Directory> folder(String serverKey, String itemId) async {
    final root = await _root();
    return Directory(
      '${root.path}${Platform.pathSeparator}'
      '${_safe(serverKey)}-${_safe(itemId)}',
    );
  }

  File _index(Directory folder) =>
      File('${folder.path}${Platform.pathSeparator}index.json');

  File fileOf(Directory folder, String name) =>
      File('${folder.path}${Platform.pathSeparator}$name');

  Future<List<SavedSubtitle>> list(String serverKey, String itemId) async {
    final index = _index(await folder(serverKey, itemId));
    if (!await index.exists()) return const [];
    try {
      final decoded = jsonDecode(await index.readAsString());
      final entries = decoded is Map ? decoded['entries'] : null;
      if (entries is! List) return const [];
      return [
        for (final entry in entries.whereType<Map<String, Object?>>())
          if (entry['id'] is String && entry['file'] is String)
            SavedSubtitle.fromJson(entry),
      ];
    } on FormatException {
      return const [];
    }
  }

  /// Runs index changes one after another.
  Future<T> _write<T>(Future<T> Function() task) {
    final result = _lastWrite.then((_) => task());
    _lastWrite = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _store(Directory folder, List<SavedSubtitle> entries) async {
    if (entries.isEmpty) {
      if (await folder.exists()) await folder.delete(recursive: true);
      return;
    }
    await folder.create(recursive: true);
    final index = _index(folder);
    final temporary = File('${index.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'version': 1,
        'entries': [for (final entry in entries) entry.toJson()],
      }),
      flush: true,
    );
    await temporary.rename(index.path);
  }

  Future<SavedSubtitle> save(
    String serverKey,
    String itemId,
    SubtitleFile subtitle, {
    required String provider,
    String? origin,
  }) => _write(() async {
    final directory = await folder(serverKey, itemId);
    await directory.create(recursive: true);
    final id = const Uuid().v4().replaceAll('-', '').substring(0, 12);
    final entry = SavedSubtitle(
      id: id,
      file: '$id.${subtitle.format}',
      name: subtitle.name,
      format: subtitle.format,
      provider: provider,
      origin: origin,
      addedAt: DateTime.now(),
    );
    await fileOf(
      directory,
      entry.file,
    ).writeAsString(subtitle.text, flush: true);
    await _store(directory, [...await list(serverKey, itemId), entry]);
    return entry;
  });

  /// Saves a changed [entry]; a preferred one makes the others plain.
  Future<void> update(String serverKey, String itemId, SavedSubtitle entry) =>
      _write(() async {
        final directory = await folder(serverKey, itemId);
        await _store(directory, [
          for (final saved in await list(serverKey, itemId))
            if (saved.id == entry.id)
              entry
            else if (entry.preferred && saved.preferred)
              saved.copyWith(preferred: false)
            else
              saved,
        ]);
      });

  /// Removes [entry] and its files.
  Future<void> delete(String serverKey, String itemId, SavedSubtitle entry) =>
      _write(() async {
        final directory = await folder(serverKey, itemId);
        if (await directory.exists()) {
          await for (final file in directory.list()) {
            final name = file.uri.pathSegments.last;
            if (file is File && name.startsWith('${entry.id}.')) {
              await file.delete();
            }
          }
        }
        await _store(directory, [
          for (final saved in await list(serverKey, itemId))
            if (saved.id != entry.id) saved,
        ]);
      });

  Future<File> original(
    String serverKey,
    String itemId,
    SavedSubtitle entry,
  ) async => fileOf(await folder(serverKey, itemId), entry.file);

  /// A SubRip copy with [SavedSubtitle.offset] applied, for players that
  /// cannot delay subtitles themselves.
  Future<File> shifted(
    String serverKey,
    String itemId,
    SavedSubtitle entry,
  ) async {
    final directory = await folder(serverKey, itemId);
    final text = await fileOf(directory, entry.file).readAsString();
    final copy = fileOf(directory, '${entry.id}.shifted.srt');
    await copy.writeAsString(
      cuesToSrt(parseSubtitles(text), offset: entry.offset),
      flush: true,
    );
    return copy;
  }
}
