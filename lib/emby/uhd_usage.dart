import 'api.dart';
import 'models.dart';
import 'store.dart';
import 'uhd_account.dart';

typedef UhdQuota = ({UhdSnapshot? snapshot, String message});

Future<UhdQuota> readUhdQuota(
  EmbyApi api,
  EmbyStore store,
  EmbyAccount account,
) async {
  try {
    final token = await store.uhdToken(account);
    if (token == null) {
      return (snapshot: null, message: '在设置中授权 UHDNow 可查看剩余流量');
    }
    final snapshot = await api.uhd
        .fetch(account.route, token)
        .timeout(const Duration(seconds: 2));
    final remaining = snapshot.remaining;
    return (
      snapshot: snapshot,
      message: snapshot.unlimited
          ? '不限流量'
          : remaining == null
          ? '剩余流量未知'
          : '剩余 ${uhdBytes(remaining)}',
    );
  } on UhdFailure catch (e) {
    if (e.expired) return (snapshot: null, message: 'UHDNow 授权已失效，请在设置中重新授权');
  } catch (_) {
    // Usage is optional. A failed check must not break playback.
  }
  return (snapshot: null, message: '暂时无法查询剩余流量');
}

class UhdEstimate {
  const UhdEstimate(this.bytes, {this.unknown = 0, this.count = 1});

  final int bytes;
  final int unknown;
  final int count;

  factory UhdEstimate.media(
    EmbyItem item, {
    EmbyMediaSource? source,
    String? sourceId,
    int startTicks = 0,
    bool transcode = false,
    int? bitrate,
  }) {
    final available = item.mediaSources.where((s) => s.id.isNotEmpty);
    final id = source?.id ?? sourceId;
    final fallback = id == null
        ? available.firstOrNull
        : available.where((s) => s.id == id).firstOrNull;
    final size = source?.size ?? fallback?.size;
    final ticks =
        source?.runTimeTicks ?? fallback?.runTimeTicks ?? item.runtimeTicks;
    final rate = transcode ? bitrate : source?.bitrate ?? fallback?.bitrate;
    final remaining = ticks != null && ticks > 0
        ? ticks - startTicks.clamp(0, ticks)
        : null;
    if (!transcode && size != null && size > 0) {
      return UhdEstimate(
        remaining == null ? size : (size * (remaining / ticks!)).ceil(),
      );
    }
    if (rate != null && rate > 0 && remaining != null) {
      // Emby uses 10 million ticks per second. Bitrates are bits per second.
      return UhdEstimate((rate * (remaining / (10000000 * 8))).ceil());
    }
    return const UhdEstimate(0, unknown: 1);
  }

  factory UhdEstimate.season(
    Iterable<EmbyItem> items,
    bool Function(String id) queued,
  ) {
    final seen = <String>{};
    int bytes = 0, unknown = 0;
    for (final item in items) {
      if (!item.isPlayable ||
          item.isVirtual ||
          queued(item.id) ||
          !seen.add(item.id)) {
        continue;
      }
      final estimate = UhdEstimate.media(item);
      bytes += estimate.bytes;
      unknown += estimate.unknown;
    }
    return UhdEstimate(bytes, unknown: unknown, count: seen.length);
  }

  String get label => unknown == count
      ? '片源大小未知'
      : unknown > 0
      ? '已知部分约 ${uhdBytes(bytes)}，另有 $unknown 集大小未知'
      : '预计约 ${uhdBytes(bytes)}';

  String? warning(UhdSnapshot? snapshot, {required bool downloading}) {
    final problem = uhdAccountProblem(snapshot);
    if (problem != null) return problem;
    if (downloading && snapshot?.subscription?.downloads == false) {
      return '当前套餐未开放下载';
    }
    final left = snapshot?.remaining;
    if (left == null) return null;
    if (bytes > left) return '预计超出剩余流量 ${uhdBytes(bytes - left)}';
    final limit = snapshot?.limit;
    if (unknown > 0 && limit != null && limit > 0 && left / limit < 0.1) {
      return '剩余流量不足 10%，请留意用量';
    }
    if (left == bytes ||
        limit != null && limit > 0 && (left - bytes) / limit < 0.1) {
      return '完成后预计仅剩 ${uhdBytes(left - bytes)}';
    }
    return null;
  }
}

String uhdBytes(int bytes) {
  if (bytes > 0 && bytes < 0.005 * (1 << 30)) return '< 0.01 GB';
  return '${(bytes / (1 << 30)).toStringAsFixed(2)} GB';
}

String? uhdAccountProblem(UhdSnapshot? snapshot) {
  final expires = snapshot?.subscription?.expires;
  if (expires != null && !expires.isAfter(DateTime.now())) {
    return 'UHDNow 套餐已到期';
  }
  if (snapshot?.remaining == 0) return '本期流量已用尽';
  return null;
}

String uhdDiagnosis({
  required String code,
  required int? status,
  required UhdSnapshot? snapshot,
  required bool reachable,
}) {
  final problem = uhdAccountProblem(snapshot);
  if (problem != null) return '$problem，请在官网核对套餐和重置日。';
  if (code == 'tls') return '请检查系统时间、HTTPS 证书和代理分流。';
  if (code.startsWith('proxy')) return '请检查当前线路的代理配置和连接。';
  if (code == 'unauthorized' || code == 'http_401') {
    return '请检查 Emby 登录状态，必要时重新登录。';
  }
  if (!reachable) return '当前线路未通过服务器连接检查，请检查网络或切换线路。';
  if (code == 'external_resource_auth' && status == 401) {
    return '播放节点拒绝授权，可尝试另一条官方线路。';
  }
  if (status == 403 || code == 'forbidden' || code == 'http_403') {
    return '请核对该片源的播放权限及套餐允许的同时播放数。';
  }
  return '服务器可以连接，请尝试切换播放线路或片源版本。';
}
