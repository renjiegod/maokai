import 'dart:async';
import 'dart:ffi';

import 'package:media_kit/ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart';
import 'package:media_kit/media_kit.dart';

/// Reads typed notifications from a separate client. media_kit's custom
/// property observer re-reads each property synchronously in its event handler,
/// which can block Flutter while a decoder is stuck.
class MpvStatistics {
  MpvStatistics._(this._mpv, this._client);

  static const _decoder = 1;
  static const _drops = 2;
  final MPV _mpv;
  final Pointer<mpv_handle> _client;
  Timer? _timer;
  String? _hardwareDecoder;
  int? _droppedFrames;

  static MpvStatistics? attach(
    NativePlayer player,
    void Function(String? decoder, int? drops) onChanged,
  ) {
    final mpv = player.mpv;
    final client = mpv.mpv_create_weak_client(player.ctx, nullptr);
    if (client == nullptr) return null;
    final statistics = MpvStatistics._(mpv, client);
    statistics._observe(
      'hwdec-current',
      _decoder,
      mpv_format.MPV_FORMAT_STRING,
    );
    statistics._observe(
      'frame-drop-count',
      _drops,
      mpv_format.MPV_FORMAT_INT64,
    );
    statistics._timer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => statistics._poll(onChanged),
    );
    return statistics;
  }

  void _observe(String property, int id, int format) {
    final name = property.toNativeUtf8();
    try {
      _mpv.mpv_observe_property(_client, id, name.cast(), format);
    } finally {
      calloc.free(name);
    }
  }

  void _poll(void Function(String? decoder, int? drops) onChanged) {
    final previous = (_hardwareDecoder, _droppedFrames);
    for (var count = 0; count < 32; count++) {
      final event = _mpv.mpv_wait_event(_client, 0).ref;
      if (event.event_id == mpv_event_id.MPV_EVENT_NONE) break;
      if (event.event_id != mpv_event_id.MPV_EVENT_PROPERTY_CHANGE ||
          event.data == nullptr) {
        continue;
      }
      final property = event.data.cast<mpv_event_property>().ref;
      final data = property.data;
      // mpv owns the value until the next mpv_wait_event call.
      switch (event.reply_userdata) {
        case _decoder:
          final value =
              property.format == mpv_format.MPV_FORMAT_STRING && data != nullptr
              ? data.cast<Pointer<Utf8>>().value
              : nullptr;
          _hardwareDecoder = value != nullptr ? value.toDartString() : null;
        case _drops:
          _droppedFrames =
              property.format == mpv_format.MPV_FORMAT_INT64 && data != nullptr
              ? data.cast<Int64>().value
              : null;
      }
    }
    if (previous != (_hardwareDecoder, _droppedFrames)) {
      onChanged(_hardwareDecoder, _droppedFrames);
    }
  }

  void dispose() {
    _timer?.cancel();
    _mpv.mpv_destroy(_client);
  }
}
