import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart' show appFlavor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'diagnostics.dart';
import 'emby/models.dart';
import 'network/global_proxy.dart';
import 'playback/desktop_player.dart';
import 'ui/app.dart';
import 'ui/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (appFlavor == 'tv') {
    // Keep decoded textures and MemoryImage encoded keys bounded for 32-bit
    // armeabi-v7a TVs with 3 GiB RAM (e.g. Dangbei X7 Ultra).
    PaintingBinding.instance.imageCache
      ..maximumSize = 36
      ..maximumSizeBytes = 24 * 1024 * 1024;
  }
  final frameworkFailures = Expando<AppDiagnostic>();
  AppDiagnostic frameworkFailure(FlutterErrorDetails details) =>
      frameworkFailures[details] ??= recordFailure(
        details.exception,
        details.stack,
        operation: 'Flutter 界面运行',
        message: '应用界面出现异常。',
      );

  FlutterError.onError = frameworkFailure;
  ErrorWidget.builder = (details) {
    final failure = frameworkFailure(details);
    return ErrorWidget.withDetails(
      message: '${failure.message}\n诊断编号 · ${failure.id}',
    );
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    recordFailure(error, stack, operation: '应用异步任务');
    return true;
  };
  await _start();
}

Future<void> _start() async {
  try {
    if (Platform.isMacOS || Platform.isWindows) {
      MediaKit.ensureInitialized();
      if (Platform.isMacOS) await MediaKitPlayer.installMacOSQuitHandler();
      await windowManager.ensureInitialized();
      await windowManager.setMinimumSize(const Size(680, 480));
      await windowManager.setTitle('Maokai');
    }
    await globalProxy.load();
    runApp(const ProviderScope(child: MaokaiApp()));
  } catch (error, stack) {
    final failure = recordFailure(
      error,
      stack,
      operation: '初始化应用',
      message: 'Maokai 启动失败。',
    );
    runApp(
      MaterialApp(
        home: Scaffold(
          body: RetryMessage(error: failure, retry: _start),
        ),
      ),
    );
  }
}
