import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../emby/emby.dart';
import '../emby/uhd_account.dart';
import 'theme.dart';
import 'tv_field_editor.dart';
import 'widgets.dart';

class UhdAccountPage extends StatefulWidget {
  const UhdAccountPage({
    super.key,
    required this.account,
    required this.client,
    required this.store,
    required this.television,
  });

  final EmbyAccount account;
  final UhdAccountClient client;
  final EmbyStore store;
  final bool television;

  @override
  State<UhdAccountPage> createState() => _UhdAccountPageState();
}

class _UhdAccountPageState extends State<UhdAccountPage> {
  bool _busy = false;
  bool _linked = false;
  UhdSnapshot? _snapshot;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({String? code}) async {
    if (_busy) return;
    final account = widget.account;
    final store = widget.store;
    final client = widget.client;
    setState(() {
      _busy = true;
      _error = null;
      _snapshot = null;
    });
    try {
      final token = code == null
          ? await store.uhdToken(account)
          : await client.login(account.route, code);
      if (code != null) {
        try {
          await store.setUhdToken(account, token);
        } catch (_) {
          // Avoid leaving a device slot occupied if storage failed.
          if (token != null) {
            try {
              await client.logout(account.route, token);
            } on UhdFailure {
              // A session can also be revoked in the portal.
            }
          }
          rethrow;
        }
      }
      if (!mounted) return;
      _linked = token != null;
      if (token != null) {
        _snapshot = await client.fetch(account.route, token);
      }
    } on UhdFailure catch (error) {
      if (!mounted) return;
      _error = error.message;
      if (error.expired) {
        _linked = false;
        await _forget();
      }
    } catch (_) {
      _error = '无法访问本机凭据，请稍后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forget() async {
    try {
      await widget.store.setUhdToken(widget.account, null);
      _linked = false;
      _snapshot = null;
    } catch (_) {
      _error = '无法清除本机授权，请重试。';
    }
  }

  Future<void> _unlink() async {
    final account = widget.account;
    final client = widget.client;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final token = await widget.store.uhdToken(account);
      if (!mounted) return;
      await _forget();
      if (!_linked && token != null) {
        await client.logout(account.route, token);
      }
    } on UhdFailure catch (error) {
      if (!error.expired) _error = '本机授权已移除。如需撤销远端会话，请在 UHDNow 官网管理设备。';
    } catch (_) {
      _error = '无法访问本机凭据，请重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _authorize() async {
    final code = await showDialog<String>(
      context: context,
      builder: (_) => TvFieldEditor(
        label: 'UHDNow 登录码',
        initial: '',
        hint: '8 位数字',
        secret: true,
        keyboard: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      ),
    );
    if (mounted && code != null) await _load(code: code);
  }

  Future<void> _openPortal() async {
    try {
      if (await launchUrl(
        Uri.https('www.uhdnow.com', '/user'),
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } catch (_) {
      // The portal can also be opened manually on another device.
    }
    if (mounted) showMessage(context, '请在浏览器打开 www.uhdnow.com/user');
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, widget.television);
    return Scaffold(
      appBar: AppBar(title: const Text('UHDNow 流量与套餐')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: ListView(
              padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 40),
              children: [
                Text(
                  'Emby · ${widget.account.userName}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 16),
                if (_busy) const LinearProgressIndicator(),
                if (_snapshot case final snapshot?) _Overview(snapshot),
                if (_error case final message?) ...[
                  Text(
                    message,
                    style: const TextStyle(color: MaokaiColors.gold),
                  ),
                  const SizedBox(height: 16),
                ],
                if (!_linked && !_busy) ...[
                  const Text('在 UHDNow 官网用当前账号登录，在「设备」中点「登录码」，生成后 3 分钟内输入。'),
                  const SizedBox(height: 12),
                  const Text(
                    '这里显示登录码所属账号的用量。授权可能占用一个登录设备名额，凭据只保存在本机，不影响 Emby 登录。',
                    style: TextStyle(color: MaokaiColors.muted),
                  ),
                  const SizedBox(height: 18),
                ],
                if (!_busy)
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        autofocus: widget.television,
                        onPressed: _linked ? _load : _authorize,
                        icon: Icon(
                          _linked ? Icons.refresh_rounded : Icons.key_rounded,
                        ),
                        label: Text(_linked ? '刷新' : '输入登录码'),
                      ),
                      if (!widget.television)
                        OutlinedButton.icon(
                          onPressed: _openPortal,
                          icon: const Icon(Icons.open_in_new_rounded),
                          label: const Text('打开 UHDNow 官网'),
                        ),
                      if (_linked)
                        TextButton(
                          onPressed: _unlink,
                          child: const Text('解除授权'),
                        ),
                    ],
                  ),
                if (widget.television && !_linked && !_busy) ...[
                  const SizedBox(height: 16),
                  const Text('在手机或电脑打开 www.uhdnow.com/user'),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _gb(int bytes) {
  if (bytes > 0 && bytes < 0.005 * (1 << 30)) return '< 0.01 GB';
  return '${(bytes / (1 << 30)).toStringAsFixed(2)} GB';
}

String _time(DateTime value) => value.toString().substring(0, 16);

class _Overview extends StatelessWidget {
  const _Overview(this.snapshot);
  final UhdSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final traffic = snapshot.traffic;
    final plan = snapshot.subscription;
    final fraction = snapshot.fractionLeft;
    final low = fraction != null && fraction < 0.10;
    final accent = low ? MaokaiColors.gold : MaokaiColors.accent;
    final remaining = snapshot.remaining;
    final expires = plan?.expires;
    final day = plan?.renewDay;
    final details = <(String, String)>[
      if (expires != null)
        (expires.isAfter(DateTime.now()) ? '到期时间' : '已到期', _time(expires)),
      if (day != null && day >= 1 && day <= 31) ('流量重置日', '每月 $day 日'),
      if (plan?.autoRenew case final enabled?)
        ('自动续费', enabled ? '已开启' : '已关闭'),
      if (plan?.devices case final devices?) ('登录设备上限', '$devices 台'),
      if (plan?.streams case final streams?) ('同时播放上限', '$streams 路'),
      if (plan?.downloads case final allowed?) ('离线下载', allowed ? '允许' : '不允许'),
    ];
    final card = DecoratedBox(
      decoration: BoxDecoration(
        color: MaokaiColors.panel,
        border: Border.all(color: MaokaiColors.border),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              plan?.name ?? '本期流量',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              snapshot.unlimited
                  ? '不限流量'
                  : remaining == null
                  ? '剩余流量暂不可用'
                  : '剩余 ${_gb(remaining)}',
              style: Theme.of(context).textTheme.headlineMedium
                  ?.copyWith(color: accent),
            ),
            if (fraction != null) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(
                value: fraction,
                minHeight: 8,
                color: accent,
                backgroundColor: MaokaiColors.border,
                borderRadius: BorderRadius.circular(5),
                semanticsLabel: '剩余流量',
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 6,
              children: [
                if (traffic?.used case final used?) Text('已用 ${_gb(used)}'),
                if (snapshot.limit case final total?) Text('总量 ${_gb(total)}'),
                if (!snapshot.unlimited && (traffic?.extra ?? 0) > 0)
                  Text('含额外流量 ${_gb(traffic!.extra!)}'),
              ],
            ),
            if (low) ...[
              const SizedBox(height: 10),
              Text(
                remaining == 0 ? '本期流量已用尽' : '剩余不足 10%，请留意原画和下载用量。',
                style: TextStyle(color: accent),
              ),
            ],
            if (traffic?.updated case final updated?) ...[
              const SizedBox(height: 10),
              Text(
                '流量更新于 ${_time(updated)}',
                style: const TextStyle(color: MaokaiColors.muted),
              ),
            ],
          ],
        ),
      ),
    );
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (traffic == null || plan == null)
          Text(traffic == null ? '流量数据暂不可用，请稍后刷新。' : '套餐信息暂不可用，请稍后刷新。'),
        for (final (label, value) in details)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 16,
              children: [
                Text(label, style: const TextStyle(color: MaokaiColors.muted)),
                Text(value),
              ],
            ),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 670 && details.isNotEmpty) {
            return Row(
              children: [
                Expanded(child: card),
                const SizedBox(width: 32),
                Expanded(child: summary),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [card, const SizedBox(height: 16), summary],
          );
        },
      ),
    );
  }
}
