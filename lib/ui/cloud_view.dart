import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../cloud/cloud_api.dart';
import '../cloud/cloud_controller.dart';
import '../cloud/cloud_sync.dart';
import '../cloud/remote.dart';
import '../cloud/remote_catalog.dart' show remoteCatalogVersion;
import '../cloud/remote_settings.dart' show remoteSettingsVersion;
import '../dlna/cast_session.dart';
import '../emby/emby.dart';
import '../playback/playback_controller.dart';
import '../playback/player_engine.dart';
import 'app_controller.dart';
import 'dlna_view.dart';
import 'remote_catalog_view.dart';
import 'remote_settings_view.dart';
import 'theme.dart';
import 'storage_prompts.dart' show DpadTextField;
import 'widgets.dart';

Future<void> _guard(
  BuildContext context,
  String operation,
  Future<void> Function() task,
) async {
  try {
    await task();
  } on CloudException catch (error) {
    if (context.mounted) showMessage(context, error.message);
  } on RemoteFailure catch (error) {
    if (context.mounted) showMessage(context, error.message);
  } catch (error, stack) {
    final failure = recordFailure(error, stack, operation: operation);
    if (context.mounted) showFailure(context, failure);
  }
}

IconData deviceIcon(String kind) => switch (kind) {
  'tv' => Icons.tv_rounded,
  'desktop' => Icons.computer_rounded,
  'tablet' => Icons.tablet_android_rounded,
  _ => Icons.smartphone_rounded,
};

String _statusLabel(RemoteStatus status) => switch (status) {
  RemoteStatus.idle => '空闲',
  RemoteStatus.loading => '正在加载',
  RemoteStatus.playing => '正在播放',
  RemoteStatus.paused => '已暂停',
  RemoteStatus.buffering => '缓冲中',
  RemoteStatus.ended => '播放结束',
  RemoteStatus.error => '播放出错',
};

String _clock(Duration value) {
  final h = value.inHours;
  final m = value.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = value.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

String _deviceSummary(CloudDevice device) {
  final state = device.state;
  if (state == null || !state.active) return '空闲';
  return [_statusLabel(state.status), ?state.title].join(' · ');
}

/// Text input that opens a dialog on television, where D-pad focus and IME
/// do not mix well with inline text fields.
class _Entry extends StatelessWidget {
  const _Entry({
    required this.controller,
    required this.label,
    required this.television,
    required this.enabled,
    this.secret = false,
    this.autofocus = false,
    this.onSubmitted,
    this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final bool television;
  final bool enabled;
  final bool secret;
  final bool autofocus;
  final VoidCallback? onSubmitted;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    if (!television) {
      return TextField(
        controller: controller,
        enabled: enabled,
        autofocus: autofocus,
        obscureText: secret,
        enableSuggestions: !secret,
        autocorrect: false,
        textInputAction: onSubmitted == null
            ? TextInputAction.next
            : TextInputAction.done,
        onChanged: (_) => onChanged?.call(),
        onSubmitted: (_) => onSubmitted?.call(),
        decoration: InputDecoration(labelText: label),
      );
    }
    return FocusCard(
      television: true,
      autofocus: autofocus,
      onTap: !enabled
          ? null
          : () async {
              final value = await showDialog<String>(
                context: context,
                builder: (context) => _TextDialog(
                  label: label,
                  initial: controller.text,
                  secret: secret,
                ),
              );
              if (value != null) {
                controller.text = value;
                onChanged?.call();
              }
            },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: const Icon(Icons.edit_outlined, size: 20),
        ),
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => Text(
            controller.text.isEmpty
                ? '按确定输入'
                : secret
                ? '••••••••'
                : controller.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: controller.text.isEmpty
                  ? MaokaiColors.muted
                  : MaokaiColors.foreground,
            ),
          ),
        ),
      ),
    );
  }
}

class _TextDialog extends StatefulWidget {
  const _TextDialog({
    required this.label,
    required this.initial,
    this.secret = false,
  });

