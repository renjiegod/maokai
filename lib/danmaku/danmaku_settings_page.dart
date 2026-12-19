import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../playback/player_extras.dart';
import '../subtitles/subtitle_settings_page.dart';
import '../subtitles/subtitle_style_page.dart';
import '../ui/tv_controls.dart';
import '../ui/widgets.dart' show TvDisplayScope;
import 'dandanplay_client.dart';
import 'danmaku_comment.dart';
import 'danmaku_panel.dart';
import 'danmaku_settings.dart';

/// The entries of the 弹幕与字幕 settings group.
class DanmakuSubtitleEntries extends StatelessWidget {
  const DanmakuSubtitleEntries({super.key, this.extras});

  final PlayerExtras? extras;

  @override
  Widget build(BuildContext context) {
    final services = extras ?? PlayerExtras.shared;
    return Column(
      children: [
        ListTile(
          leading: const Icon(Icons.comment_outlined),
          title: const Text('弹幕'),
          subtitle: const Text('弹幕服务器、显示效果和屏蔽词'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => DanmakuSettingsPage(store: services.danmaku),
            ),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.closed_caption_outlined),
          title: const Text('在线字幕'),
          subtitle: const Text('字幕来源和自动下载'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  OnlineSubtitleSettingsPage(store: services.subtitleSettings),
            ),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.format_size_rounded),
          title: const Text('字幕样式'),
          subtitle: const Text('字号、位置、颜色和边框'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => SubtitleStylePage(store: services.subtitleStyle),
            ),
          ),
        ),
      ],
    );
  }
}

class DanmakuSettingsPage extends StatefulWidget {
  const DanmakuSettingsPage({super.key, required this.store});

  final DanmakuStore store;

  @override
  State<DanmakuSettingsPage> createState() => _DanmakuSettingsPageState();
}

class _DanmakuSettingsPageState extends State<DanmakuSettingsPage> {
  final _server = TextEditingController();
  final _appId = TextEditingController();
  final _secret = TextEditingController();
  final _blocked = TextEditingController();
  bool _ready = false;

  DanmakuStore get _store => widget.store;
  DanmakuSettings get _settings => _store.settings;

  @override
  void initState() {
    super.initState();
    unawaited(
      _store.load().then((_) {
        if (!mounted) return;
        setState(() {
          // Leave the default as a hint so a pasted personal URL replaces it.
          _server.text = _settings.server == defaultDanmakuServer
              ? ''
              : _settings.server;
          _appId.text = _settings.appId;
          _secret.text = _store.appSecret;
          _blocked.text = _settings.blockWords.join(', ');
          _ready = true;
        });
      }),
    );
  }

  @override
  void dispose() {
    if (_ready) unawaited(_saveTexts());
    _server.dispose();
    _appId.dispose();
    _secret.dispose();
    _blocked.dispose();
    super.dispose();
  }

  Future<void> _saveTexts() async {
    final server = _server.text.trim();
    final secret = _secret.text.trim();
    final store = _store;
    await store.update(
      _settings.copyWith(
        server: server.isEmpty ? defaultDanmakuServer : server,
        appId: _appId.text.trim(),
        blockWords: parseBlockWords(_blocked.text),
      ),
    );
    if (secret != store.appSecret) {
      await store.setAppSecret(secret);
    }
  }

  void _set(DanmakuSettings next) => unawaited(_store.update(next));

