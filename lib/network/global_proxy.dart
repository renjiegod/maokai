import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';

import '../emby/models.dart';
import '../security/credential_store.dart';

final globalProxy = GlobalProxySettings();

class GlobalProxySettings extends ChangeNotifier {
  GlobalProxySettings({CredentialStore? credentials})
    : _credentials = credentials ?? const CredentialStore();

  static const _key = 'maokai_global_http_proxy';
  final CredentialStore _credentials;
  EmbyProxy? _configured;
  String? _directive;
  int _revision = 0;

  EmbyProxy? get configured => _configured;
  EmbyProxy? get active => _directive == null ? null : _configured;
  int get revision => _revision;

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

  Future<void> save(EmbyProxy? proxy, {required bool enabled}) async {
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
    final changed = _directive != directive;
    _configured = proxy;
    _directive = directive;
    if (changed) {
      _revision++;
      notifyListeners();
    }
  }

  EmbyRoute routeFor(EmbyRoute route) {
    final proxy = active;
    return proxy == null
        ? route
        : EmbyRoute(baseUri: route.baseUri, proxy: proxy);
  }

  HttpClient httpClient({bool directWhenDisabled = false}) => HttpClient()
    ..findProxy = (uri) =>
        _directive ??
        (directWhenDisabled
            ? 'DIRECT'
            : HttpClient.findProxyFromEnvironment(uri));

  Dio dio(BaseOptions options) =>
      Dio(options)
        ..httpClientAdapter = IOHttpClientAdapter(createHttpClient: httpClient);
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
