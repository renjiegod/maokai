import 'dart:io';

import 'package:path/path.dart' as p;

import '../emby/emby.dart';
import '../storage/storage_models.dart';
import '../storage/stream_server.dart';

sealed class SharedEntry {
  const SharedEntry(this.name);

  final String name;
}

class SharedFolder extends SharedEntry {
  const SharedFolder(super.name, this.list);

  final Future<List<SharedEntry>> Function() list;
}

class SharedFile extends SharedEntry {
  const SharedFile(super.name, this.source);

  final StreamSource source;
}

final sharedMediaExtensions = {...videoExtensions, ...subtitleExtensions};

/// Assigns paths within one directory, including for providers that allow two
/// documents with the same display name. Paths never contain native file IDs.
Map<String, SharedEntry> sharedChildren(Iterable<SharedEntry> entries) {
  final children = <String, SharedEntry>{};
  for (final entry in entries) {
    final name = entry.name.replaceAll(RegExp(r'[/\\\x00-\x1f]'), '_');
    if (name.isEmpty || name == '.' || name == '..') continue;
    if (entry is SharedFile &&
        (!sharedMediaExtensions.contains(storageExtension(name)) ||
            entry.source.length == 0)) {
      continue;
    }

    var path = name;
    final dot = entry is SharedFile ? name.lastIndexOf('.') : name.length;
    for (var n = 2; children.containsKey(path); n++) {
      path = '${name.substring(0, dot)} ($n)${name.substring(dot)}';
    }
    children[path] = entry;
  }
  return children;
}

/// Opens a directory chosen in the desktop file picker. Directory links and
/// other links never become entries that a remote device can open.
Future<SharedFolder> shareLocalFolder(String path) async {
  final root = await Directory(path).resolveSymbolicLinks();
  return SharedFolder(p.basename(root), () => _listLocalFolder(root, root));
}

Future<List<SharedEntry>> _listLocalFolder(String path, String root) async {
  final directory = Directory(await _resolveWithinRoot(path, root));
  final entries = <SharedEntry>[];
  await for (final child in directory.list(followLinks: false)) {
    final name = p.basename(child.path);
    if (child is Directory) {
      entries.add(SharedFolder(name, () => _listLocalFolder(child.path, root)));
    } else if (child is File &&
        sharedMediaExtensions.contains(storageExtension(name))) {
      try {
        entries.add(
          SharedFile(
            name,
            LocalShareFile(child, await child.length(), root: root),
          ),
        );
      } on FileSystemException {
        // The file may have moved or been deleted since the directory read.
      }
    }
  }
  return entries..sort((a, b) => a.name.compareTo(b.name));
}

/// Rechecks containment at stream time, when a file or directory may have
/// moved since it appeared in the listing.
Future<String> _resolveWithinRoot(String path, String root) async {
  final resolved = await File(path).resolveSymbolicLinks();
  if (!p.equals(path, resolved) ||
      (!p.equals(root, resolved) && !p.isWithin(root, resolved))) {
    throw const StorageException(EmbyErrorKind.forbidden, '文件已移出共享文件夹。');
  }
  return resolved;
}

class LocalShareFile implements StreamSource {
  const LocalShareFile(this.file, this.length, {this.root});

  final File file;
  final String? root;
  @override
  final int length;

  @override
  Future<Stream<List<int>>> open(int start, int? end) async {
    final root = this.root;
    final selected = root == null
        ? file
        : File(await _resolveWithinRoot(file.path, root));
    return selected.openRead(start, end == null ? null : end + 1);
  }
}
