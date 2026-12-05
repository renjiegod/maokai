import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../network/global_proxy.dart';
import 'widgets.dart';

String connectionRouteLabel(EmbyRoute route) {
  final proxy = route.proxy;
  final saved = proxy == null ? '直连' : 'HTTP 代理 · ${proxy.host}:${proxy.port}';
  return globalProxy.active == null ? saved : '全局代理 · $saved';
}

typedef _RouteProbe = ({EmbyRoute route, Future<Duration> latency});

class ConnectionRoutes extends StatefulWidget {
  const ConnectionRoutes({
    super.key,
    required this.api,
    required this.store,
    required this.account,
    required this.onSelect,
    this.onRemove,
    this.enabled = true,
    this.active = true,
    this.revision = 0,
    this.autofocus = false,
  });

  final EmbyApi api;
  final EmbyStore store;
  final EmbyAccount account;
  final ValueChanged<EmbyRoute> onSelect;
  final ValueChanged<EmbyRoute>? onRemove;
  final bool enabled;
  final bool active;
  final int revision;
  final bool autofocus;

  @override
  State<ConnectionRoutes> createState() => _ConnectionRoutesState();
}

class _ConnectionRoutesState extends State<ConnectionRoutes> {
  late Future<List<_RouteProbe>> _routes;
  List<CancelToken> _tokens = [];

  @override
  void initState() {
    super.initState();
    globalProxy.addListener(_onProxyChanged);
    _refresh();
  }

  @override
  void didUpdateWidget(covariant ConnectionRoutes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      if (oldWidget.active) _cancelProbes();
    } else if (!oldWidget.active ||
        widget.account.key != oldWidget.account.key ||
        widget.revision != oldWidget.revision) {
      _refresh();
    }
  }

  void _onProxyChanged() {
    if (widget.active) setState(_refresh);
  }

  void _cancelProbes() {
    for (final token in _tokens) {
      token.cancel();
    }
    _tokens = [];
  }

  void _refresh() {
    _cancelProbes();
    _routes = _loadRoutes(widget.account, _tokens);
  }

  Future<List<_RouteProbe>> _loadRoutes(
    EmbyAccount account,
    List<CancelToken> tokens,
  ) async {
    try {
      final routes = await widget.store.routes(account);
      if (!mounted || !identical(tokens, _tokens)) return [];
      return [
        for (final route in routes)
          (route: route, latency: _measure(route, account.serverId, tokens)),
      ];
    } catch (error, stack) {
      throw recordFailure(error, stack, operation: '读取 Emby 连接线路');
    }
  }

  Future<Duration> _measure(
    EmbyRoute route,
    String serverId,
    List<CancelToken> tokens,
  ) {
    final token = CancelToken();
    tokens.add(token);
    final result = widget.api
        .measureRoute(route, serverId: serverId, cancelToken: token)
        .timeout(
          const Duration(seconds: 5),
          onTimeout: () {
            token.cancel();
            throw const EmbyException(EmbyErrorKind.timeout, 'Emby 接口响应超时。');
          },
        );
    result.ignore();
    return result;
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Align(
        alignment: Alignment.centerRight,
        child: TextButton.icon(
          autofocus: widget.autofocus,
          onPressed: widget.enabled ? () => setState(_refresh) : null,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('检测延时'),
        ),
      ),
      FutureBuilder<List<_RouteProbe>>(
        future: _routes,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return RetryMessage(
              error: snapshot.error,
              retry: () => setState(_refresh),
              autofocus: false,
            );
          }
          final routes = snapshot.data;
          if (routes == null) return const LinearProgressIndicator();
          if (routes.isEmpty) return const Text('没有已保存的线路');
          final refreshing = snapshot.connectionState != ConnectionState.done;
          return Column(
            children: [
              for (final entry in routes)
                FutureBuilder<Duration>(
                  key: ValueKey(entry.route.key),
                  future: entry.latency,
                  builder: (context, snapshot) => _routeTile(
                    context,
                    entry.route,
                    snapshot,
                    refreshing: refreshing,
                    removable: routes.length > 1 && widget.onRemove != null,
                  ),
                ),
            ],
          );
        },
      ),
    ],
  );

  Widget _routeTile(
    BuildContext context,
    EmbyRoute route,
    AsyncSnapshot<Duration> probe, {
    required bool refreshing,
    required bool removable,
  }) {
    final selected = route.key == widget.account.route.key;
    final measuring =
        refreshing || probe.connectionState != ConnectionState.done;
    final failure = measuring ? null : probe.error;
    final latency = measuring ? null : probe.data?.inMilliseconds;
    final kind = failure is EmbyException ? failure.kind : null;
    final unavailable = kind == EmbyErrorKind.wrongServer;
    final status = switch (kind) {
      EmbyErrorKind.wrongServer => '服务器不匹配',
      EmbyErrorKind.timeout => '超时',
      _ when measuring => '检测中…',
      _ when latency == 0 => '<1 ms',
      _ when latency != null => '$latency ms',
      _ => '不可用',
    };
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      isThreeLine: true,
      selected: selected,
      leading: Icon(
        globalProxy.routeFor(route).proxy == null
            ? Icons.language
            : Icons.lan_outlined,
        color: colors.primary,
      ),
      title: Text(
        connectionRouteLabel(route),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            route.baseUri.toString(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            status,
            style: TextStyle(
              color: failure != null
                  ? colors.error
                  : latency != null
                  ? colors.primary
                  : colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
      onTap: widget.enabled && !selected && !refreshing && !unavailable
          ? () => widget.onSelect(route)
          : null,
      trailing: selected || removable
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected)
                  Icon(
                    Icons.check_rounded,
                    color: colors.primary,
                    size: 19,
                    semanticLabel: '当前线路',
                  ),
                if (removable)
                  IconButton(
                    onPressed: widget.enabled && !refreshing
                        ? () => widget.onRemove!(route)
                        : null,
                    tooltip: '删除线路',
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
              ],
            )
          : null,
    );
  }

  @override
  void dispose() {
    globalProxy.removeListener(_onProxyChanged);
    _cancelProbes();
    super.dispose();
  }
}
