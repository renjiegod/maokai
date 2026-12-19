import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import '../emby/uhd_account.dart';
import '../emby/uhd_usage.dart';
import 'app_controller.dart';
import 'theme.dart';

/// Use the file estimate even if the account API is unavailable. A budget is
/// advisory, since playback caching and other devices also affect the bill.
Future<bool> checkUhdUsage(
  BuildContext context,
  AppController controller,
  EmbyAccount account,
  UhdEstimate estimate, {
  bool download = false,
  bool season = false,
  bool Function()? current,
  UhdQuota? preloaded,
}) async {
  if (!supportsUhdAccount(account.route.baseUri)) return true;
  if (estimate.count == 0) return false;
  final quota =
      preloaded ??
      await readUhdQuota(controller.api, controller.store, account);
  if (!context.mounted || current?.call() == false) return false;
  // A playback panel may cover the player while it is starting. Do not
  // dismiss that panel or leave a negotiated playback session waiting.
  if (ModalRoute.of(context)?.isCurrent == false) return !download;
  final warning = estimate.warning(quota.snapshot, downloading: download);
  if (!download && warning == null) {
    if (estimate.unknown == 0 && quota.snapshot?.unlimited != true) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 3),
          content: Text('UHDNow · ${estimate.label} · ${quota.message}'),
        ),
      );
    }
    return true;
  }
  final action = download ? '下载' : '播放';
  final prompt = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(season ? '下载本季 · ${estimate.count} 集' : 'UHDNow $action流量'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              estimate.label,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(quota.message),
            if (warning != null) ...[
              const SizedBox(height: 10),
              Text(
                warning,
                style: const TextStyle(
                  color: MaokaiColors.gold,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              season
                  ? '仅计算尚未加入下载的单集。实际扣费以 UHDNow 为准。'
                  : '实际用量受缓存和其他设备影响，以 UHDNow 为准。',
              style: const TextStyle(color: MaokaiColors.muted),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          autofocus: warning != null,
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          autofocus: warning == null,
          onPressed: () => Navigator.pop(context, true),
          child: Text('继续$action'),
        ),
      ],
    ),
  );
  return prompt == true;
}

class UhdFailureHint extends StatefulWidget {
  const UhdFailureHint({
    super.key,
    required this.controller,
    required this.account,
    required this.failure,
  });
  final AppController controller;
  final EmbyAccount account;
  final AppDiagnostic failure;

  @override
  State<UhdFailureHint> createState() => _UhdFailureHintState();
}

class _UhdFailureHintState extends State<UhdFailureHint> {
  final _token = CancelToken();
  late final _result = _check();

  Future<String> _check() async {
    final controller = widget.controller;
    final account = widget.account;
    final failure = widget.failure;
    final quota = readUhdQuota(controller.api, controller.store, account);
    bool reachable = false;
    try {
      await controller.api
          .measureRoute(
            account.route,
            serverId: account.serverId,
            cancelToken: _token,
          )
          .timeout(const Duration(seconds: 2));
      reachable = true;
    } catch (_) {
      _token.cancel();
    }
    final data = await quota;
    final hint = uhdDiagnosis(
      code: failure.code,
      status: failure.statusCode,
      snapshot: data.snapshot,
      reachable: reachable,
    );
    return '${data.message}\n$hint';
  }

  @override
  void dispose() {
    _token.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _result,
    builder: (context, state) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        state.data ?? '正在检查 UHDNow 套餐和线路…',
        textAlign: TextAlign.center,
        style: const TextStyle(color: MaokaiColors.accent),
      ),
    ),
  );
}
