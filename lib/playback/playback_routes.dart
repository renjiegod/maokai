import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import '../emby/emby.dart';
import '../emby/uhd.dart';
import '../network/global_proxy.dart';
import 'playback_plan.dart';
import 'uhd_routes.dart';

/// A route that just failed to stream is a poor candidate even if its API
/// responds quickly. Only reconsider it after a minute of stable playback.
class PlaybackRoutes {
  final _failed = <String>{};
  DateTime? _stableSince;
  DateTime? _lastBuffer;
  int _buffers = 0;

  void reset() {
    _failed.clear();
    resetBuffering();
  }

  void resetBuffering() {
    _stableSince = null;
    _lastBuffer = null;
    _buffers = 0;
  }

  void observeProgress(DateTime now) {
    if (_failed.isEmpty) return;
    final start = _stableSince ??= now;
    if (now.difference(start) >= const Duration(minutes: 1)) reset();
  }

  void interrupt() => _stableSince = null;

  // Ignore brief hiccups. On the third rebuffer in quick succession,
  // allow a shorter wait before checking alternatives.
  Duration bufferThreshold(DateTime now) {
    final previous = _lastBuffer;
    if (previous == null ||
        now.difference(previous) > const Duration(seconds: 30)) {
      _buffers = 0;
    }
    _lastBuffer = now;
    return Duration(seconds: ++_buffers >= 3 ? 3 : 8);
  }

  void markFailed(EmbyRoute effectiveRoute) {
    _failed.add(effectiveRoute.key);
    resetBuffering();
  }

  Future<EmbyRoute?> bestAlternative({
    required EmbyAccount account,
    required EmbyStore store,
    required EmbyApi api,
    required GlobalProxySettings proxy,
    required CancelToken token,
    required String itemId,
    required PlaybackPlan? plan,
    bool uhdGatewayRejected = false,
    UhdRoutes? uhdRoutes,
  }) async {
    final uhd = isUhdRoute(account.route.baseUri);
    final seen = {..._failed, proxy.routeFor(account.route).key};
    final candidates = <({EmbyRoute route, Duration latency})>[];
    Future<void> measure(EmbyRoute route) async {
      try {
        // Verify the server ID without sending any account credentials.
        final latency = await api.measureRoute(
          route,
          serverId: account.serverId,
          cancelToken: token,
        );
        candidates.add((route: route, latency: latency));
      } on EmbyException {
        // A timeout, wrong server or unreachable route is not a candidate.
      }
    }

    Future<void> probe() async {
      final saved = await store.routes(account);
      if (token.isCancelled) return;
      await Future.wait([
        for (final route in saved)
          if ((!(uhd || uhdGatewayRejected) || isUhdRoute(route.baseUri)) &&
              seen.add(proxy.routeFor(route).key))
            measure(route),
      ]);
    }

    Future<void> bounded(Future<void> work, Duration limit) =>
        Future.any<void>([work, token.whenCancel])
            .timeout(limit, onTimeout: () {});

    try {
      await bounded(probe(), const Duration(seconds: 3));
      if (token.isCancelled || candidates.isEmpty) return null;
      int score(EmbyRoute route, Duration latency) =>
          latency.inMilliseconds +
          (uhd ? uhdRoutes?.penalty(account, proxy.routeFor(route)) ?? 0 : 0);
      candidates.sort(
        (a, b) =>
            score(a.route, a.latency).compareTo(score(b.route, b.latency)),
      );
      final first = candidates.first.route;
      if (uhdGatewayRejected) {
        // Smart and v1.uhdnow.com can both point at the same VOD node.
        // v1.uhdgo.com serves video itself. Use it only if saved and verified.
        for (final candidate in candidates) {
          if (candidate.route.baseUri.host == 'v1.uhdgo.com') {
            return candidate.route;
          }
        }
        return first;
      }
      // Do not start extra transcodes or sample media when there's no choice.
      if (uhd ||
          candidates.length == 1 ||
          plan == null ||
          plan.mode != DeliveryMode.original ||
          plan.hls) {
        return first;
      }
      final samples = <({EmbyRoute route, Duration elapsed})>[];
      Future<void> sample(EmbyRoute route) async {
        final elapsed = await _sampleOriginal(
          api,
          account.withRoute(route),
          proxy.routeFor(route),
          itemId,
          plan,
          token,
        );
        if (elapsed != null) samples.add((route: route, elapsed: elapsed));
      }

      await bounded(
        Future.wait(candidates.take(3).map((entry) => sample(entry.route))),
        const Duration(seconds: 2),
      );
      if (token.isCancelled) return null;
      samples.sort((a, b) => a.elapsed.compareTo(b.elapsed));
      return samples.firstOrNull?.route ?? first;
    } catch (error, stack) {
      if (!token.isCancelled) {
        recordFailure(error, stack, operation: '自动检测播放线路');
      }
      return null;
    } finally {
      token.cancel();
    }
  }

  // Measure the time to fetch the same small byte range. Never follow
  // redirects with credentials or read a whole file if Range is ignored.
  Future<Duration?> _sampleOriginal(
    EmbyApi api,
    EmbyAccount account,
    EmbyRoute effectiveRoute,
    String itemId,
    PlaybackPlan plan,
    CancelToken token,
  ) async {
    const size = 256 * 1024;
    final url = api.staticMediaUri(
      account,
      itemId,
      mediaSourceId: plan.source.id,
      playSessionId: plan.playSessionId,
    );
    final client = createDesktopHttpClient(effectiveRoute)
      ..autoUncompress = false;
    unawaited(token.whenCancel.then((_) => client.close(force: true)));
    final timer = Stopwatch()..start();
    try {
      final request = await client.getUrl(url);
      if (token.isCancelled) return null;
      request.followRedirects = false;
      api.mediaHeaders(account, url).forEach(request.headers.set);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${size - 1}');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close();
      if (response.statusCode != HttpStatus.partialContent ||
          response.contentLength != size) {
        return null;
      }
      var bytes = 0;
      await for (final chunk in response) {
        bytes += chunk.length;
        if (bytes >= size) return timer.elapsed;
      }
    } on IOException {
      // API latency remains available when no server can serve ranges.
    } finally {
      client.close(force: true);
    }
    return null;
  }
}
