import 'storage_models.dart';

/// Compares names the way people count: `第2集` before `第10集`, `ep9`
/// before `ep10`, ignoring case.
int naturalCompare(String a, String b) {
  final x = a.toLowerCase();
  final y = b.toLowerCase();
  var i = 0;
  var j = 0;
  while (i < x.length && j < y.length) {
    final cx = x.codeUnitAt(i);
    final cy = y.codeUnitAt(j);
    if (_digit(cx) && _digit(cy)) {
      // Skip leading zeros, then the longer number is the larger one.
      var si = i;
      while (si < x.length && x.codeUnitAt(si) == 0x30) {
        si++;
      }
      var sj = j;
      while (sj < y.length && y.codeUnitAt(sj) == 0x30) {
        sj++;
      }
      var ei = si;
      while (ei < x.length && _digit(x.codeUnitAt(ei))) {
        ei++;
      }
      var ej = sj;
      while (ej < y.length && _digit(y.codeUnitAt(ej))) {
        ej++;
      }
      final length = (ei - si) - (ej - sj);
      if (length != 0) return length;
      for (var k = 0; k < ei - si; k++) {
        final difference = x.codeUnitAt(si + k) - y.codeUnitAt(sj + k);
        if (difference != 0) return difference;
      }
      i = ei;
      j = ej;
      continue;
    }
    if (cx != cy) return cx - cy;
    i++;
    j++;
  }
  final rest = (x.length - i) - (y.length - j);
  if (rest != 0) return rest;
  return a.compareTo(b);
}

bool _digit(int unit) => unit >= 0x30 && unit <= 0x39;

/// Folders first, then files, each in natural order.
List<StorageEntry> sortStorageEntries(Iterable<StorageEntry> entries) =>
    entries.toList()..sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return naturalCompare(a.name, b.name);
    });
