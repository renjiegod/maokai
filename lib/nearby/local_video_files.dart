import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../emby/emby.dart';
import '../storage/storage_models.dart';
import '../storage/stream_server.dart';
import 'share_entries.dart';

typedef ChooseMediaFolder = Future<int?> Function(
  List<({int id, String path})> folders,
);

/// The platform picker grants read access to a folder or selected files.
class LocalVideoFiles {
  static const _channel = MethodChannel('maokai/local_video_files');
  final _session = const Uuid().v4();

  Map<String, Object> get _arguments => {
    'session': _session,
    'extensions': sharedMediaExtensions.toList(),
  };

  Future<SharedFolder?> pickFiles() async {
    final files = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'pick',
      {..._arguments, 'extensions': videoExtensions.toList()},
    );
    if (files == null) return null;
    final videos = <SharedFile>[];
    for (final file in files) {
      final name = file['name'] as String;
      if (Platform.isAndroid) {
        videos.add(
          SharedFile(
            name,
            _DocumentSource(_session, file['id'] as int, file['length'] as int),
          ),
        );
      } else {
        final selected = File(file['path'] as String);
        try {
          videos.add(
            SharedFile(name, LocalShareFile(selected, await selected.length())),
          );
        } on FileSystemException {
          // A selected file may have moved or been deleted.
        }
      }
    }
    final entries = sharedChildren(videos).values.toList();
    if (entries.isEmpty) {
      throw const StorageException(
        EmbyErrorKind.invalidInput,
        '没有可共享的视频。请选择已保存到本机的视频文件。',
      );
    }
    return SharedFolder('所选视频', () async => entries);
  }

  Future<SharedFolder?> pickFolder(ChooseMediaFolder choose) async {
    final Map<Object?, Object?>? folder;
    try {
      folder = await _channel.invokeMapMethod<Object?, Object?>(
        'pickFolder',
        _arguments,
      );
    } on PlatformException catch (error) {
      if (!Platform.isAndroid || error.code != 'no_folder_picker') rethrow;
      return _pickMediaFolder(choose);
    }
    if (folder == null) return null;
    if (Platform.isAndroid) {
      return _documentFolder(folder['name'] as String, null);
    }
    return shareLocalFolder(folder['path'] as String);
  }

  Future<SharedFolder?> _pickMediaFolder(ChooseMediaFolder choose) async {
    final choices = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'mediaFolders',
      _arguments,
    );
    if (choices == null) return null;
    if (choices.isEmpty) {
      throw const StorageException(EmbyErrorKind.notFound, '找不到含有本机视频的文件夹。');
    }
    final id = await choose([
      for (final folder in choices)
        (id: folder['id'] as int, path: folder['path'] as String),
    ]);
    if (id == null) return null;
    final folder = await _channel.invokeMapMethod<Object?, Object?>(
      'selectMediaFolder',
      {..._arguments, 'id': id},
    );
    return _documentFolder(folder!['name'] as String, null);
  }

  SharedFolder _documentFolder(String name, String? key) =>
      SharedFolder(name, () => _listDocuments(key));

  Future<List<SharedEntry>> _listDocuments(String? key) async {
    try {
      final entries = await _channel.invokeListMethod<Map<Object?, Object?>>(
        'listFolder',
        {'session': _session, 'key': key},
      );
      return [
        for (final entry in entries ?? const [])
          if (entry['directory'] == true)
            _documentFolder(entry['name'] as String, entry['key'] as String)
          else
            SharedFile(
              entry['name'] as String,
              _FolderDocumentSource(
                _session,
                entry['key'] as String,
                entry['length'] as int?,
              ),
            ),
      ];
    } on PlatformException catch (error) {
      throw StorageException(
        EmbyErrorKind.notFound,
        error.message ?? '无法读取共享文件夹。',
      );
    }
  }

  Future<void> keepAwake() async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('keepAwake', {'session': _session});
    }
  }

  Future<void> close() async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('close', {'session': _session});
    }
  }
}

class _DocumentSource implements StreamSource {
  const _DocumentSource(this.session, this.id, this.length);

  final String session;
  final int id;
  @override
  final int length;

  @override
  Future<Stream<List<int>>> open(int start, int? end) async =>
      _readDocument(session, id, start, end ?? length - 1);
}

class _FolderDocumentSource implements StreamSource {
  const _FolderDocumentSource(this.session, this.key, this.length);

  final String session;
  final String key;
  @override
  final int? length;

  @override
  Future<Stream<List<int>>> open(int start, int? end) async {
    try {
      final file = await LocalVideoFiles._channel
          .invokeMapMethod<Object?, Object?>('openFolderFile', {
            'session': session,
            'key': key,
          });
      final id = file!['id'] as int;
      final size = file['length'] as int;
      final last = end ?? size - 1;
      if (start >= size || last >= size) {
        await _closeDocument(session, id);
        throw const StorageException(EmbyErrorKind.notFound, '共享视频已更改。');
      }
      return _readAndCloseDocument(session, id, start, last);
    } on PlatformException catch (error) {
      throw StorageException(
        EmbyErrorKind.notFound,
        error.message ?? '共享视频已不可用。',
      );
    }
  }
}

Stream<List<int>> _readAndCloseDocument(
  String session,
  int id,
  int start,
  int end,
) async* {
  try {
    yield* _readDocument(session, id, start, end);
  } finally {
    await _closeDocument(session, id);
  }
}

Future<void> _closeDocument(String session, int id) => LocalVideoFiles._channel
    .invokeMethod<void>('closeFile', {'session': session, 'id': id});

Stream<List<int>> _readDocument(
  String session,
  int id,
  int start,
  int end,
) async* {
  var offset = start;
  while (offset <= end) {
    final bytes = await LocalVideoFiles._channel.invokeMethod<Uint8List>(
      'read',
      {
        'session': session,
        'id': id,
        'offset': offset,
        'count': min(end - offset + 1, 256 * 1024),
      },
    );
    if (bytes == null || bytes.isEmpty) {
      throw const StorageException(EmbyErrorKind.notFound, '共享视频已不可用。');
    }
    yield bytes;
    offset += bytes.length;
  }
}