  final String label;
  final String initial;
  final bool secret;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.label),
    content: DpadTextField(
      child: TextField(
        controller: _text,
        autofocus: true,
        obscureText: widget.secret,
        autocorrect: false,
        enableSuggestions: !widget.secret,
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_text.text),
        child: const Text('确定'),
      ),
    ],
  );
}

// ---- account ----

/// The "Maokai 账号" rows in settings.
class CloudAccountSection extends ConsumerWidget {
  const CloudAccountSection({super.key, required this.television});

  final bool television;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cloud = ref.watch(cloudControllerProvider);
    return ListenableBuilder(
      listenable: cloud,
      builder: (context, _) {
        final user = cloud.user;
        if (user == null) {
          return ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(
              Icons.cloud_outlined,
              color: MaokaiColors.accent,
            ),
            title: const Text('同步 Emby 账号、线路、播放列表、收藏和播放设置'),
            subtitle: const Text('登录后，手机还可以遥控同一账号下的电视和电脑'),
            trailing: FilledButton(
              onPressed: cloud.starting
                  ? null
                  : () => openCloudLogin(context, television),
              child: const Text('登录'),
            ),
          );
        }
        final online = cloud.otherDevices.length;
        final status = switch (cloud.connection) {
          CloudConnection.online => '已连接',
          CloudConnection.connecting => '正在连接',
          CloudConnection.offline => '未连接',
        };
        final synced = cloud.lastSynced;
        return Column(
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(
                Icons.account_circle_rounded,
                color: MaokaiColors.accent,
              ),
              title: Text(user.username),
              subtitle: Text('本机 · ${cloud.deviceName} · $status'),
              trailing: IconButton(
                tooltip: '退出 Maokai 账号',
                icon: const Icon(Icons.logout_rounded),
                onPressed: () => _signOut(context, cloud),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.settings_remote_rounded),
              title: const Text('遥控其他设备'),
              subtitle: Text(online == 0 ? '没有其他在线设备' : '$online 台设备在线'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => openRemoteDevices(context, television),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.sync_rounded),
              title: const Text('立即同步'),
              subtitle: Text(
                cloud.syncError?.message ??
                    (synced == null
                        ? 'Emby 服务器线路和播放设置'
                        : '上次同步 ${TimeOfDay.fromDateTime(synced).format(context)}'),
              ),
              onTap: () => _guard(context, '同步 Maokai 数据', () async {
                await cloud.syncNow();
                if (context.mounted) showMessage(context, '已同步。');
              }),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.badge_outlined),
              title: const Text('本机名称'),
              subtitle: Text(cloud.deviceName),
              onTap: () => _rename(context, cloud),
            ),
          ],
        );
      },
    );
  }

  Future<void> _signOut(BuildContext context, CloudController cloud) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出 Maokai 账号'),
        content: const Text('本机的 Emby 账号和设置会保留，但不再同步，也不能被遥控。'),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await _guard(context, '退出 Maokai 账号', cloud.signOut);
    }
  }

  Future<void> _rename(BuildContext context, CloudController cloud) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) =>
          _TextDialog(label: '本机名称', initial: cloud.deviceName),
    );
    if (name == null || !context.mounted) return;
    await _guard(context, '修改设备名称', () => cloud.rename(name));
  }
}

Future<bool> openCloudLogin(BuildContext context, bool television) async =>
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => CloudLoginPage(television: television)),
    ) ??
    false;

class CloudLoginPage extends ConsumerStatefulWidget {
  const CloudLoginPage({super.key, required this.television});

  final bool television;

  @override
  ConsumerState<CloudLoginPage> createState() => _CloudLoginPageState();
}

