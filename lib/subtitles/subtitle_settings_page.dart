import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'subtitle_settings.dart';

class OnlineSubtitleSettingsPage extends StatefulWidget {
  const OnlineSubtitleSettingsPage({super.key, required this.store});

  final OnlineSubtitleSettingsStore store;

  @override
  State<OnlineSubtitleSettingsPage> createState() =>
      _OnlineSubtitleSettingsPageState();
}

class _OnlineSubtitleSettingsPageState
    extends State<OnlineSubtitleSettingsPage> {
  static const _languages = {'chi': '中文', 'eng': '英语', 'jpn': '日语'};

  @override
  void initState() {
    super.initState();
    unawaited(widget.store.load());
  }

  void _set(OnlineSubtitleSettings next) =>
      unawaited(widget.store.update(next));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('在线字幕')),
    body: ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final settings = widget.store.settings;
        return ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text('默认搜索的字幕来源'),
            ),
            for (final provider in onlineSubtitleProviders.entries)
              SwitchListTile(
                autofocus: provider.key == onlineSubtitleProviders.keys.first,
                title: Text(provider.value),
                subtitle: Text(switch (provider.key) {
                  'emby' => '由 Emby 服务器用它自己的字幕插件搜索和下载',
                  'xunlei' => '迅雷字幕库（非官方接口）',
                  _ => '机器翻译的中文字幕',
                }),
                value: settings.providers.contains(provider.key),
                onChanged: (value) => _set(
                  settings.copyWith(
                    providers: value
                        ? {...settings.providers, provider.key}
                        : ({...settings.providers}..remove(provider.key)),
                  ),
                ),
              ),
            ListTile(
              title: const Text('Emby 字幕语言'),
              subtitle: Wrap(
                spacing: 8,
                children: [
                  for (final language in _languages.entries)
                    ChoiceChip(
                      label: Text(language.value),
                      selected: settings.embyLanguage == language.key,
                      onSelected: (_) =>
                          _set(settings.copyWith(embyLanguage: language.key)),
                    ),
                ],
              ),
            ),
            const Divider(),
            SwitchListTile(
              title: const Text('自动下载字幕'),
              subtitle: const Text(
                '没有显示字幕时，自动下载匹配度很高的中文字幕。'
                '文件名标明带中文字幕的版本不会下载。',
              ),
              value: settings.autoFetch,
              onChanged: (value) => _set(settings.copyWith(autoFetch: value)),
            ),
          ],
        );
      },
    ),
  );
}
