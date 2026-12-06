import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';

import '../diagnostics.dart';
import '../emby/models.dart';
import '../security/credential_store.dart';

final globalProxy = GlobalProxySettings();

enum ProxyConnection { disabled, checking, reachable, reconnecting }

class GlobalProxySettings extends ChangeNotifier {
  GlobalProxySettings({CredentialStore? credentials})
    : _credentials = credentials ?? const CredentialStore();

  static const _key = 'maokai_global_http_proxy';
  final CredentialStore _credentials;
  EmbyProxy? _configured;
  String? _directive;
  int _revision = 0;
  Future<void> _saving = Future.value();
  final _connection = ValueNotifier(ProxyConnection.disabled);
  Uri Function()? _probeTarget;
  HttpClient? _probeClient;
  Timer? _probeTimer;
  Duration _retryDelay = const Duration(seconds: 2);
  DateTime? _lastProbe;

  EmbyProxy? get configured => _configured;
  EmbyProxy? get active => _directive == null ? null : _configured;
  int get revision => _revision;
  ValueListenable<ProxyConnection> get connection => _connection;

  Future<void> load() async {
    final saved = await _credentials.read(key: _key);
    if (saved == null) return;
    final (proxy, enabled) = switch (jsonDecode(saved)) {
      {
            'enabled': final bool enabled,
            'host': final String host,
            'port': final int port,
          } &&
          final Map<String, dynamic> record =>
        (
          EmbyProxy(
            host: host,
            port: port,
            username: record['username'] as String?,
            password: record['password'] as String?,
          ),
          enabled,
        ),
      _ => throw const FormatException('全局代理配置无效。'),
    };
    final directive = httpProxyDirective(proxy);
    _apply(proxy, enabled ? directive : null);
  }

  Future<void> save(
    EmbyProxy? proxy, {
    required bool enabled,
    int? expectedRevision,
  }) {
    final saved = _saving.then((_) => _save(proxy, enabled, expectedRevision));
    _saving = saved.then<void>((_) {}, onError: (Object _) {});
    return saved;
  }

  Future<void> _save(
    EmbyProxy? proxy,
    bool enabled,
    int? expectedRevision,
  ) async {
    if (expectedRevision != null && expectedRevision != revision) {
      throw const EmbyException(
        EmbyErrorKind.invalidInput,
        '代理设置已变更，请重新打开后再保存。',
      );
    }
    if (enabled && proxy == null) {
      throw const EmbyException(EmbyErrorKind.invalidInput, '请填写代理地址和端口。');
    }
    final directive = proxy == null ? null : httpProxyDirective(proxy);
    if (proxy == null) {
      await _credentials.delete(key: _key);
    } else {
      await _credentials.write(
        key: _key,
        value: jsonEncode({
          'enabled': enabled,
          'host': proxy.host,
          'port': proxy.port,
          'username': ?proxy.username,
          'password': ?proxy.password,
        }),
      );
    }
    _apply(proxy, enabled ? directive : null);
  }

  void _apply(EmbyProxy? proxy, String? directive) {
    final changed =
        _directive != directive ||
        (
              _configured?.host,
              _configured?.port,
              _configured?.username,
              _configured?.password,
            ) !=
            (proxy?.host, proxy?.port, proxy?.username, proxy?.password);
    final changedConnection = _directive != directive;
    _configured = proxy;
    _directive = directive;
    if (changed) {
      _revision++;
      if (changedConnection) _resetProbe();
      notifyListeners();
    }
  }

  void startMonitoring(Uri Function() target) {
    _probeTarget = target;
    _resetProbe();
  }

  void stopMonitoring() {
    _probeTarget = null;
    _cancelProbe();
  }

  void _cancelProbe() {
    _probeTimer?.cancel();
    _probeTimer = null;
    _probeClient?.close(force: true);
    _probeClient = null;
  }

  void _resetProbe() {
    _cancelProbe();
    _retryDelay = const Duration(seconds: 2);
    _lastProbe = null;
    _connection.value = active == null
        ? ProxyConnection.disabled
        : ProxyConnection.checking;
    unawaited(checkNow());
  }

