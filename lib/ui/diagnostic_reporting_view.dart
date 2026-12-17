import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../cloud/cloud_controller.dart';
import '../cloud/diagnostic_reports.dart';
import 'cloud_view.dart' show openCloudLogin;
import 'widgets.dart';

class DiagnosticReportingEntry extends ConsumerWidget {
  const DiagnosticReportingEntry({super.key, required this.television});

  final bool television;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cloud = ref.watch(cloudControllerProvider);
    final reporter = cloud.diagnostics;
    if (reporter == null) return const SizedBox.shrink();
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.bug_report_outlined),
      title: const Text('错误与日志上报'),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _DiagnosticReportingPage(
            cloud: cloud,
            reporter: reporter,
            television: television,
          ),
        ),
      ),
    );
  }
}

class _DiagnosticReportingPage extends StatefulWidget {
  const _DiagnosticReportingPage({
    required this.cloud,
    required this.reporter,
    required this.television,
  });

  final CloudController cloud;
  final DiagnosticReporter reporter;
  final bool television;

  @override
  State<_DiagnosticReportingPage> createState() =>
      _DiagnosticReportingPageState();
}

class _DiagnosticReportingPageState extends State<_DiagnosticReportingPage> {
  bool _saving = false;

  Future<void> _toggle(bool enabled) async {
    setState(() => _saving = true);
    try {
      await widget.reporter.setEnabled(enabled);
    } catch (_) {
      if (mounted) showMessage(context, '无法保存上报设置，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _upload() async {
    try {
      final count = await widget.reporter.uploadNow();
      if (mounted) {
        showMessage(context, count == 0 ? '当前没有待上报的日志。' : '已上报 $count 条诊断记录。');
      }
    } catch (_) {
      if (mounted) {
        showMessage(context, widget.reporter.lastError ?? '上报失败，请稍后重试。');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cloud = widget.cloud;
    final reporter = widget.reporter;
    return Scaffold(
      appBar: AppBar(title: const Text('错误与日志上报')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([cloud, reporter]),
          builder: (context, _) {
            final last = reporter.lastUploaded?.toLocal();
            return ListView(
              padding: EdgeInsets.symmetric(
                horizontal: pageGutter(context, widget.television),
                vertical: 20,
              ),
              children: [
                SwitchListTile(
                  autofocus: widget.television,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自动上报'),
                  subtitle: Text(
                    widget.television
                        ? '登录后自动发送错误码、播放阶段、内核日志和系统记录的异常退出原因。上报内容会移除密码、令牌、媒体地址和文件路径。'
                        : '登录后自动发送错误码、播放阶段及内核日志。上报内容会移除密码、令牌、媒体地址和文件路径。',
                  ),
                  value: reporter.enabled,
                  onChanged: reporter.ready && !_saving ? _toggle : null,
                ),
                if (!cloud.signedIn)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('登录 Maokai 账号后开始上报'),
                    trailing: FilledButton(
                      onPressed: cloud.starting
                          ? null
                          : () => openCloudLogin(context, widget.television),
                      child: const Text('登录'),
                    ),
                  )
                else ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('设备 · ${cloud.deviceName}'),
                    subtitle: SelectableText('设备编号 · ${cloud.deviceId ?? ''}'),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('上报状态'),
                    subtitle: Text(
                      reporter.lastError ??
                          (last == null
                              ? '暂无上报记录'
                              : '最近上报 · ${MaterialLocalizations.of(context).formatShortDate(last)} ${TimeOfDay.fromDateTime(last).format(context)}'),
                    ),
                    trailing: FilledButton.tonal(
                      onPressed:
                          reporter.enabled &&
                              reporter.ready &&
                              !reporter.uploading &&
                              !_saving
                          ? _upload
                          : null,
                      child: Text(reporter.uploading ? '正在上报…' : '立即上报'),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
