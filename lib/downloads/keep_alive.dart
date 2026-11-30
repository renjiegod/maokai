import 'package:flutter/services.dart';

/// Keeps the app process alive while downloads run.
abstract interface class DownloadKeepAlive {
  /// [count] titles are downloading or waiting; zero stops keeping alive.
  Future<void> update({required int count, required int percent});
}

/// Runs an Android foreground service with the notification 正在下载 N 项.
/// Dart keeps doing the downloads; the service only keeps the process from
/// being stopped in the background. The first start asks for permission to
/// show notifications on Android 13 and later; downloads work without it.
class AndroidDownloadKeepAlive implements DownloadKeepAlive {
  static const _channel = MethodChannel('maokai/downloads');

  @override
  Future<void> update({required int count, required int percent}) async {
    try {
      await _channel.invokeMethod<void>('update', {
        'count': count,
        'percent': percent,
      });
    } on PlatformException {
      // Downloads continue while the app stays open.
    } on MissingPluginException {
      // The engine is detached.
    }
  }
}
