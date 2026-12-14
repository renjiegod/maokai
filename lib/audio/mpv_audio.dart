import 'dart:async';

import 'package:flutter/foundation.dart';

import 'audio_sources.dart';

typedef _Track = ({String type, String id});

/// One per mpv load. The native track list is authoritative: media_kit
/// completes even a failed audio-add command and does not expose origin URLs.
class MpvAudio extends ChangeNotifier {
  MpvAudio({
    required this.read,
    required this.write,
    required this.command,
    required this.select,
  });

  final Future<String> Function(String) read;
  final Future<void> Function(String, String) write;
  final Future<void> Function(List<String>) command;
  final Future<void> Function(String) select;

  AudioInput? _input;
  AudioInput? _pending;
  AudioChoice? active;
  Duration offset = Duration.zero;
  String? _original;
  List<_Track> _tracks = const [];
  bool _closed = false;
  bool busy = false;
  String? message;
  bool _loadingFile = false;

  bool hidden(String type, String id) => _tracks.contains((type: type, id: id));

  Future<List<_Track>> _added(String address) async {
    final count = int.tryParse(await read('track-list/count')) ?? 0;
    final tracks = <_Track>[];
    for (var i = 0; i < count; i++) {
      final path = 'track-list/$i';
      if (await read('$path/external') != 'yes' ||
          await read('$path/external-filename') != address) {
        continue;
      }
      final type = await read('$path/type');
      final id = await read('$path/id');
      if ({'audio', 'video', 'sub'}.contains(type) &&
          int.tryParse(id) != null) {
        tracks.add((type: type, id: id));
      }
    }
    return tracks;
  }

  Future<void> _remove(List<_Track> tracks) async {
    for (final track in tracks.reversed) {
      if (_closed) return;
      await command(['${track.type}-remove', track.id]);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy || _closed) return;
    busy = true;
    message = null;
    notifyListeners();
    try {
      await action();
    } catch (_) {
      message = '音轨操作失败，请检查音频地址、格式和网络后重试。';
    } finally {
      busy = false;
      if (!_closed) notifyListeners();
    }
  }

  Future<void> use(AudioChoice choice) => _run(() async {
    final next = await choice.open();
    if (_closed) return next.close();
    _pending = next;
    final address = next.uri.toString();
    final previous = _input;
    final oldTracks = _tracks;
    var added = <_Track>[];
    String? prior;
    var selected = false;
    try {
      prior = await read('aid');
      if (_closed) return;
      _loadingFile = true;
      // "auto" imports the entire container without selecting an arbitrary
      // language. Other stream types also appear, including video and subs.
      await command(['audio-add', address, 'auto']);
      if (_closed) return;
      added = await _added(address);
      final audio = added.where((t) => t.type == 'audio').toList();
      if (choice.ordinal < 0 || choice.ordinal >= audio.length) {
        throw const FormatException('missing_audio_track');
      }
      if (_closed) return;
      final id = audio[choice.ordinal].id;
      selected = true;
      await select(id);
      if (_closed) return;
      if (await read('aid') != id) {
        throw const FormatException('audio_not_selected');
      }
      await _delay(choice.offset);
      if (_closed) return;
      _original ??= prior.isEmpty ? 'auto' : prior;
      _input = next;
      _pending = null;
      _tracks = added;
      active = choice;
      offset = choice.offset;
    } finally {
      try {
        if (_pending == next && !_closed) {
          if (selected && prior != null) {
            await select(prior.isEmpty ? 'auto' : prior);
            await _delay(offset);
          }
          await _remove(added);
        }
      } finally {
        _loadingFile = false;
        if (_pending == next) {
          _pending = null;
          await next.close();
        }
      }
    }
    try {
      await _remove(oldTracks);
    } finally {
      await previous?.close();
    }
  });

  Future<void> _delay(Duration value) =>
      write('audio-delay', (value.inMilliseconds / 1000).toString());

  Future<void> adjust(Duration value) => _run(() async {
    if (active == null || value.abs() > const Duration(seconds: 60)) return;
    await _delay(value);
    offset = value;
  });

  Future<void> restore({String? id}) => _run(() async {
    if (active == null) return;
    await select(id ?? _original ?? 'auto');
    if (_closed) return;
    await _delay(Duration.zero);
    final old = _input;
    final tracks = _tracks;
    _input = null;
    active = null;
    _original = null;
    offset = Duration.zero;
    try {
      await _remove(tracks);
    } finally {
      _tracks = const [];
      await old?.close();
    }
  });

  // A failed side load must not trigger video decoder recovery.
  bool handlesError(String error) {
    if (_loadingFile &&
        RegExp(
          'audio-add|external|audio file|failed to open|could not open|unrecognized file format',
          caseSensitive: false,
        ).hasMatch(error)) {
      return true;
    }
    return [
      _pending,
      _input,
    ].any((input) => input != null && error.contains(input.uri.toString()));
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final pending = _pending;
    _pending = null;
    final input = _input;
    _input = null;
    dispose();
    await Future.wait([
      if (pending != null) pending.close(),
      if (input != null) input.close(),
    ]);
  }
}
