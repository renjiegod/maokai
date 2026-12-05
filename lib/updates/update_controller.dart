import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../cloud/cloud_api.dart';
import '../diagnostics.dart';
import '../network/global_proxy.dart';
import 'release.dart';

final updateControllerProvider = Provider<UpdateController>((ref) {
  const repository = String.fromEnvironment(
    'MAOKAI_UPDATE_REPOSITORY',
    defaultValue: 'renjiegod/maokai',
  );
  const updateUrl = String.fromEnvironment('MAOKAI_UPDATE_URL');
  // By default ask maokai-server first (reachable from mainland China) and
  // fall back to GitHub Releases when it is unavailable.
  final updates = updateUrl.isEmpty
      ? UpdateController(
          UpdateClient('$cloudServerUrl/v1/updates/latest.json'),
          fallback: repository.isEmpty ? null : UpdateClient.github(repository),
        )
      : UpdateController(UpdateClient(updateUrl));
  ref.onDispose(updates.dispose);
  return updates;
});

enum UpdateInstallPhase { preparing, downloading, verifying, opening, saving }

class UpdateController extends ChangeNotifier {
  UpdateController(this._client, {this._fallback}) : _source = _client;

  static const _channel = MethodChannel('maokai/update');
  final UpdateClient _client;
  final UpdateClient? _fallback;

  /// The client that listed [release]; downloads go through it.
  UpdateClient _source;
  Future<({String version, String asset})>? _build;
  DateTime? _nextCheck;
  File? _cachedFile;
  UpdateRelease? _cachedRelease;
  bool _disposed = false;

  bool get configured => _client.configured;
  String? version;
  UpdateRelease? release;
  bool checked = false;
  bool checking = false;
  UpdateInstallPhase? installing;
  double progress = 0;
  String? installMessage;
  AppDiagnostic? checkError;
  AppDiagnostic? installError;

  Future<({String version, String asset})> _readBuild() async {
    final info = await _channel.invokeMapMethod<String, String>('build');
    final version = info?['version'];
    final asset = info?['asset'];
    if (version == null || version.isEmpty || asset == null) {
      throw const UpdateFailure('unknown_build', '无法识别当前版本或设备。');
    }
    return (version: version, asset: asset);
  }

  Future<({String version, String asset})> _loadBuild() async {
    final request = _build ??= _readBuild();
    try {
      final build = await request;
      if (version != build.version) {
        version = build.version;
        _changed();
      }
      return build;
    } catch (_) {
      if (identical(_build, request)) _build = null;
      rethrow;
    }
  }

  Future<void> loadVersion() async {
    try {
      await _loadBuild();
    } catch (error, stack) {
      checkError = _diagnostic(error, stack, '读取应用版本', '无法读取应用版本。');
      _changed();
    }
  }

  Future<void> check({bool automatic = false}) async {
    if (_disposed || !configured || checking || installing != null) return;
    final startedAt = DateTime.now();
    final due = _nextCheck;
    if (automatic && due != null && startedAt.isBefore(due)) return;
    checking = true;
    checkError = null;
    _changed();
    try {
      final build = await _loadBuild();
      UpdateRelease? next;
      var source = _client;
      try {
        next = await _client.check(version: build.version, asset: build.asset);
      } catch (error) {
        final fallback = _fallback;
        if (fallback == null || error is UpdateFailure && !_retryable(error)) {
          rethrow;
        }
        try {
          next = await fallback.check(
            version: build.version,
            asset: build.asset,
          );
          source = fallback;
        } catch (_) {
          throw error;
        }
      }
      _source = source;
      if (next?.checksum != release?.checksum ||
          next?.version != release?.version) {
        installMessage = null;
        installError = null;
      }
      release = next;
      checked = true;
      _nextCheck = startedAt.add(const Duration(hours: 6));
    } catch (error, stack) {
      if (!_disposed) {
        checkError = _diagnostic(error, stack, '检查应用更新', '无法检查更新，请稍后重试。');
      }
      _nextCheck = startedAt.add(const Duration(minutes: 15));
    } finally {
      checking = false;
      _changed();
    }
  }

  Future<void> install() => _applyUpdate(save: false);

  Future<void> saveApk() => _applyUpdate(save: true);