class _CloudLoginPageState extends ConsumerState<CloudLoginPage> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _register = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _clear() {
    if (_error != null) setState(() => _error = null);
  }

  Future<void> _submit() async {
    if (_busy) return;
    final username = _username.text.trim();
    final password = _password.text;
    String? problem;
    if (username.isEmpty) {
      problem = '请填写用户名。';
    } else if (password.length < 8 && _register) {
      problem = '密码至少需要 8 个字符。';
    } else if (password.isEmpty) {
      problem = '请填写密码。';
    } else if (_register && _confirm.text != password) {
      problem = '两次输入的密码不一致。';
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(cloudControllerProvider)
          .signIn(username, password, register: _register);
      if (mounted) Navigator.of(context).pop(true);
    } on CloudException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '登录 Maokai 账号');
      if (mounted) setState(() => _error = failure.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tv = widget.television;
    return Scaffold(
      appBar: AppBar(title: Text(_register ? '注册 Maokai 账号' : '登录 Maokai 账号')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: tv ? 48 : 18,
              vertical: 24,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: FocusTraversalGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('登录')),
                        ButtonSegment(value: true, label: Text('注册')),
                      ],
                      selected: {_register},
                      onSelectionChanged: _busy
                          ? null
                          : (value) => setState(() {
                              _register = value.first;
                              _error = null;
                            }),
                    ),
                    const SizedBox(height: 20),
                    _Entry(
                      controller: _username,
                      label: '用户名',
                      television: tv,
                      enabled: !_busy,
                      autofocus: !tv,
                      onChanged: _clear,
                    ),
                    const SizedBox(height: 13),
                    _Entry(
                      controller: _password,
                      label: '密码',
                      television: tv,
                      enabled: !_busy,
                      secret: true,
                      onChanged: _clear,
                      onSubmitted: _register ? null : _submit,
                    ),
                    if (_register) ...[
                      const SizedBox(height: 13),
                      _Entry(
                        controller: _confirm,
                        label: '确认密码',
                        television: tv,
                        enabled: !_busy,
                        secret: true,
                        onChanged: _clear,
                        onSubmitted: _submit,
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 14),
                      Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      autofocus: tv,
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(_register ? '注册并登录' : '登录'),
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      'Maokai 账号会同步已登录的 Emby 账号、连接线路、播放列表、收藏和播放设置，'
                      '并让手机遥控电视和电脑。Emby 登录令牌会加密同步。',
                      style: TextStyle(color: MaokaiColors.muted, height: 1.5),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---- synced Emby servers on the connection form ----

/// Offers Emby servers saved on the account's other devices.
class CloudServerPicker extends ConsumerWidget {
  const CloudServerPicker({
    super.key,
    required this.television,
    required this.onPick,
  });

  final bool television;
  final void Function(SyncedServer server) onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cloud = ref.watch(cloudControllerProvider);
    return ListenableBuilder(
      listenable: cloud,
      builder: (context, _) {
        if (cloud.starting) return const SizedBox.shrink();
        if (!cloud.signedIn) {
          return Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => openCloudLogin(context, television),
                icon: const Icon(Icons.cloud_download_outlined),
                label: const Text('登录 Maokai 账号，使用其他设备上的服务器'),
              ),
            ),
          );
        }
        if (cloud.syncError != null) {
          return TextButton.icon(
            onPressed: () => _guard(context, '同步 Maokai 数据', cloud.syncNow),
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('同步 Emby 账号失败，重试'),
          );
        }
        final servers = cloud.pendingServers;
        if (servers.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '在已登录 Emby 的设备上更新 Maokai 并同步，即可恢复以下账号。',
                style: TextStyle(color: MaokaiColors.muted),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final server in servers)
                    ActionChip(
                      avatar: const Icon(Icons.dns_outlined, size: 18),
                      label: Text('${server.name} · ${server.userName}'),
                      onPressed: () => onPick(server),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

// ---- remote control ----

Future<void> openRemoteDevices(BuildContext context, bool television) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => RemoteDevicesPage(television: television),
      ),
    );

