import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../emby/emby.dart';
import '../storage/storage_models.dart';
import '../storage/stream_server.dart';
import 'share_server.dart';

/// The native picker grants read access only to the files selected here.
class LocalVideoFiles {
  static const _channel = MethodChannel('maokai/local_video_files');
  final _session = const Uuid().v4();

  Future<List<SharedVideo>?> pick() async {
    final files = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'pick',
      {'session': _session, 'extensions': videoExtensions.toList()},
    );
    if (files == null) return null;
    final videos = <SharedVideo>[];
    for (final file in files) {
      final name = file['name'] as String;
      if (Platform.isAndroid) {
        videos.add((
          name: name,
          source: _DocumentSource(
            _session,
            file['id'] as int,
            file['length'] as int,
          ),
        ));
      } else {
        final selected = File(file['path'] as String);
        try {
          final length = await selected.length();
          videos.add((name: name, source: _FileSource(selected, length)));
        } on FileSystemException {
          // A selected file may have moved or been deleted.
        }
      }
    }
    return videos;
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

class _FileSource implements StreamSource {
  const _FileSource(this.file, this.length);

  final File file;
  @override
  final int length;

  @override
  Future<Stream<List<int>>> open(int start, int? end) async =>
      file.openRead(start, end == null ? null : end + 1);
}

class _DocumentSource implements StreamSource {
  const _DocumentSource(this.session, this.id, this.length);

  final String session;
  final int id;
  @override
  final int length;

  @override
  Future<Stream<List<int>>> open(int start, int? end) async =>
      _read(start, end ?? length - 1);

  Stream<List<int>> _read(int start, int end) async* {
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
}