  Future<void> _applyUpdate({required bool save}) async {
    final target = release;
    if (_disposed || target == null || checking || installing != null) return;
    installing = UpdateInstallPhase.preparing;
    installError = null;
    installMessage = null;
    progress = 0;
    _changed();
    try {
      if (!save &&
          Platform.isAndroid &&
          await _channel.invokeMethod<bool>('prepare') != true) {
        installMessage = '请在系统设置中允许 Maokai 安装未知应用，返回后重试。';
        return;
      }
      final file = await _download(target);
      if (_disposed) return;
      final arguments = {'path': file.path, 'version': target.version};
      if (save) {
        installing = UpdateInstallPhase.saving;
        _changed();
        final location = await _channel.invokeMethod<String>(
          'saveApk',
          arguments,
        );
        installMessage = location == null
            ? '已取消保存。'
            : '已保存 $location。请在电视文件管理器中打开 APK 并选择更新。';
        return;
      }
      installing = UpdateInstallPhase.opening;
      _changed();
      if (Platform.isWindows) {
        final directory = File(Platform.resolvedExecutable).parent;
        final uninstaller = RegExp(r'^unins\d+\.dat$', caseSensitive: false);
        final installed = await directory.list(followLinks: false).any((entry) {
          return entry is File && uninstaller.hasMatch(p.basename(entry.path));
        });
        await Process.start(file.path, [
          '/NORESTART',
          '/DIR=${directory.path}',
          if (!installed) '/PORTABLEUPDATE=1',
        ], mode: ProcessStartMode.detached);
      } else {
        await _channel.invokeMethod<void>('install', arguments);
      }
      installMessage = '已打开安装程序，请在系统窗口中继续。';
    } catch (error, stack) {
      if (!_disposed) {
        installError = _diagnostic(
          error,
          stack,
          save ? '保存更新安装包' : '安装应用更新',
          save ? '无法保存安装包，请重试。' : '无法完成更新，请重试。',
        );
      }
    } finally {
      installing = null;
      _changed();
    }
  }

  Future<File> _download(UpdateRelease target) async {
    final previous = _cachedFile;
    if (previous != null &&
        _cachedRelease?.checksum == target.checksum &&
        _cachedRelease?.version == target.version) {
      try {
        installing = UpdateInstallPhase.verifying;
        _changed();
        await _source.verify(target, previous);
        return previous;
      } on FileSystemException {
        // The OS may clear the cache before the next attempt.
      } on UpdateFailure {
        // Download a fresh copy if the cached bytes have changed.
      }
    }
    final cache = Directory(
      p.join((await getApplicationCacheDirectory()).path, 'maokai-updates'),
    );
    if (await cache.exists()) {
      final expiry = DateTime.now().subtract(const Duration(days: 7));
      await for (final entry in cache.list(followLinks: false)) {
        if (entry is Directory &&
            p.basename(entry.path).startsWith('download-') &&
            (await entry.stat()).modified.isBefore(expiry)) {
          await removeDownload(entry);
        }
      }
    }
    installing = UpdateInstallPhase.downloading;
    _changed();
    final file = await _source.download(
      target,
      cache,
      onProgress: (bytes) {
        final fraction = bytes / target.size;
        if ((fraction * 100).floor() == (progress * 100).floor()) return;
        progress = fraction;
        _changed();
      },
      onVerify: () {
        installing = UpdateInstallPhase.verifying;
        _changed();
      },
    );
    _cachedFile = file;
    _cachedRelease = target;
    if (previous != null) await removeDownload(previous.parent);
    return file;
  }

  AppDiagnostic _diagnostic(
    Object error,
    StackTrace stack,
    String operation,
    String fallback,
  ) {
    final failure = switch (error) {
      UpdateFailure() => error,
      PlatformException(:final code, :final message) => UpdateFailure(
        code,
        message ?? fallback,
      ),
      _ => UpdateFailure('update_failed', fallback),
    };
    return DiagnosticLog.shared.record(
      operation: operation,
      code: failure.code,
      message: failure.message,
      statusCode: failure.status,
      cause: error,
      stackTrace: stack,
      context: {
        'installedVersion': ?version,
        if (globalProxy.active != null) 'route': 'global_http_proxy',
        if (error is DioException) 'transportCode': error.type.name,
        'targetVersion': ?release?.version,
        'installPhase': ?installing?.name,
      },
    );
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// Whether another source may answer when the primary one failed.
  static bool _retryable(UpdateFailure failure) =>
      failure.code != 'invalid_version' && failure.code != 'unknown_build';

  @override
  void dispose() {
    _disposed = true;
    _client.close();
    _fallback?.close();
    super.dispose();
  }
}
