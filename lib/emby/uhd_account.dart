import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../network/global_proxy.dart';
import 'models.dart';
import 'transport.dart';
import 'uhd.dart';
import 'uhd_library.dart';

bool supportsUhdAccount(Uri base) =>
    isUhdRoute(base) && !base.hasQuery && !base.hasFragment;

int? _count(Object? value) {
  final number = embyInt(value);
  return number != null && number >= 0 ? number : null;
}

bool? _flag(Object? value) => value is bool ? value : null;

class UhdTraffic {
  UhdTraffic(Map<String, dynamic> data)
    : used = _count(data['used_bytes']),
      limit = _count(data['limit_bytes']),
      remaining = _count(data['remaining_bytes']),
      extra = _count(data['extra_bytes']),
      unlimited = _flag(data['display_unlimited_traffic']),
      updated = embyDate(data['updated_at'])?.toLocal();

  final int? used, limit, remaining, extra;
  final bool? unlimited;
  final DateTime? updated;
}

class UhdSubscription {
  factory UhdSubscription(Map<String, dynamic> data) =>
      UhdSubscription._(data, embyObject(data['plan']));

  UhdSubscription._(Map<String, dynamic> data, Map<String, dynamic> plan)
    : name = embyString(plan['name']),
      expires = embyDate(data['expires_at'])?.toLocal(),
      renewDay = _count(data['renew_day']),
      autoRenew = _flag(data['auto_renew']),
      downloads = _flag(data['allow_download'] ?? plan['allow_download']),
      devices = _count(plan['login_device_limit']),
      streams = _count(
        data['active_video_delivery_limit'] ??
            plan['active_video_delivery_limit'],
      ),
      unlimited = _flag(
        data['display_unlimited_traffic'] ?? plan['display_unlimited_traffic'],
      ),
      // plan.traffic_limit uses GB and is not the actual byte allowance.
      limit = _count(data['traffic_limit_bytes']);

  final String? name;
  final DateTime? expires;
  final int? renewDay, devices, streams, limit;
  final bool? autoRenew, downloads, unlimited;
}

class UhdSnapshot {
  const UhdSnapshot(this.traffic, this.subscription);

  final UhdTraffic? traffic;
  final UhdSubscription? subscription;

  bool get unlimited => subscription?.unlimited ?? traffic?.unlimited ?? false;
  int? get limit => unlimited ? null : traffic?.limit ?? subscription?.limit;
  int? get remaining {
    if (unlimited) return null;
    final reported = traffic?.remaining;
    if (reported != null) return reported;
    final total = limit;
    final used = traffic?.used;
    if (total == null || used == null) return null;
    return (total - used).clamp(0, total);
  }

  double? get fractionLeft {
    final total = limit;
    final left = remaining;
    if (total == null || total == 0 || left == null) return null;
    return (left / total).clamp(0, 1);
  }
}

class UhdFailure implements Exception {
  const UhdFailure(this.message, {this.expired = false});
  final String message;
  final bool expired;
}

/// Stream has its own login and authorization scheme. Never pass Emby
/// headers, follow redirects, or expose response bodies to diagnostics.
class UhdAccountClient {
  UhdAccountClient(this._transport, this._version);
  final EmbyTransport _transport;
  final String _version;

  Future<Map<String, dynamic>> _request(
    EmbyRoute route,
    String path, {
    String? token,
    String? code,
    bool logout = false,
    Map<String, String>? query,
  }) async {
    if (!supportsUhdAccount(route.baseUri)) {
      throw const UhdFailure('请先选择 UHDNow 官方线路。');
    }
    final base = route.baseUri.resolve('/api/v1/stream/');
    final target = EmbyRoute(baseUri: base, proxy: route.proxy);
    try {
      final response = await _transport.send(
        globalProxy.routeFor(target),
        base.resolve(path).replace(queryParameters: query),
        method: code != null || logout ? 'POST' : 'GET',
        headers: {
          'Accept': 'application/json',
          'User-Agent': 'Maokai/$_version (${Platform.operatingSystem})',
          'Authorization': ?token,
          if (code != null) 'Content-Type': 'application/json',
        },
        body: code == null
            ? null
            : Uint8List.fromList(utf8.encode(jsonEncode({'code': code}))),
      );
      final status = response.statusCode;
      if (status == 429) throw const UhdFailure('请求过于频繁，请稍后再试。');
      if (code != null && const {400, 401, 403, 422}.contains(status)) {
        throw const UhdFailure('登录码无效或已过期，请在官网重新生成。');
      }
      if (status == 401) {
        throw const UhdFailure('UHDNow 授权已失效，请重新输入登录码。', expired: true);
      }
      if (status != 200) {
        throw UhdFailure('UHDNow 暂时无法访问（HTTP $status），请稍后重试或切换线路。');
      }
      final payload = embyObject(jsonDecode(utf8.decode(response.body)));
      if (payload['ok'] != true) {
        throw UhdFailure(
          code == null ? 'UHDNow 暂未返回账号数据。' : '授权失败，请检查登录码和设备限制。',
        );
      }
      if (logout) return const {};
      final data = embyObject(payload['data']);
      if (data.isEmpty) throw const UhdFailure('UHDNow 暂未返回账号数据。');
      return data;
    } on UhdFailure {
      rethrow;
    } catch (_) {
      throw const UhdFailure('无法读取 UHDNow 数据，请稍后重试或切换线路。');
    }
  }

