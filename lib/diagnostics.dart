import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

enum AppLogLevel { info, warning, error }

class AppDiagnostic implements Exception {
  AppDiagnostic._({
    required this._log,
    required this.id,
    required this.eventId,
    required this.level,
    required this.operation,
    required this.code,
    required this.message,
    required this.statusCode,
    required this.context,
    required this.stack,
  }) : time = DateTime.now().toUtc();

  final DiagnosticLog _log;
  final String id;
  final String eventId;
  final AppLogLevel level;
  final DateTime time;
  final String operation;
  final String code;
  final String message;
  final int? statusCode;
  final Map<String, Object?> context;
  final List<String> stack;

  String get description => [
    message,
    '操作 · $operation',
    '错误码 · $code',
    if (statusCode != null) 'HTTP · $statusCode',
    for (final entry in context.entries) '${entry.key} · ${entry.value}',
    '时间（UTC） · ${time.toIso8601String()}',
    '诊断编号 · $id',
  ].join('\n');

  String get _json => jsonEncode({
    'id': id,
    'eventId': eventId,
    'level': level.name,
    'time': time.toIso8601String(),
    'platform': Platform.operatingSystem,
    'version': const String.fromEnvironment(
      'APP_VERSION',
      defaultValue: '0.32.4',
    ),
    'operation': operation,
    'code': code,
    'message': message,
    'httpStatus': ?statusCode,
    if (context.isNotEmpty) 'context': context,
    if (stack.isNotEmpty) 'stack': stack,
  });

  Future<String> relatedLog() => _log._related(this);

  @override
  String toString() => '$message [$code · $id]';
}

class DiagnosticLog {
  DiagnosticLog({Future<Directory> Function()? supportDirectory})
    : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  static final shared = DiagnosticLog();
  static const _maxBytes = 1024 * 1024;
  static final _frame = RegExp(r'^#\d+\s');
  final Future<Directory> Function() _supportDirectory;
  final _records = StreamController<void>.broadcast();
  Future<void> _pending = Future.value();
  bool _writeFailureReported = false;

  static String newId() => const Uuid().v4();
  Stream<void> get records => _records.stream;

  /// Waits for log writes already queued.
  Future<void> flush() => _pending;

  /// Supply only application messages and structured fields here. Raw exception
  /// messages, headers, payloads and full URLs can contain credentials.
  AppDiagnostic record({
    required String operation,
    required String code,
    required String message,
    int? statusCode,
    String? id,
    Object? cause,
    StackTrace? stackTrace,
    AppLogLevel level = AppLogLevel.error,
    Map<String, Object?> context = const {},
  }) {
    final diagnostic = AppDiagnostic._(
      log: this,
      id: id ?? newId(),
      eventId: newId(),
      level: level,
      operation: operation,
      code: code,
      message: message,
      statusCode: statusCode,
      context: Map.unmodifiable(
        {if (cause != null) ...diagnosticCause(cause), ...context}
          ..removeWhere((_, value) => value == null),
      ),
      stack: List.unmodifiable([
        if (stackTrace != null)
          for (final line
              in const LineSplitter()
                  .convert(stackTrace.toString())
                  .where(_frame.hasMatch)
                  .take(10))
            line.length <= 180 ? line : line.substring(0, 180),
      ]),
    );
    final line = diagnostic._json;
    debugPrintSynchronously('Maokai $line');
    _pending = _pending.then((_) => _append(line)).catchError((Object error) {
      if (_writeFailureReported) return;
      _writeFailureReported = true;
      debugPrintSynchronously(
        'Maokai diagnostics_write_failed ${error.runtimeType}',
      );
    });
    _records.add(null);
    return diagnostic;
  }

  void event({
    required String operation,
    required String code,
    required AppLogLevel level,
    String? id,
    Map<String, Object?> context = const {},
  }) => record(
    operation: operation,
    code: code,
    message: operation,
    level: level,
    id: id,
    context: context,
  );

