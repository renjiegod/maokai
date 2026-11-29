import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'app_controller.dart';
import 'server_form.dart';
import 'theme.dart';
import 'widgets.dart';

class SettingsView extends StatefulWidget {
  const SettingsView({
    super.key,
    required this.controller,
    required this.account,
    required this.television,
  });

  final AppController controller;
  final EmbyAccount account;
  final bool television;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  late Future<List<EmbyRoute>> _routes;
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

  @override
  void initState() {
    super.initState();
    _routes = _loadRoutes();
  }

  Future<List<EmbyRoute>> _loadRoutes() async {
    try {
      return await _controller.store.routes(_account);
    } catch (error, stack) {
      throw recordFailure(error, stack, operation: '读取 Emby 连接线路');
    }
  }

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
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ServerFormPage(
          controller: _controller,
          television: widget.television,
          existingAccount: routeOnly ? _account : null,
        ),
      ),
    );
    if (mounted) {
      setState(() => _routes = _loadRoutes());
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
    final confirmed = await _confirm('删除线路', _routeText(route), '删除');
    if (!mounted || !confirmed) return;
    await _action('删除 Emby 线路', () async {
      await _controller.store.removeRoute(_account, route);
      if (route.key == _account.route.key) {
        final remaining = await _controller.store.activeAccount();
        if (remaining != null) await _controller.select(remaining);
      }
      if (mounted) setState(() => _routes = _loadRoutes());
    });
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

  String _routeText(EmbyRoute route) {
    final proxy = route.proxy;
    return proxy == null ? '直连' : 'HTTP 代理 · ${proxy.host}:${proxy.port}';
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
            FutureBuilder<List<EmbyRoute>>(
              future: _routes,
              builder: (context, snapshot) {
                final routes = snapshot.data;
                if (routes == null) {
                  return snapshot.hasError
                      ? RetryMessage(
                          error: snapshot.error,
                          retry: () => setState(() => _routes = _loadRoutes()),
                        )
                      : const LinearProgressIndicator();
                }
                return Column(
                  children: [
                    for (final route in routes)
                      ListTile(
                        key: ValueKey(route.key),
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          route.proxy == null
                              ? Icons.language
                              : Icons.lan_outlined,
                          color: MaokaiColors.accent,
                        ),
                        title: Text(
                          _routeText(route),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          route.baseUri.toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: _working || route.key == _account.route.key
                            ? null
                            : () => _action(
                                '切换 Emby 线路',
                                () => _controller.select(
                                  _account.withRoute(route),
                                ),
                              ),
                        trailing: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (route.key == _account.route.key)
                              const Icon(
                                Icons.check_rounded,
                                color: MaokaiColors.accent,
                                size: 19,
                              ),
                            if (routes.length > 1)
                              IconButton(
                                onPressed: _working
                                    ? null
                                    : () => _removeRoute(route),
                                tooltip: '删除线路',
                                icon: const Icon(Icons.delete_outline_rounded),
                              ),
                          ],
                        ),
                      ),
                  ],
                );
              },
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
              onChanged: _working
                  ? null
                  : (enabled) => _action(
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
              onChanged: _working
                  ? null
                  : (enabled) => _action(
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
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('串流码率上限'),
              trailing: DropdownButton<int>(
                value: _bitrates.containsKey(settings.bitrate)
                    ? settings.bitrate
                    : 0,
                onChanged: _working || settings.originalOnly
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
          ],
        ),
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