  Widget _field(
    TextEditingController controller,
    String label, {
    String? helper,
    bool secret = false,
    int lines = 1,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: DpadTextField.tv(
      enabled: TvDisplayScope.isTelevision(context),
      child: TextField(
        controller: controller,
        obscureText: secret,
        autocorrect: !secret && controller != _server,
        enableSuggestions: !secret && controller != _server,
        onChanged: controller == _server ? (_) => setState(() {}) : null,
        minLines: lines,
        maxLines: secret ? 1 : lines,
        onSubmitted: (_) => unawaited(_saveTexts()),
        onTapOutside: (_) => unawaited(_saveTexts()),
        decoration: InputDecoration(
          labelText: label,
          hintText: controller == _server ? defaultDanmakuServer : null,
          errorText: controller != _server
              ? null
              : uhdDanmakuError(controller.text) ??
                    (_store.serverSaveFailed ? '无法保存 UHD 地址，请检查本机凭据存储。' : null),
          suffixIcon: controller == _server && controller.text.isNotEmpty
              ? IconButton(
                  tooltip: '清空弹幕服务器地址',
                  icon: const Icon(Icons.clear),
                  onPressed: () => setState(controller.clear),
                )
              : null,
          helperText: helper,
          helperMaxLines: 3,
          border: const OutlineInputBorder(),
        ),
      ),
    ),
  );

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    int divisions,
    void Function(double) changed,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Text(label),
      ),
      directionalSlider(
        TvDisplayScope.isTelevision(context),
        Slider(
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          onChanged: changed,
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('弹幕')),
    body: !_ready
        ? const Center(child: CircularProgressIndicator())
        : ListenableBuilder(
            listenable: _store,
            builder: (context, _) {
              final settings = _settings;
              final uhd = isUhdDanmakuServer(_server.text);
              return ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  SwitchListTile(
                    autofocus: true,
                    title: const Text('播放时显示弹幕'),
                    subtitle: const Text('也可以在播放器里随时开关。'),
                    value: settings.enabled,
                    onChanged: (value) =>
                        _set(settings.copyWith(enabled: value)),
                  ),
                  _field(
                    _server,
                    '弹幕服务器',
                    secret: uhd,
                    helper: uhd
                        ? 'UHD 个人弹幕地址仅保存在本机，无需 AppId 和 AppSecret。清空可恢复默认服务器。'
                        : '可粘贴 UHD 个人弹幕地址或自建 danmu_api 地址。留空使用弹弹play 官方服务器。',
                  ),
                  if (!uhd) ...[
                    _field(_appId, 'AppId'),
                    _field(
                      _secret,
                      'AppSecret',
                      helper:
                          '官方服务器需要向弹弹play 申请的 AppId 和 AppSecret；'
                          '留空时不签名，仅适用于无需认证的自建服务器。密钥保存在系统安全存储中。',
                      secret: true,
                    ),
                  ],
                  SwitchListTile(
                    title: const Text('自动匹配'),
                    subtitle: const Text('按剧名和集数自动查找弹幕'),
                    value: settings.autoMatch,
                    onChanged: (value) =>
                        _set(settings.copyWith(autoMatch: value)),
                  ),
                  SwitchListTile(
                    title: const Text('包含关联弹幕'),
                    subtitle: const Text('合并其他网站同一集的弹幕'),
                    value: settings.withRelated,
                    onChanged: (value) =>
                        _set(settings.copyWith(withRelated: value)),
                  ),
                  SwitchListTile(
                    title: const Text('记住手动匹配'),
                    subtitle: const Text('同一部剧的其他集沿用手动选择的作品'),
                    value: settings.rememberManual,
                    onChanged: (value) =>
                        _set(settings.copyWith(rememberManual: value)),
                  ),
                  const Divider(),
                  _slider(
                    '默认时间偏移 · ${danmakuOffsetLabel(settings.offset)}',
                    settings.offset.inMilliseconds / 1000,
                    -5,
                    5,
                    20,
                    (value) => _set(
                      settings.copyWith(
                        offset: Duration(milliseconds: (value * 1000).round()),
                      ),
                    ),
                  ),
                  _slider(
                    '字号 · ${settings.fontScale.toStringAsFixed(1)}×',
                    settings.fontScale,
                    0.5,
                    2,
                    15,
                    (value) => _set(settings.copyWith(fontScale: value)),
                  ),
                  _slider(
                    '速度 · ${settings.speed.toStringAsFixed(1)}×',
                    settings.speed,
                    0.5,
                    2,
                    15,
                    (value) => _set(settings.copyWith(speed: value)),
                  ),
                  _slider(
                    '不透明度 · ${(settings.opacity * 100).round()}%',
                    settings.opacity,
                    0.1,
                    1,
                    9,
                    (value) => _set(settings.copyWith(opacity: value)),
                  ),
                  ListTile(
                    title: const Text('显示区域'),
                    subtitle: Wrap(
                      spacing: 8,
                      children: [
                        for (final area in danmakuAreas)
                          ChoiceChip(
                            label: Text('${(area * 100).round()}%'),
                            selected: settings.area == area,
                            onSelected: (_) =>
                                _set(settings.copyWith(area: area)),
                          ),
                      ],
                    ),
                  ),
                  ListTile(
                    title: const Text('弹幕密度'),
                    subtitle: Wrap(
                      spacing: 8,
                      children: [
                        for (final density in DanmakuDensity.values)
                          ChoiceChip(
                            label: Text(
                              '${density.label}（最多 ${density.maxOnScreen} 条）',
                            ),
                            selected: settings.density == density,
                            onSelected: (_) =>
                                _set(settings.copyWith(density: density)),
                          ),
                      ],
                    ),
                  ),
                  SwitchListTile(
                    title: const Text('防止弹幕重叠'),
                    value: settings.preventOverlap,
                    onChanged: (value) =>
                        _set(settings.copyWith(preventOverlap: value)),
                  ),
                  _field(
                    _blocked,
                    '屏蔽词',
                    helper: '用逗号分隔，包含任一屏蔽词的弹幕不显示，不区分大小写。',
                    lines: 3,
                  ),
                ],
              );
            },
          ),
  );
}
