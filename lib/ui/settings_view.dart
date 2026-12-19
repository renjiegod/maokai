import 'package:material_ui/material_ui.dart';

import '../danmaku/danmaku_settings_page.dart';
import '../emby/emby.dart';
import '../emby/uhd_account.dart';
import '../playback/anime4k_view.dart';
import '../playback/engine_factory.dart';
import '../playback/seek_preview.dart';
import 'app_controller.dart';
import 'app_lock_view.dart';
import 'cloud_view.dart';
import 'connection_routes.dart';
import 'diagnostic_reporting_view.dart';
import 'dlna_view.dart';
import 'downloads_view.dart';
import 'global_proxy_view.dart';
import 'home_libraries.dart';
import 'server_form.dart';
import 'theme.dart';
import 'uhd_account_view.dart';
import 'update_view.dart';
import 'widgets.dart';

class SettingsView extends StatefulWidget {
  const SettingsView({
    super.key,
    required this.controller,
    required this.account,
    required this.television,
    this.active = true,
    this.navigationFocus,
  });

  final AppController controller;
  final EmbyAccount account;
  final bool television;
  final bool active;
  final FocusNode? navigationFocus;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  int _routeRevision = 0;
  bool _working = false;
  static const _bitrates = <int, String>{
    0: '自动',
    4000000: '4 Mbps',
    8000000: '8 Mbps',
    12000000: '12 Mbps',
    20000000: '20 Mbps',
    40000000: '40 Mbps',
  };

  EmbyAccount get _account => widget.account;
  AppController get _controller => widget.controller;

