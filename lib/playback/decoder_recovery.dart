import 'dart:convert';

import '../emby/emby.dart';
import '../ui/client_preferences.dart';
import 'player_engine.dart';

enum DecoderRecoveryMode {
  compatible('mpv_compatible_decode', 'mediacodec-copy'),
  software('mpv_software_decode', 'no'),
  transcode('force_transcode', null);

  const DecoderRecoveryMode(this.diagnosticCode, this.decoder);
  final String diagnosticCode;
  final String? decoder;

  bool get usesOriginal => this != transcode;
}

/// Device-local recall scoped to the account and exact media source.
class DecoderMemory {
  DecoderMemory(this.store);

  static const _storageKey = 'playback_decoders';
  static const _limit = 64;
  final PreferenceStore store;
  Future<void> _changes = Future.value();

  String _key(EmbyAccount account, String itemId, String sourceId) =>
      embyStorageKey([account.key, itemId, sourceId]);

  Future<Map<String, Object?>> _values() async {
    final raw = await store.read(_storageKey);
    if (raw == null) return {};
    try {
      final values = jsonDecode(raw);
      if (values is Map<String, Object?>) return values;
    } on FormatException {
      // A damaged cache can be rebuilt by successful playback.
    }
    return {};
  }

  Future<DecoderRecoveryMode?> read(
    EmbyAccount account,
    String itemId,
    String sourceId,
  ) async {
    await _changes;
    final name = (await _values())[_key(account, itemId, sourceId)];
    return DecoderRecoveryMode.values.asNameMap()[name];
  }

  Future<void> remember(
    EmbyAccount account,
    String itemId,
    String sourceId,
    DecoderRecoveryMode mode,
  ) => _update((values) {
    final key = _key(account, itemId, sourceId);
    values.remove(key);
    values[key] = mode.name;
    while (values.length > _limit) {
      values.remove(values.keys.first);
    }
    return true;
  });

  Future<void> forget(
    EmbyAccount account,
    String itemId,
    String sourceId,
    DecoderRecoveryMode expected,
  ) => _update((values) {
    final key = _key(account, itemId, sourceId);
    if (values[key] != expected.name) return false;
    values.remove(key);
    return true;
  });

  Future<void> _update(bool Function(Map<String, Object?>) change) {
    final written = _changes.then((_) async {
      final values = await _values();
      if (change(values)) {
        await store.write(_storageKey, jsonEncode(values));
      }
    });
    _changes = written.catchError((Object _) {});
    return written;
  }
}

/// A first frame can precede a stall. Learn only from progressing, 1×
/// playback with an observed decoder and a known frame drop count.
class StablePlayback {
  static const _window = Duration(seconds: 20);
  static const _maxStall = Duration(seconds: 2);

  ({DateTime time, Duration position, int drops})? _start;
  ({DateTime time, Duration position})? _motion;

  void reset() {
    _start = null;
    _motion = null;
  }

  bool observe(PlayerSnapshot frame, DateTime now) {
    final drops = frame.droppedFrames;
    if (frame.state != EngineState.playing ||
        !frame.firstFrame ||
        frame.speed != 1 ||
        drops == null) {
      reset();
      return false;
    }

    if (_motion case final last?) {
      final advance = frame.position - last.position;
      final elapsed = now.difference(last.time);
      if (advance.isNegative ||
          advance > elapsed + const Duration(milliseconds: 750) ||
          elapsed > _maxStall) {
        reset();
      }
    }
    if (_motion?.position != frame.position) {
      _motion = (time: now, position: frame.position);
    }

    final start = _start ??= (
      time: now,
      position: frame.position,
      drops: drops,
    );
    if (drops < start.drops || drops - start.drops > 5) {
      reset();
      return false;
    }
    final elapsed = now.difference(start.time);
    if (elapsed < _window) return false;
    final stable = frame.position - start.position >= elapsed * 0.9;
    reset();
    return stable;
  }
}
