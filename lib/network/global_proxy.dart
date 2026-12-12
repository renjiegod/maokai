import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';

import '../diagnostics.dart';
import '../emby/models.dart';
import '../nearby/discovery.dart';
import '../nearby/pairing.dart';
import '../nearby/pairing_store.dart';
import '../security/credential_store.dart';

final globalProxy = GlobalProxySettings();

enum ProxyConnection { disabled, checking, reachable, reconnecting }

class GlobalProxySettings extends ChangeNotifier {
  GlobalProxySettings({
    CredentialStore? credentials,
    Future<NearbyProxyAddress?> Function(SavedNearbyDevice, NearbyDevice?)?
    resolveDevice,
  }) : _credentials = credentials ?? const CredentialStore(),
       _resolveDevice = resolveDevice ?? resolveNearbyProxy;

  static const _key = 'maokai_global_http_proxy';
  final CredentialStore _credentials;
  final Future<NearbyProxyAddress?> Function(SavedNearbyDevice, NearbyDevice?)
  _resolveDevice;
  // Keep all proxy-enabled routes fail-closed until the paired device answers.
  static const _unresolved = EmbyProxy(
    host: 'proxy-unavailable.invalid',
    port: 9,
  );
  EmbyProxy? _configured;
  EmbyProxy? _active;
  SavedNearbyDevice? _device;
  NearbyDevice? _lastAddress;
  String? _directive;
  int _revision = 0;
  int _settingsRevision = 0;
  Future<void> _saving = Future.value();
  final _connection = ValueNotifier(ProxyConnection.disabled);
  Uri Function()? _probeTarget;
  Object? _probe;
  HttpClient? _probeClient;
  Timer? _probeTimer;
  Duration _retryDelay = const Duration(seconds: 2);
  DateTime? _lastProbe;

  EmbyProxy? get configured => _configured;
  EmbyProxy? get active => _active;
  SavedNearbyDevice? get device => _device;
  EmbyProxy? get resolved => identical(_active, _unresolved) ? null : _active;
  int get settingsRevision => _settingsRevision;
  int get revision => _revision;
  ValueListenable<ProxyConnection> get connection => _connection;

  Future<void> load() async {
    final saved = await _credentials.read(key: _key);
    if (saved == null) return;
    final (proxy, enabled, device) = switch (jsonDecode(saved)) {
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
          switch (record['nearbyDevice']) {
            null => null,
            final Map<Object?, Object?> saved =>
              SavedNearbyDevice.fromJson(saved) ??
                  (throw const FormatException('附近代理设备配置无效。')),
            _ => throw const FormatException('附近代理设备配置无效。'),
          },
        ),
      _ => throw const FormatException('全局代理配置无效。'),
    };
    httpProxyDirective(proxy);
    _apply(proxy, enabled, device);
  }

  Future<void> save(
    EmbyProxy? proxy, {
    required bool enabled,
    SavedNearbyDevice? device,
    int? expectedRevision,
  }) {
    final saved = _saving.then(
      (_) => _save(proxy, enabled, device, expectedRevision),
    );
    _saving = saved.then<void>((_) {}, onError: (Object _) {});
    return saved;
  }

  Future<void> _save(
    EmbyProxy? proxy,
    bool enabled,
    SavedNearbyDevice? device,
    int? expectedRevision,
  ) async {
    if (expectedRevision != null && expectedRevision != settingsRevision) {
      throw const EmbyException(
        EmbyErrorKind.invalidInput,
        '代理设置已变更，请重新打开后再保存。',
      );
    }
    if (enabled && proxy == null) {
      throw const EmbyException(EmbyErrorKind.invalidInput, '请填写代理地址和端口。');
    }
    if (proxy != null) httpProxyDirective(proxy);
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
          'nearbyDevice': ?device?.toJson(),
        }),
      );
    }
    _apply(proxy, enabled, proxy == null ? null : device);
  }

  void _apply(EmbyProxy? proxy, bool enabled, SavedNearbyDevice? device) {
    final selectionChanged =
        (_device?.device.id, _device?.pairing.key) !=
        (device?.device.id, device?.pairing.key);
    final settingsChanged =
        selectionChanged ||
        !_sameProxy(_configured, proxy) ||
        enabled != (active != null);
    if (!settingsChanged) return;
    final previous = _directive;
    if (selectionChanged) _lastAddress = null;
    _configured = proxy;
    _device = device;
    _settingsRevision++;
    _revision++;
    final current = resolved;
    _setActive(
      !enabled
          ? null
          : device == null
          ? proxy
          : !selectionChanged && current != null && proxy != null
          ? _atAddress(proxy, current.host, current.port)
          : _unresolved,
    );
    if (previous != _directive || selectionChanged) _resetProbe();
    notifyListeners();
  }

  bool _sameProxy(EmbyProxy? a, EmbyProxy? b) =>
      (a?.host, a?.port, a?.username, a?.password) ==
      (b?.host, b?.port, b?.username, b?.password);

  EmbyProxy _atAddress(EmbyProxy proxy, String host, int port) => EmbyProxy(
    host: host,
    port: port,
    username: proxy.username,
    password: proxy.password,
  );

  void _setActive(EmbyProxy? proxy) {
    if (_sameProxy(_active, proxy)) return;
    _active = proxy;
    _directive = proxy == null ? null : httpProxyDirective(proxy);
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
    _probe = null;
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
    if (target == null || active == null || _probe != null) return;
    _probeTimer?.cancel();
    _lastProbe = DateTime.now();
    final probe = _probe = Object();
    final device = _device;
    if (device != null) {
      NearbyProxyAddress? address;
      try {
        address = await _resolveDevice(device, _lastAddress);
      } on IOException {
        // Wi-Fi may be unavailable during discovery.
      } on OSError {
        // The interface may have disappeared during discovery.
      }
      if (!identical(_probe, probe)) return;
      if (address != null) _lastAddress = address.device;
      final next = address == null
          ? _unresolved
          : _atAddress(
              _configured!,
              address.device.address.address,
              address.port,
            );
      if (!_sameProxy(active, next)) {
        _setActive(next);
        _revision++;
        notifyListeners();
        if (!identical(_probe, probe)) return;
      }
    }
    final directive = identical(active, _unresolved) ? null : _directive;
    final reachable = directive != null && await _probeProxy(target, directive);
    if (!identical(_probe, probe)) return;
    _probe = null;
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

  Future<bool> _probeProxy(Uri Function() target, String directive) async {
    const timeout = Duration(seconds: 4);
    final client = _probeClient = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = (_) => directive;
    try {
      return await (() async {
        final request = await client.getUrl(target());
        request.followRedirects = false;
        request.persistentConnection = false;
        final response = await request.close();
        return response.statusCode >= 200 && response.statusCode < 400;
      })().timeout(timeout);
    } on Exception {
      return false;
    } finally {
      client.close(force: true);
    }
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