  /// Runs one change at a time. Switches and menus stay enabled meanwhile,
  /// so that a TV remote keeps its place on them; changes made while one
  /// runs are dropped.
  Future<void> _action(String operation, Future<void> Function() task) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      await task();
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: operation);
      if (mounted) showFailure(context, failure);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _form({required bool routeOnly}) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ServerFormPage(
          controller: _controller,
          television: widget.television,
          existingAccount: routeOnly ? _account : null,
        ),
      ),
    );
    if (mounted && changed == true) {
      setState(() => _routeRevision++);
    }
  }

  Future<bool> _confirm(String title, String content, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(content),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _removeRoute(EmbyRoute route) async {
    final confirmed = await _confirm('删除线路', connectionRouteLabel(route), '删除');
    if (!mounted || !confirmed) return;
    await _action('删除 Emby 线路', () async {
      await _controller.store.removeRoute(_account, route);
      if (route.key == _account.route.key) {
        final remaining = await _controller.store.activeAccount();
        if (remaining != null) await _controller.select(remaining);
      }
      if (mounted) setState(() => _routeRevision++);
    });
  }

  Future<void> _importUhdRoute() async {
    final account = _account;
    final api = _controller.api;
    final store = _controller.store;
    final domains = await api.uhdDomains(account);
    final saved = await store.routes(account);
    final choices = domains.entries.where(
      (item) => !saved.any(
        (route) =>
            route.baseUri.host == item.key.host &&
            supportsUhdAccount(route.baseUri),
      ),
    );
    if (!mounted || _account.key != account.key) return;
    if (choices.isEmpty) {
      showMessage(context, '没有可添加的 UHDNow 官方线路');
      return;
    }
    final uri = await showDialog<Uri>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('添加 UHDNow 线路'),
        children: [
          for (final (index, item) in choices.indexed)
            ListTile(
              autofocus: index == 0,
              title: Text(item.value),
              subtitle: Text(item.key.host),
              onTap: () => Navigator.pop(context, item.key),
            ),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('新线路沿用当前线路的代理设置，验证后保存。当前线路保持不变。'),
          ),
        ],
      ),
    );
    if (uri == null || !mounted || _account.key != account.key) return;
    final server = await api.probe(uri.toString(), proxy: account.route.proxy);
    if (server.route.baseUri != uri) {
      throw const EmbyException(EmbyErrorKind.invalidAddress, '线路地址已变化，请手动添加。');
    }
    await store.saveRoute(account, server);
    if (mounted) {
      setState(() => _routeRevision++);
      showMessage(context, '已添加 ${uri.host}');
    }
  }

  Future<void> _logout(EmbyAccount account) async {
    final confirmed = await _confirm(
      '退出 Emby 账号',
      '${account.userName} · ${account.serverName}',
      '退出',
    );
    if (mounted && confirmed) {
      await _action('退出 Emby 账号', () => _controller.signOut(account));
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context, widget.television);
    final settings = _controller.playback;
    return ListView(
      key: const PageStorageKey('settings-scroll'),
      padding: EdgeInsets.fromLTRB(gutter, 22, gutter, 34),
      children: [
        const PageHeading(title: '设置'),
        const SizedBox(height: 22),
        _SettingsGroup(
          title: 'Emby 账号',
          action: OutlinedButton.icon(
            onPressed: _working ? null : () => _form(routeOnly: false),
            icon: const Icon(Icons.add_rounded),
            label: const Text('添加账号'),
          ),
          children: [
            for (final account in _controller.accounts)
              ListTile(
                key: ValueKey(account.key),
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  account.key == _account.key
                      ? Icons.person_rounded
                      : Icons.person_outline_rounded,
                  color: MaokaiColors.accent,
                ),
                title: Text(
                  account.userName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  account.serverName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: _working || account.key == _account.key
                    ? null
                    : () => _action(
                        '切换 Emby 账号',
                        () => _controller.select(account),
                      ),
                trailing: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (account.key == _account.key)
                      const Icon(
                        Icons.check_rounded,
                        color: MaokaiColors.accent,
                        size: 19,
                      ),
                    IconButton(
                      onPressed: _working ? null : () => _logout(account),
                      tooltip: '退出账号',
                      icon: const Icon(Icons.logout_rounded),
                    ),
                  ],
                ),
              ),
            if (supportsUhdAccount(_account.route.baseUri))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.data_usage_rounded),
                title: const Text('UHDNow 流量与套餐'),
                subtitle: const Text('查看剩余流量、到期时间和设备上限'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _working
                    ? null
                    : () {
                        final account = _account;
                        Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => UhdAccountPage(
                              account: account,
                              client: _controller.api.uhd,
                              store: _controller.store,
                              television: widget.television,
                            ),
                          ),
                        );
                      },
              ),
          ],
        ),
        const SizedBox(height: 17),
        _SettingsGroup(
          title: 'Maokai 账号',
          children: [
            CloudAccountSection(television: widget.television),
            DiagnosticReportingEntry(television: widget.television),
          ],
        ),
        const SizedBox(height: 17),
        _SettingsGroup(
          title: '连接线路',
          action: OutlinedButton.icon(
            onPressed: _working ? null : () => _form(routeOnly: true),
            icon: const Icon(Icons.add_rounded),
            label: const Text('添加线路'),
          ),
          children: [
            GlobalProxyEntry(television: widget.television),
            if (supportsUhdAccount(_account.route.baseUri))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.alt_route_rounded),
                title: const Text('获取 UHDNow 官方线路'),
                subtitle: const Text('从当前账号可用的线路中选择添加'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _working
                    ? null
                    : () => _action('添加 UHDNow 线路', _importUhdRoute),
              ),
            if (supportsUhdAccount(_account.route.baseUri))
              FutureBuilder<bool>(
                key: ValueKey('uhdAutoRoute.${_account.key}'),
                future: _controller.store.uhdAutoRoute(_account),
                builder: (context, snapshot) => SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('UHDNow 起播自动选线'),
                  subtitle: const Text('起播时按延迟、首帧和近期卡顿选择已保存的官方线路。手动选线后关闭。'),
                  value: snapshot.data ?? false,
                  onChanged: (value) => _action('设置 UHDNow 自动选线', () async {
                    await _controller.store.setUhdAutoRoute(_account, value);
                  }),
                ),
              ),
            ConnectionRoutes(
              api: _controller.api,
              store: _controller.store,
              account: _account,
              enabled: !_working,
              active: widget.active,
              revision: _routeRevision,
              onSelect: (route) => _action(
                '切换 Emby 线路',
                () => _controller.selectManualRoute(_account.withRoute(route)),
              ),
              onRemove: _removeRoute,
            ),
          ],
        ),
        const SizedBox(height: 17),
        _SettingsGroup(
          title: '播放',
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('仅使用原画'),
              subtitle: const Text('按原文件播放，保留原始视频画质'),
              value: settings.originalOnly,
              onChanged: (enabled) => _action(
                '更新原画播放设置',
                () => _controller.updatePlayback(
                  PlaybackPreferences(
                    originalOnly: enabled,
                    autoplay: settings.autoplay,
                    bitrate: settings.bitrate,
                  ),
                ),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('自动播放下一集'),
              value: settings.autoplay,
              onChanged: (enabled) => _action(
                '更新自动播放设置',
                () => _controller.updatePlayback(
                  PlaybackPreferences(
                    originalOnly: settings.originalOnly,
                    autoplay: enabled,
                    bitrate: settings.bitrate,
                  ),
                ),
              ),
            ),
            const SeekThumbnailSwitch(),
            ControlRow(
              leftTarget: widget.navigationFocus,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('串流码率上限'),
                trailing: DropdownButton<int>(
                  value: _bitrates.containsKey(settings.bitrate)
                      ? settings.bitrate
                      : 0,
                  onChanged: settings.originalOnly
                      ? null
                      : (value) => _action(
                          '更新串流码率上限',
                          () => _controller.updatePlayback(
                            PlaybackPreferences(
                              originalOnly: settings.originalOnly,
                              autoplay: settings.autoplay,
                              bitrate: value == 0 ? null : value,
                            ),
                          ),
                        ),
                  items: [
                    for (final entry in _bitrates.entries)
                      DropdownMenuItem(
                        value: entry.key,
                        child: Text(entry.value),
                      ),
                  ],
                ),
              ),
            ),
            if (PlayerEngines.platform.android)
              ControlRow(
                leftTarget: widget.navigationFocus,
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('播放内核'),
                  subtitle: const Text('mpv 能直接播放更多音视频格式和 ASS 特效字幕'),
                  trailing: DropdownButton<PlayerKernel>(
                    value: _controller.playerKernel,
                    onChanged: (kernel) => _action(
                      '更新播放内核',
                      () => _controller.updatePlayerKernel(kernel!),
                    ),
                    items: [
                      for (final kernel in PlayerKernel.values)
                        DropdownMenuItem(
                          value: kernel,
                          child: Text(
                            kernel == PlayerKernel.exoplayer
                                ? '${kernel.label}（默认）'
                                : kernel.label,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            Anime4kSettingsEntry(
              needsMpv:
                  PlayerEngines.platform.android &&
                  _controller.playerKernel == PlayerKernel.exoplayer,
            ),
          ],
        ),
        const SizedBox(height: 17),
        _SettingsGroup(
          title: '首页',
          children: [
            HomeLibrariesEntry(
              controller: _controller,
              account: widget.account,
              television: widget.television,
            ),
          ],
        ),
        const SizedBox(height: 17),
        _SettingsGroup(
          title: '详情页',
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('显示豆瓣和 IMDb 评分'),
              subtitle: const Text('按影片的 IMDb 编号或片名向豆瓣和 IMDb 查询，结果在本机保留几天'),
              value: _controller.externalRatings,
              onChanged: (enabled) => _action(
                '更新豆瓣和 IMDb 评分设置',
                () => _controller.updateExternalRatings(enabled),
              ),
            ),
          ],
        ),
        const SizedBox(height: 17),
        _SettingsGroup(
          title: '下载',
          children: [DownloadSettings(controller: _controller)],
        ),
        const SizedBox(height: 17),
        const _SettingsGroup(
          title: '弹幕与字幕',
          children: [DanmakuSubtitleEntries()],
        ),
        const SizedBox(height: 17),
        const _SettingsGroup(title: '投屏', children: [DlnaReceiverSection()]),
        const SizedBox(height: 17),
        _SettingsGroup(
          title: '隐私',
          children: [AppLockSettingsSection(television: widget.television)],
        ),
        const SizedBox(height: 17),
        const _SettingsGroup(title: '关于 Maokai', children: [UpdateEntry()]),
      ],
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({
    required this.title,
    required this.children,
    this.action,
  });

  final String title;
  final List<Widget> children;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Material(
    color: MaokaiColors.panel,
    shape: RoundedRectangleBorder(
      side: const BorderSide(color: MaokaiColors.border),
      borderRadius: BorderRadius.circular(15),
    ),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: FocusTraversalGroup(
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                ?action,
              ],
            ),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      ),
    ),
  );
}
