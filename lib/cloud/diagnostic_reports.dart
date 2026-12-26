import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../diagnostics.dart';
import 'cloud_api.dart';

/// Uploads the device's rotating logs in write order. The server deduplicates
/// event IDs when it accepted a batch but the response or local cursor was lost.
class DiagnosticReporter extends ChangeNotifier {
  DiagnosticReporter(this.api, this.preferences, {DiagnosticLog? log})
    : log = log ?? DiagnosticLog.shared {
    _records = this.log.records.listen((_) => kick());
  }

  static const _enabledKey = 'maokai_diagnostics_enabled';
  static const _cursorKey = 'maokai_diagnostics_cursor';
  static const _batchSize = 32;
  final CloudApi api;
  final SharedPreferencesAsync preferences;
  final DiagnosticLog log;
  late final StreamSubscription<void> _records;
  String? _token;
  int? _owner;
  int _generation = 0;
  bool _disposed = false;
  bool _ready = false;
  bool _changing = false;
  DateTime _since = DateTime.now().toUtc();
  String? _after;
  Timer? _timer;
  Future<int>? _upload;
  bool _dirty = false;
  Duration _retry = const Duration(seconds: 5);

  bool enabled = true;
  DateTime? lastUploaded;
  String? lastError;
  bool get uploading => _upload != null;
  bool get ready => _ready;
  bool get _canUpload =>
      !_disposed && _ready && !_changing && enabled && _token != null;

  Future<void> initialize() async {
    enabled = await preferences.getBool(_enabledKey) ?? true;
    _ready = true;
    _changed();
  }

  Future<void> bind(int owner, String token, {bool newSession = false}) async {
    final generation = ++_generation;
    _timer?.cancel();
    _token = null;
    final now = DateTime.now().toUtc();
    var since = now;
    String? after;
    DateTime? uploaded;
    final saved = await preferences.getString(_cursorKey);
    if (saved == null && !newSession && enabled) {
      since = now.subtract(const Duration(days: 1));
    }
    if (!newSession && enabled && saved != null) {
      try {
        if (jsonDecode(saved)
            case {
              'owner': final int id,
              'since': final String start,
              'after': final String? cursor,
              'lastUploaded': final String? uploadedAt,
            }
            when id == owner) {
          since = DateTime.tryParse(start) ?? since;
          after = cursor;
          uploaded = uploadedAt == null ? null : DateTime.tryParse(uploadedAt);
        }
      } on FormatException {
        // A missing cursor can be reconstructed by replaying retained events.
      }
    }
    if (_disposed || generation != _generation) return;
    _owner = owner;
    _token = token;
    _since = since;
    _after = after;
    lastUploaded = uploaded;
    lastError = null;
    _retry = const Duration(seconds: 5);
    await _saveCursor(since, after, uploaded);
    _changed();
    kick();
    if (appFlavor == 'tv' && !newSession) unawaited(checkPreviousExit());
  }

  /// Android may retain a foreground failure across an APK update. The event
  /// version is the reporting version, so keep the previous exit distinct.
  Future<void> checkPreviousExit() async {
    if (!_canUpload) return;
    const channel = MethodChannel('maokai/diagnostics');
    const key = 'maokai_last_reported_exit';
    final generation = _generation;
    try {
      final exit = await channel.invokeMapMethod<String, Object?>(
        'previousExit',
      );
      if (exit case {
        'timestamp': final int timestamp,
        'reason': final String reason,
        'status': final int status,
      }) {
        final last = await preferences.getInt(key) ?? 0;
        final age = DateTime.now().millisecondsSinceEpoch - timestamp;
        if (generation != _generation ||
            !_canUpload ||
            timestamp <= last ||
            timestamp < _since.millisecondsSinceEpoch ||
            age < 0 ||
            age > const Duration(days: 1).inMilliseconds) {
          return;
        }
        log.event(
          operation: '上次电视前台异常退出',
          code: 'android_previous_exit',
          level: AppLogLevel.warning,
          context: {'reason': reason, 'exitStatus': status, 'elapsedMs': age},
        );
        await log.flush();
        await preferences.setInt(key, timestamp);
      }
    } on Exception {
      // Exit history is optional. Never block normal diagnostic delivery.
    }
  }

  void unbind() {
    _generation++;
    _token = null;
    _owner = null;
    _timer?.cancel();
    lastUploaded = null;
    lastError = null;
    _changed();
  }