  Future<String> login(EmbyRoute route, String code) async {
    if (!RegExp(r'^[0-9]{8}$').hasMatch(code)) {
      throw const UhdFailure('请输入 8 位数字登录码。');
    }
    final data = await _request(route, 'login/code', code: code);
    final token = data['token'];
    if (token is! String || !RegExp(r'^[!-~]+$').hasMatch(token)) {
      throw const UhdFailure('未收到有效的 UHDNow 授权，请重新登录。');
    }
    return token;
  }

  Future<void> logout(EmbyRoute route, String token) async {
    await _request(route, 'logout', token: token, logout: true);
  }

  /// Use the same anonymous image origin as Emby artwork. No Stream
  /// session, Emby headers or redirect following for catalog images.
  Future<Uint8List?> poster(EmbyRoute route, String address) async {
    if (!supportsUhdAccount(route.baseUri)) return null;
    final parsed = Uri.tryParse(address);
    if (parsed == null) return null;
    final uri = route.baseUri.resolveUri(parsed);
    if (!isUhdArtworkRedirect(route.baseUri, uri)) return null;
    final imageRoute = EmbyRoute(
      baseUri: route.baseUri.resolve('/img/i/'),
      proxy: route.proxy,
    );
    final result = await _transport.send(
      globalProxy.routeFor(imageRoute),
      uri,
      method: 'GET',
      headers: {
        'Accept': 'image/*',
        'User-Agent': 'Maokai/$_version (${Platform.operatingSystem})',
      },
    );
    return result.statusCode == 200 && result.body.length <= 2 * 1024 * 1024
        ? result.body
        : null;
  }

  Future<List<UhdTitle>> library(
    EmbyRoute route,
    String token, {
    required bool anime,
    required bool movies,
    int? weekday,
  }) async {
    if (weekday != null && (weekday < 1 || weekday > 7)) {
      throw const UhdFailure('无效的星期。');
    }
    final data = await _request(
      route,
      weekday == null ? 'library/hot' : 'library/calendar/items',
      token: token,
      query: {
        'mode': anime ? 'anime' : 'normal',
        if (weekday != null)
          'weekday': '$weekday'
        else ...{
          'type': movies ? 'movie' : 'tv',
          'limit': '50',
        },
      },
    );
    if (data['items'] is! List) throw const UhdFailure('无法读取 UHDNow 片单。');
    return UhdTitle.parse(data['items'], calendar: weekday != null);
  }

  Future<UhdSnapshot> fetch(EmbyRoute route, String token) async {
    UhdFailure? failure;
    Future<Map<String, dynamic>?> read(String path) async {
      try {
        return await _request(route, path, token: token);
      } on UhdFailure catch (error) {
        if (failure == null || error.expired) failure = error;
        return null;
      }
    }

    final (usage, plan) = await (
      read('traffic/me'),
      read('subscriptions/me'),
    ).wait;
    if (usage == null && plan == null) throw failure!;
    if (usage?['user_id'] != null &&
        plan?['user_id'] != null &&
        usage!['user_id'] != plan!['user_id']) {
      throw const UhdFailure('流量和套餐的账号不一致，请解除授权后重试。');
    }
    return UhdSnapshot(
      usage == null ? null : UhdTraffic(usage),
      plan == null ? null : UhdSubscription(plan),
    );
  }
}