  void checkAfterFailure() {
    final last = _lastProbe;
    if (_connection.value != ProxyConnection.reconnecting &&
        (last == null ||
            DateTime.now().difference(last) >= const Duration(seconds: 2))) {
      unawaited(checkNow());
    }
  }

  Future<void> checkNow() async {
    final target = _probeTarget;
    final directive = _directive;
    if (target == null || directive == null || _probeClient != null) return;
    _probeTimer?.cancel();
    _lastProbe = DateTime.now();
    const timeout = Duration(seconds: 4);
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = (_) => directive;
    _probeClient = client;
    var reachable = false;
    try {
      reachable = await (() async {
        final request = await client.getUrl(target());
        request.followRedirects = false;
        request.persistentConnection = false;
        final response = await request.close();
        return response.statusCode >= 200 && response.statusCode < 400;
      })().timeout(timeout);
    } on Exception {
      // The same proxy stays in use while the monitor retries.
    } finally {
      client.close(force: true);
    }
    if (!identical(_probeClient, client)) return;
    _probeClient = null;
    final previous = _connection.value;
    final next = reachable
        ? ProxyConnection.reachable
        : ProxyConnection.reconnecting;
    final delay = reachable ? const Duration(seconds: 30) : _retryDelay;
    _retryDelay = reachable
        ? const Duration(seconds: 2)
        : Duration(seconds: (_retryDelay.inSeconds * 2).clamp(2, 30));
    _probeTimer = Timer(delay, () => unawaited(checkNow()));
    if (previous != next &&
        (next == ProxyConnection.reconnecting ||
            previous == ProxyConnection.reconnecting)) {
      DiagnosticLog.shared.event(
        operation: '检查全局代理',
        code: reachable ? 'proxy_restored' : 'proxy_disconnected',
        level: reachable ? AppLogLevel.info : AppLogLevel.warning,
      );
    }
    _connection.value = next;
  }

  EmbyRoute routeFor(EmbyRoute route) {
    final proxy = active;
    return proxy == null
        ? route
        : EmbyRoute(baseUri: route.baseUri, proxy: proxy);
  }

  HttpClient httpClient({
    bool directWhenDisabled = false,
    bool bypassProxy = false,
  }) => HttpClient()
    ..findProxy = (uri) => bypassProxy
        ? 'DIRECT'
        : _directive ??
              (directWhenDisabled
                  ? 'DIRECT'
                  : HttpClient.findProxyFromEnvironment(uri));

  Dio dio(BaseOptions options) =>
      Dio(options)
        ..httpClientAdapter = IOHttpClientAdapter(createHttpClient: httpClient);

  @override
  void dispose() {
    stopMonitoring();
    _connection.dispose();
    super.dispose();
  }
}

/// The directive is private to the HTTP client. It carries Basic proxy
/// credentials for the selected proxy, including HTTPS CONNECT.
String httpProxyDirective(EmbyProxy proxy) {
  proxy.validate();
  final username = proxy.username;
  final password = proxy.password;
  final hasCredentials = username != null || password != null;
  if (hasCredentials &&
      (username == null ||
          username.isEmpty ||
          password == null ||
          password.isEmpty ||
          _unsupportedCredential(username) ||
          _unsupportedCredential(password))) {
    throw const EmbyException(
      EmbyErrorKind.invalidAddress,
      'HTTP Basic 代理需要非空用户名和密码。凭据不能包含分号、控制字符或前后空白。',
    );
  }
  final host = proxy.host;
  final authority = host.contains(':') && !host.startsWith('[')
      ? '[$host]:${proxy.port}'
      : '$host:${proxy.port}';
  return hasCredentials
      ? 'PROXY $username:$password@$authority'
      : 'PROXY $authority';
}

bool _unsupportedCredential(String value) =>
    value.trim() != value || RegExp(r'[;\x00-\x1f\x7f]').hasMatch(value);