  Future<void> setEnabled(bool value) async {
    if (enabled == value || _changing) return;
    _changing = true;
    ++_generation;
    _timer?.cancel();
    final since = DateTime.now().toUtc();
    try {
      // Drop the eligibility of older events before enabling a new upload window.
      await _saveCursor(since, null, lastUploaded);
      await preferences.setBool(_enabledKey, value);
      enabled = value;
      _since = since;
      _after = null;
      lastError = null;
    } finally {
      _changing = false;
      _changed();
      kick();
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _saveCursor(
    DateTime since,
    String? after,
    DateTime? uploaded,
  ) async {
    final owner = _owner;
    if (owner == null) return;
    await preferences.setString(
      _cursorKey,
      jsonEncode({
        'owner': owner,
        'since': since.toIso8601String(),
        'after': after,
        'lastUploaded': uploaded?.toIso8601String(),
      }),
    );
  }

  void kick({bool immediate = false}) {
    if (!_canUpload) return;
    if (uploading) {
      _dirty = true;
      return;
    }
    if (immediate) _timer?.cancel();
    if (_timer?.isActive == true) return;
    _schedule(immediate ? Duration.zero : const Duration(seconds: 3));
  }

  void _schedule(Duration delay) {
    if (!_canUpload) return;
    _timer = Timer(delay, () {
      unawaited(uploadNow().then<void>((_) {}, onError: (Object _) {}));
    });
  }

  Future<int> uploadNow() {
    final token = _token;
    if (!_canUpload || token == null) return Future.value(0);
    final active = _upload;
    if (active != null) return active;
    _timer?.cancel();
    final generation = _generation;
    final upload = _send(token, generation).whenComplete(() {
      _upload = null;
      final queued = _dirty || generation != _generation;
      _dirty = false;
      if (queued) kick();
      _changed();
    });
    _upload = upload;
    _changed();
    return upload;
  }

  Future<int> _send(String token, int generation) async {
    var sent = 0;
    try {
      while (generation == _generation) {
        final entries = await log.recent(
          since: _since,
          after: _after,
          limit: _batchSize,
        );
        if (generation != _generation || entries.isEmpty) break;
        final events = entries.map(diagnosticPayload).nonNulls.toList();
        if (events.isNotEmpty) await api.reportDiagnostics(token, events);
        if (generation != _generation) break;
        final after = entries.last['eventId'] as String;
        final uploaded = events.isEmpty ? lastUploaded : DateTime.now().toUtc();
        await _saveCursor(_since, after, uploaded);
        if (generation != _generation) break;
        _after = after;
        lastUploaded = uploaded;
        sent += events.length;
        if (entries.length < _batchSize) break;
        if (sent >= 4 * _batchSize) {
          _schedule(const Duration(seconds: 3));
          break;
        }
      }
      if (generation == _generation) {
        lastError = null;
        _retry = const Duration(seconds: 5);
      }
    } catch (error) {
      if (generation != _generation) return sent;
      lastError = switch (error) {
        CloudException(status: 404) => '服务端尚未启用诊断上报。',
        CloudException(:final message) => message,
        _ => '读取本机诊断日志失败。',
      };
      _schedule(
        error is CloudException && error.status == 429
            ? const Duration(minutes: 1)
            : _retry,
      );
      _retry = Duration(seconds: (_retry.inSeconds * 2).clamp(5, 120));
      rethrow;
    }
    return sent;
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    unawaited(_records.cancel());
    super.dispose();
  }
}

final _eventId = RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
final _identifier = RegExp(r'^[A-Za-z0-9_.$,+-]{1,128}$');
final _version = RegExp(r'^[0-9A-Za-z.+-]{0,32}$');
final _frame = RegExp(
  r'\(package:maokai/([a-z0-9_/]{1,120}\.dart:[0-9]{1,6}:[0-9]{1,6})\)$',
);

const _identifiers = {
  'engine',
  'delivery',
  'stage',
  'route',
  'recovery',
  'transportCode',
  'nativeCode',
  'nativeStage',
  'nativeException',
  'nativeCause',
  'engineCode',
  'exception',
  'redirectReason',
  'resource',
  'videoCodec',
  'audioCodec',
  'audioDecoder',
  'videoDecoder',
  'decoderRetry',
  'component',
  'reason',
};
const _numbers = {
  'engineCodeNumber',
  'osError',
  'generation',
  'positionMs',
  'elapsedMs',
  'bufferedMs',
  'droppedFrames',
  'tunneling',
  'redirects',
  'exitStatus',
};

/// Projects local records onto the upload schema. Free-form strings stay in
/// the device log, including local error messages, media paths and addresses.
Map<String, Object?>? diagnosticPayload(Map<String, Object?> entry) {
  final id = entry['eventId'];
  final diagnosticId = entry['id'];
  final stamp = entry['time'];
  final level = entry['level'];
  final version = entry['version'];
  final code = entry['code'];
  if (id is! String ||
      !_eventId.hasMatch(id) ||
      diagnosticId is! String ||
      !_eventId.hasMatch(diagnosticId) ||
      stamp is! String ||
      DateTime.tryParse(stamp) == null ||
      !const {'info', 'warning', 'error'}.contains(level)) {
    return null;
  }
  final raw = entry['context'];
  final details = raw is Map ? raw : const {};
  final stack = entry['stack'];
  return {
    'id': id,
    'diagnosticId': diagnosticId,
    'time': stamp,
    'version': version is String && _version.hasMatch(version) ? version : '',
    'level': level,
    'code': code is String && _identifier.hasMatch(code) ? code : 'unknown',
    if (entry['httpStatus'] case final int status
        when status >= 100 && status <= 599)
      'httpStatus': status,
    'context': {
      for (final key in _identifiers)
        key: ?_diagnosticIdentifierValue(key, details[key]),
      for (final key in _numbers)
        if (details[key] case final int value when value.abs() <= 1 << 53)
          key: value,
    },
    if (stack is List)
      'stack': [
        for (final line in stack.whereType<String>().take(10))
          if (_frame.firstMatch(line)?.group(1) case final String frame) frame,
      ],
  };
}

String? _diagnosticIdentifierValue(String key, Object? raw) {
  if (raw is! String) return null;
  final normalized =
      (key == 'audioCodec' || key == 'videoCodec') && raw.contains('/')
      ? raw.replaceAll('/', '.')
      : raw;
  return _identifier.hasMatch(normalized) ? normalized : null;
}
