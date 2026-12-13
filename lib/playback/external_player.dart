import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../emby/emby.dart';
import 'desktop_media_source.dart';

/// Share one original stream with the chosen Android app. Neither the Emby
/// address nor its credentials belong in ACTION_VIEW, extras or system logs.
class ExternalPlayer {
  static const _channel = MethodChannel('maokai/player');
  DesktopMediaSource? _source;
  Timer? _expiry;
  AppLifecycleListener? _lifecycle;

  Future<bool> launch({
    required EmbyApi api,
    required EmbyAccount account,
    required EmbyRoute route,
    required String itemId,
    required String sourceId,
    required Duration position,
    required bool Function() stillCurrent,
  }) async {
    if (_source != null) return false;
    final uri = api.staticMediaUri(
      account,
      itemId,
      mediaSourceId: sourceId,
      playSessionId: const Uuid().v4(),
    );
    final source = _source = DesktopMediaSource(
      route: route,
      headers: api.mediaHeaders(account, uri),
      operation: '外置播放器转发',
    );
    var launched = false;
    try {
      await source.start();
      if (_source != source || !stillCurrent()) return false;
      _lifecycle = AppLifecycleListener(onResume: close);
      final opened = await _channel.invokeMethod<bool>('openExternal', {
        'url': source.expose(uri).toString(),
        'positionMs': position.inMilliseconds,
      });
      if (opened != true || _source != source) return false;
      launched = true;
      _expiry = Timer(const Duration(hours: 8), close);
      return true;
    } finally {
      if (!launched) {
        if (_source == source) {
          _lifecycle?.dispose();
          _lifecycle = null;
          _source = null;
        }
        await source.close();
      }
    }
  }

  Future<void> close() async {
    final source = _source;
    if (source == null) return;
    _source = null;
    _expiry?.cancel();
    _lifecycle?.dispose();
    _lifecycle = null;
    try {
      await _channel.invokeMethod<void>('closeExternal');
    } finally {
      await source.close();
    }
  }
}