class RemoteDevicesPage extends ConsumerWidget {
  const RemoteDevicesPage({super.key, required this.television});

  final bool television;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cloud = ref.watch(cloudControllerProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('遥控设备')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: cloud,
          builder: (context, _) {
            if (!cloud.signedIn) {
              return PageMessage(
                icon: Icons.cloud_off_rounded,
                title: '未登录 Maokai 账号',
                description: '在手机和电视上登录同一个 Maokai 账号。',
                action: FilledButton(
                  onPressed: () => openCloudLogin(context, television),
                  child: const Text('登录 Maokai 账号'),
                ),
              );
            }
            if (cloud.connection != CloudConnection.online) {
              return const PageMessage(
                icon: Icons.wifi_off_rounded,
                title: '正在连接 Maokai 服务器',
                description: '连接后会列出同一账号下在线的设备。',
              );
            }
            final devices = cloud.otherDevices;
            if (devices.isEmpty) {
              return const PageMessage(
                icon: Icons.devices_other_rounded,
                title: '没有其他在线设备',
                description: '在电视或电脑上打开 Maokai，并登录同一个 Maokai 账号。',
              );
            }
            final gutter = pageGutter(context, television);
            return ListView.separated(
              padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 24),
              itemCount: devices.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final device = devices[index];
                return FocusCard(
                  television: television,
                  autofocus: television && index == 0,
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => RemoteControlPage(deviceId: device.id),
                    ),
                  ),
                  child: Container(
                    color: MaokaiColors.panel,
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(
                          deviceIcon(device.kind),
                          size: 32,
                          color: MaokaiColors.accent,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                device.name,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              const SizedBox(height: 3),
                              Text(
                                _deviceSummary(device),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: MaokaiColors.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right_rounded),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class RemoteControlPage extends ConsumerStatefulWidget {
  const RemoteControlPage({super.key, required this.deviceId});

  final String deviceId;

  @override
  ConsumerState<RemoteControlPage> createState() => _RemoteControlPageState();
}

class _RemoteControlPageState extends ConsumerState<RemoteControlPage> {
  Timer? _tick;
  double? _drag;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _drag == null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _send(String command, [Map<String, Object?> args = const {}]) =>
      _guard(
        context,
        '发送遥控指令',
        () => ref
            .read(cloudControllerProvider)
            .sendCommand(widget.deviceId, command, args),
      );

  @override
  Widget build(BuildContext context) {
    final cloud = ref.watch(cloudControllerProvider);
    return ListenableBuilder(
      listenable: cloud,
      builder: (context, _) {
        final device = cloud.peers[widget.deviceId];
        return Scaffold(
          appBar: AppBar(title: Text(device?.name ?? '遥控')),
          body: SafeArea(
            child: device == null
                ? const PageMessage(
                    icon: Icons.portable_wifi_off_rounded,
                    title: '设备已离线',
                    description: '等它重新连上 Maokai 服务器后再试。',
                  )
                : _panel(context, cloud, device),
          ),
        );
      },
    );
  }

  void _openCatalog(BuildContext context, CloudController cloud) {
    final navigator = Navigator.of(context);
    final controls = ModalRoute.of(context);
    navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => RemoteCatalogView(
          cloud: cloud,
          deviceId: widget.deviceId,
          showControls: () =>
              navigator.popUntil((route) => route == controls || route.isFirst),
        ),
      ),
    );
  }

  Widget _panel(
    BuildContext context,
    CloudController cloud,
    CloudDevice device,
  ) {
    final state = device.state ?? const RemoteState();
    final canBrowse =
        cloud.kind != 'tv' &&
        device.kind == 'tv' &&
        state.catalogVersion == remoteCatalogVersion;
    final active = state.active;
    final duration = state.duration;
    final position = state.positionAt(DateTime.now());
    final max = duration.inMilliseconds.toDouble();
    final value = (_drag ?? position.inMilliseconds.toDouble()).clamp(
      0.0,
      max > 0 ? max : 0.0,
    );
    final playing = state.status == RemoteStatus.playing;
    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 28, 22, 28),
      children: [
        if (canBrowse) ...[
          Center(
            child: FilledButton.tonalIcon(
              onPressed: () => _openCatalog(context, cloud),
              icon: const Icon(Icons.video_library_outlined),
              label: const Text('浏览电视媒体库'),
            ),
          ),
          const SizedBox(height: 24),
        ],
        if (state.settingsVersion == remoteSettingsVersion) ...[
          Center(
            child: FilledButton.tonalIcon(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => RemoteSettingsPage(
                    cloud: cloud,
                    deviceId: device.id,
                    deviceName: device.name,
                  ),
                ),
              ),
              icon: const Icon(Icons.settings_outlined),
              label: const Text('远程设置'),
            ),
          ),
          const SizedBox(height: 24),
        ],
        Text(
          active ? state.title ?? '未知影片' : '没有在播放',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 6),
        Text(
          [_statusLabel(state.status), if (active) ?state.subtitle].join(' · '),
          textAlign: TextAlign.center,
          style: const TextStyle(color: MaokaiColors.muted),
        ),
        const SizedBox(height: 28),
        if (active && max > 0) ...[
          Slider(
            value: value,
            max: max,
            onChanged: (next) => setState(() => _drag = next),
            onChangeEnd: (next) {
              setState(() => _drag = null);
              unawaited(_send('seek', {'positionMs': next.round()}));
            },
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_clock(Duration(milliseconds: value.round()))),
                Text(_clock(duration)),
              ],
            ),
          ),
          const SizedBox(height: 18),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              tooltip: '上一集',
              iconSize: 30,
              onPressed: active && state.hasPrevious
                  ? () => _send('previous')
                  : null,
              icon: const Icon(Icons.skip_previous_rounded),
            ),
            IconButton(
              tooltip: '后退 10 秒',
              iconSize: 30,
              onPressed: active
                  ? () => _send('seekBy', {'deltaMs': -10000})
                  : null,
              icon: const Icon(Icons.replay_10_rounded),
            ),
            IconButton.filled(
              tooltip: playing ? '暂停' : '播放',
              iconSize: 44,
              onPressed: active ? () => _send('toggle') : null,
              icon: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              ),
            ),
            IconButton(
              tooltip: '前进 30 秒',
              iconSize: 30,
              onPressed: active
                  ? () => _send('seekBy', {'deltaMs': 30000})
                  : null,
              icon: const Icon(Icons.forward_30_rounded),
            ),
            IconButton(
              tooltip: '下一集',
              iconSize: 30,
              onPressed: active && state.hasNext ? () => _send('next') : null,
              icon: const Icon(Icons.skip_next_rounded),
            ),
          ],
        ),
        const SizedBox(height: 24),
        Center(
          child: OutlinedButton.icon(
            onPressed: active ? () => _send('stop') : null,
            icon: const Icon(Icons.stop_rounded),
            label: const Text('停止播放'),
          ),
        ),
        if (!active && !canBrowse) ...[
          const SizedBox(height: 24),
          const Text(
            '在影片详情页点击「投放」，即可在这台设备上播放。',
            textAlign: TextAlign.center,
            style: TextStyle(color: MaokaiColors.muted),
          ),
        ],
      ],
    );
  }
}

