import 'dart:async';

import 'package:dio/dio.dart';

import '../emby/emby.dart';
import '../emby/uhd_account.dart';
import '../network/global_proxy.dart';

/// Only anonymous server-info probes, plus costs observed while actually
/// playing. Never open a second video stream to choose a UHDNow route.
class UhdRoutes {
  UhdRoutes({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final _history = <(String, String), ({DateTime at, int cost})>{};

  void record(EmbyAccount account, EmbyRoute effective, {int? firstFrameMs}) {
    if (!supportsUhdAccount(account.route.baseUri)) return;
    final now = _clock();
    _history.removeWhere(
      (_, value) => now.difference(value.at) > const Duration(minutes: 15),
    );
    // A recent stall or failure outweighs a quick response from the API.
    final cost = firstFrameMs == null
        ? 3000
        : ((firstFrameMs - 1000) ~/ 4).clamp(0, 1500);
    _history[(account.key, effective.key)] = (at: now, cost: cost);
  }

  int penalty(EmbyAccount account, EmbyRoute effective) {
    final sample = _history[(account.key, effective.key)];
    if (sample == null ||
        _clock().difference(sample.at) > const Duration(minutes: 15)) {
      return 0;
    }
    return sample.cost;
  }

  void forget(EmbyAccount account) =>
      _history.removeWhere((key, _) => key.$1 == account.key);

  Future<EmbyRoute?> preferred(
    EmbyAccount account,
    EmbyStore store,
    EmbyApi api,
    GlobalProxySettings proxy,
    CancelToken token,
  ) async {
    if (!supportsUhdAccount(account.route.baseUri)) return null;
    final revision = proxy.revision;
    final scores = <EmbyRoute, int>{};
    Future<void> probe(EmbyRoute route) async {
      try {
        final latency = await api.measureRoute(
          route,
          serverId: account.serverId,
          cancelToken: token,
        );
        if (token.isCancelled) return;
        scores[route] =
            latency.inMilliseconds + penalty(account, proxy.routeFor(route));
      } on Exception {
        // Includes wrong server ID and unreachable lines.
      }
    }

    Future<void> measure() async {
      if (!await store.uhdAutoRoute(account) || token.isCancelled) return;
      final saved = await store.routes(account);
      final seen = <String>{};
      final choices = [
        for (final route in [account.route, ...saved])
          if (supportsUhdAccount(route.baseUri) &&
              seen.add(proxy.routeFor(route).key))
            route,
      ];
      if (choices.length > 1 && !token.isCancelled) {
        await Future.wait(choices.map(probe));
      }
    }

    try {
      await Future.any<void>([measure(), token.whenCancel])
          .timeout(const Duration(milliseconds: 1300), onTimeout: () {});
      if (token.isCancelled || revision != proxy.revision || scores.isEmpty) {
        return null;
      }
      final best = scores.entries.reduce((a, b) => a.value <= b.value ? a : b);
      final current = scores[account.route];
      // Keep the selected line when the difference is just jitter.
      if (current != null && current <= best.value + 80) return null;
      return best.key;
    } catch (_) {
      return null;
    } finally {
      token.cancel();
    }
  }
}
