import 'dart:async';
import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../emby/emby.dart';
import '../nearby/proxy_sharing.dart';
import '../network/global_proxy.dart';
import '../playback/playback_remote.dart';
import '../ui/app_controller.dart';
import 'remote.dart';

const remoteSettingsVersion = 1;

enum DeviceSettingsCommand { getDeviceSettings, setDeviceProxy, setDeviceRoute }

class RemoteProxySettings {
  const RemoteProxySettings({
    required this.revision,
    required this.configured,
    required this.enabled,
    required this.hasCredentials,
    required this.connection,
    this.nearbyName,
  });

  final String revision;
  final EmbyProxy? configured;
  final bool enabled;
  final bool hasCredentials;
  final ProxyConnection connection;
  final String? nearbyName;

  factory RemoteProxySettings.fromJson(Object? value) {
    if (value case {
      'revision': final String revision,
      'enabled': final bool enabled,
      'hasCredentials': final bool credentials,
      'connection': final String state,
    }) {
      final configured = switch (value) {
        {'host': final String host, 'port': final int port} => EmbyProxy(
          host: host,
          port: port,
        ),
        _ => null,
      };
      return RemoteProxySettings(
        revision: revision,
        configured: configured,
        enabled: enabled,
        hasCredentials: credentials,
        nearbyName: value['nearbyName'] as String?,
        connection:
            ProxyConnection.values.asNameMap()[state] ??
            ProxyConnection.checking,
      );
    }
    throw const RemoteFailure('目标设备返回了无法识别的代理设置。');
  }
}

typedef RemoteRoute = ({String id, String address, String? proxyAddress});

class RemoteDeviceSettings {
  const RemoteDeviceSettings({
    required this.proxy,
    required this.account,
    required this.server,
    required this.activeRoute,
    required this.routes,
  });

  final RemoteProxySettings proxy;
  final String? account;
  final String? server;
  final String? activeRoute;
  final List<RemoteRoute> routes;

  factory RemoteDeviceSettings.fromJson(Map<String, Object?> value) =>
      RemoteDeviceSettings(
        proxy: RemoteProxySettings.fromJson(value['proxy']),
        account: value['account'] as String?,
        server: value['server'] as String?,
        activeRoute: value['activeRoute'] as String?,
        routes: [
          for (final route in value['routes'] as List? ?? const [])
            if (route case {
              'id': final String id,
              'address': final String address,
            })
              (
                id: id,
                address: address,
                proxyAddress: route['proxyAddress'] as String?,
              ),
        ],
      );
}

/// The target's settings are applied to the same store and player as local edits.
class DeviceSettingsHost {
  DeviceSettingsHost(this.app, this.playback, {GlobalProxySettings? proxy})
    : proxy = proxy ?? globalProxy;

  final AppController app;
  final RemotePlayback playback;
  final GlobalProxySettings proxy;
  final _instance = const Uuid().v4();

  String _revision(int revision) => '$_instance:$revision';

  Future<Map<String, Object?>> execute(
    DeviceSettingsCommand command,
    Map<String, Object?> args,
  ) async {
    try {
      return switch (command) {
        DeviceSettingsCommand.getDeviceSettings => await _read(),
        DeviceSettingsCommand.setDeviceProxy => await _setProxy(args),
        DeviceSettingsCommand.setDeviceRoute => await _setRoute(args),
      };
    } on EmbyException catch (error) {
      throw RemoteFailure(error.message);
    }
  }

  Map<String, Object?> _readProxy() {
    final configured = proxy.configured;
    return {
      'revision': _revision(proxy.settingsRevision),
      'enabled': proxy.active != null,
      'hasCredentials':
          configured?.username != null || configured?.password != null,
      'connection': proxy.connection.value.name,
      'host': ?configured?.host,
      'port': ?configured?.port,
      if (proxy.device case final device?)
        'nearbyName': nearbyProxyLabel(device.device),
    };
  }

  Future<Map<String, Object?>> _read() async {
    final account = await app.store.activeAccount();
    final routes = account == null
        ? const <EmbyRoute>[]
        : await app.store.routes(account);
    return {
      'proxy': _readProxy(),
      if (account != null) ...{
        'account': account.key,
        'server': account.serverName,
        'activeRoute': account.route.key,
      },
      'routes': [
        for (final route in routes)
          {
            'id': route.key,
            'address': Uri(
              scheme: route.baseUri.scheme,
              host: route.baseUri.host,
              port: route.baseUri.hasPort ? route.baseUri.port : null,
              path: route.baseUri.path,
            ).toString(),
            if (route.proxy case final saved?)
              'proxyAddress': '${saved.host}:${saved.port}',
          },
      ],
    };
  }

  Future<Map<String, Object?>> _setProxy(Map<String, Object?> args) async {
    if (args case {
      'revision': final String revision,
      'enabled': final bool enabled,
    }) {
      final currentRevision = proxy.settingsRevision;
      if (revision != _revision(currentRevision)) {
        throw const RemoteFailure('代理设置已变更，请刷新后再保存。');
      }
      final current = proxy.configured;
      var next = current;
      if (enabled) {
        final host = args['host'];
        final port = args['port'];
        if (host is! String || host.length > 253 || port is! int) {
          throw const RemoteFailure('请输入有效的代理主机和端口。');
        }
        final keep = args['keepCredentials'] == true;
        if (keep && (host != current?.host || port != current?.port)) {
          throw const RemoteFailure('代理地址已改变，请重新填写代理认证或清空认证。');
        }
        String? credential(String key) {
          final value = args[key];
          if (value == null || value == '') return null;
          if (value is String && utf8.encode(value).length <= 1024) {
            return value;
          }
          throw const RemoteFailure('代理认证字段无效。');
        }

        next = EmbyProxy(
          host: host,
          port: port,
          username: keep ? current?.username : credential('username'),
          password: keep ? current?.password : credential('password'),
        );
      }
      await proxy.save(
        next,
        enabled: enabled,
        device: next?.host == current?.host && next?.port == current?.port
            ? proxy.device
            : null,
        expectedRevision: currentRevision,
      );
      return {'proxy': _readProxy()};
    }
    throw const RemoteFailure('代理设置请求缺少必要参数。');
  }

  Future<Map<String, Object?>> _setRoute(Map<String, Object?> args) async {
    final account = await app.store.activeAccount();
    if (account == null ||
        args['account'] != account.key ||
        args['fromRoute'] != account.route.key) {
      throw const RemoteFailure('目标设备的账号或线路已变更，请刷新设置后重试。');
    }
    final routes = await app.store.routes(account);
    final route = routes
        .where((route) => route.key == args['route'])
        .firstOrNull;
    if (route == null) throw const RemoteFailure('目标设备上找不到这条线路。');
    if (route.key != account.route.key) {
      await app.select(
        account.withRoute(route),
        expectedRoute: account.route.key,
      );
      final active = playback.active;
      if (active is PlaybackRemote &&
          active.player.direct == null &&
          active.player.account.key == account.key) {
        unawaited(active.player.changeRoute(route));
      }
      proxy.checkAfterFailure();
    }
    return {'activeRoute': route.key};
  }
}