  Future<File> _file(String name) async =>
      File(p.join((await _supportDirectory()).path, name));

  Future<void> _append(String line) async {
    final file = await _file('diagnostics.jsonl');
    if (await file.exists() &&
        await file.length() + utf8.encode(line).length + 1 > _maxBytes) {
      await file.rename(p.join(file.parent.path, 'diagnostics.previous.jsonl'));
    }
    await file.writeAsString('$line\n', mode: FileMode.append, flush: true);
  }

  Future<String> _related(AppDiagnostic diagnostic) {
    final related = _pending.then((_) => _readRelated(diagnostic));
    _pending = related.then<void>((_) {}, onError: (Object _) {});
    return related;
  }

  Future<String> _readRelated(AppDiagnostic diagnostic) async {
    final current = diagnostic._json;
    try {
      final lines = <String>[];
      for (final name in ['diagnostics.previous.jsonl', 'diagnostics.jsonl']) {
        final file = await _file(name);
        if (await file.exists()) {
          lines.addAll(
            (await file.readAsLines()).where(
              (line) => line.contains('"id":"${diagnostic.id}"'),
            ),
          );
        }
      }
      if (!lines.contains(current)) lines.add(current);
      return lines.join('\n');
    } catch (_) {
      return current;
    }
  }

  /// Reads a batch in write order from the same rotating files as local errors.
  /// If rotation removed the saved cursor, start with the oldest retained event.
  Future<List<Map<String, Object?>>> recent({
    required DateTime since,
    String? after,
    required int limit,
  }) {
    final result = _pending.then((_) async {
      final entries = <Map<String, Object?>>[];
      for (final name in ['diagnostics.previous.jsonl', 'diagnostics.jsonl']) {
        final file = await _file(name);
        if (!await file.exists()) continue;
        await for (final line
            in file
                .openRead()
                .transform(utf8.decoder)
                .transform(const LineSplitter())) {
          final Object? entry;
          try {
            entry = jsonDecode(line);
          } on FormatException {
            continue;
          }
          if (entry is! Map<String, Object?> || entry['eventId'] is! String) {
            continue;
          }
          if (entry['eventId'] == after) {
            entries.clear();
            continue;
          }
          if (entry['time'] case final String stamp
              when entries.length < limit &&
                  DateTime.tryParse(stamp)?.isBefore(since) == false) {
            entries.add(entry);
          }
        }
      }
      return entries;
    });
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

Map<String, Object?> diagnosticCause(Object error) {
  final fields = <String, Object?>{'exception': error.runtimeType.toString()};
  if (error is SocketException) fields['osError'] = error.osError?.errorCode;
  if (error is TlsException) fields['osError'] = error.osError?.errorCode;
  if (error is FileSystemException) {
    fields['osError'] = error.osError?.errorCode;
  }
  if (error is PlatformException) {
    if (_identifier.hasMatch(error.code)) fields['nativeCode'] = error.code;
    fields.addAll(nativeDiagnosticDetails(error.details));
  }
  return fields;
}

Map<String, Object?> nativeDiagnosticDetails(Object? details) {
  if (details is! Map) return const {};
  return {
    for (final key in [
      'nativeException',
      'nativeCause',
      'nativeStage',
      'engineCode',
      'component',
      'reason',
    ])
      if (details[key] case final String value when _identifier.hasMatch(value))
        key: value,
    if (details['engineCodeNumber'] case final int code)
      'engineCodeNumber': code,
    if (details['osError'] case final int errno) 'osError': errno,
  };
}

int? nativeHttpStatus(Object? details) => switch (details) {
  {'httpStatus': final int status} when status >= 100 && status <= 599 =>
    status,
  _ => null,
};

final _identifier = RegExp(r'^[a-zA-Z0-9_.$-]{1,128}$');

String diagnosticOrigin(Uri uri) => Uri(
  scheme: uri.scheme,
  host: uri.host,
  port: uri.hasPort ? uri.port : null,
).toString();