/// "投放" on the detail page: plays the title on another Maokai device of the
/// account or on a DLNA renderer of the local network.
class CastButton extends ConsumerWidget {
  const CastButton({super.key, required this.account, required this.item});

  final EmbyAccount account;
  final EmbyItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!item.isPlayable) return const SizedBox.shrink();
    return OutlinedButton.icon(
      onPressed: () => choosePlaybackDevice(
        context,
        controller: ref.read(appControllerProvider),
        account: account,
        item: item,
      ),
      icon: const Icon(Icons.cast_rounded),
      label: const Text('投放'),
    );
  }
}

/// Both entry points use the same picker. Read the live position after selection
/// and keep the local player available until the other device acknowledges.
Future<void> choosePlaybackDevice(
  BuildContext context, {
  required AppController controller,
  required EmbyAccount account,
  required EmbyItem item,
  PlaybackController? player,
}) async {
  final cloud = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(cloudControllerProvider);
  final target = await pickCastDevice(context, cloud);
  if (target == null || !context.mounted) return;
  final navigator = Navigator.of(context);
  final route = ModalRoute.of(context);
  final current = player?.item ?? item;
  final source = player?.account ?? account;
  final start = player?.position;
  final queue = player?.queue ?? const <EmbyItem>[];
  final peer = target.peer;
  var mode = target.mode;
  if (peer != null) {
    final resume = player?.snapshot.state == EngineState.playing;
    final messenger = ScaffoldMessenger.of(context);
    var waiting = true;
    messenger.clearSnackBars();
    final notice = messenger.showSnackBar(
      SnackBar(content: Text('正在让 ${peer.name} 播放…')),
    );
    unawaited(notice.closed.then((_) => waiting = false));
    var sent = false;
    try {
      await player?.pause();
      if (!context.mounted || route?.isCurrent == false) return;
      await cloud.sendCommand(peer.id, 'playItem', {
        'serverId': source.serverId,
        'itemId': current.id,
        'positionMs': ?start?.inMilliseconds,
      });
      if (!context.mounted || route?.isCurrent == false) return;
      sent = true;
      final controls = MaterialPageRoute<void>(
        builder: (_) => RemoteControlPage(deviceId: peer.id),
      );
      if (player != null) {
        unawaited(navigator.pushReplacement<void, void>(controls));
      } else {
        unawaited(navigator.push(controls));
      }
      return;
    } on RemoteFailure catch (failure) {
      if (!context.mounted || route?.isCurrent == false) return;
      if (target.renderer == null) {
        showMessage(context, failure.message);
        return;
      }
      // A delayed acknowledgement may still arrive. Never start a second
      // stream without an explicit choice.
      final relay = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('改用本机转发？'),
          content: Text('${failure.message}\n\n转发时请保持本机 Maokai 在前台运行。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('本机转发'),
            ),
          ],
        ),
      );
      if (relay != true) return;
      mode = DlnaCastMode.relay;
      sent = true;
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '投放到其他设备');
      if (context.mounted) showFailure(context, failure);
      return;
    } finally {
      if (waiting && messenger.mounted) messenger.hideCurrentSnackBar();
      if (!sent && resume && context.mounted) await player?.play();
    }
  }
  if (!context.mounted || route?.isCurrent == false) return;
  if (!navigator.mounted) return;
  if (player != null) navigator.pop();
  await castToDlna(
    navigator.context,
    cloud: cloud,
    controller: controller,
    account: source,
    item: current,
    queue: queue,
    start: start,
    device: target.renderer!,
    mode: mode,
  );
}

/// Quick entry to the remote control when other devices are online.
class RemoteShortcut extends ConsumerWidget {
  const RemoteShortcut({super.key, this.floating = false});

  final bool floating;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cloud = ref.watch(cloudControllerProvider);
    return ListenableBuilder(
      listenable: cloud,
      builder: (context, _) {
        final count = cloud.signedIn ? cloud.otherDevices.length : 0;
        if (count == 0) return const SizedBox.shrink();
        if (floating) {
          return FloatingActionButton.small(
            heroTag: 'maokai-remote',
            tooltip: '遥控设备',
            onPressed: () => openRemoteDevices(context, false),
            child: const Icon(Icons.settings_remote_rounded),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: OutlinedButton.icon(
            onPressed: () => openRemoteDevices(context, false),
            icon: const Icon(Icons.settings_remote_rounded),
            label: Text('遥控设备 · $count'),
          ),
        );
      },
    );
  }
}
