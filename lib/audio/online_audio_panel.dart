import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../playback/playback_controller.dart';
import '../playback/player_panels.dart';
import '../storage/network_storage.dart';
import '../storage/storage_models.dart';
import '../subtitles/online_subtitles.dart';
import '../subtitles/web_client.dart';
import '../ui/client_preferences.dart';
import '../ui/storage_prompts.dart';
import 'audio_sources.dart';
import 'mpv_audio.dart';

enum _Source { emby, web, storage }

class OnlineAudioPanel extends StatefulWidget {
  const OnlineAudioPanel({
    super.key,
    required this.player,
    required this.web,
    required this.audio,
    required this.television,
    required this.onClose,
    this.preferences,
    this.storage,
  });

  final PlaybackController player;
  final MpvAudio audio;
  final WebClient web;
  final bool television;
  final VoidCallback onClose;
  final PreferenceStore? preferences;
  final NetworkStorage? storage;

  @override
  State<OnlineAudioPanel> createState() => _OnlineAudioPanelState();
}

class _OnlineAudioPanelState extends State<OnlineAudioPanel>
    with StoragePromptDialogs {
  static const _key = 'online_audio.providers';
  late final _preferences = widget.preferences ?? SharedPreferenceStore();
  late final _storage = widget.storage ?? NetworkStorage();
  late final _info = subtitleSearchInfo(widget.player.item);
  late final _query = TextEditingController(text: subtitleKeyword(_info));
  late _Source _source = _emby ? _Source.emby : _Source.storage;
  bool get _emby =>
      widget.player.directMedia == null &&
      widget.player.account.token.isNotEmpty;
  MpvAudio get _audio => widget.audio;
  List<Uri> _endpoints = [];
  List<StorageConnection> _shares = [];
  StorageConnection? _share;
  String _path = '/';
  List<StorageEntry> _folders = [];
  List<AudioChoice> _results = [];
  List<AudioListing> _listings = [];
  bool _loading = false;
  int _revision = 0;
  String? _message;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search({
    _Source? source,
    StorageConnection? share,
    String path = '/',
    bool submit = false,
  }) async {
    final revision = ++_revision;
    bool current() => mounted && revision == _revision;
    setState(() {
      if (source != null) _source = source;
      _share = share;
      _path = path;
      _folders = [];
      _results = [];
      _listings = [];
      _shares = [];
      _message = null;
      _loading = true;
    });
    final player = widget.player;
    final query = _query.text.trim();
    try {
      switch (_source) {
        case _Source.emby:
          final result = await otherVersions(
            api: player.api,
            account: player.account,
            item: player.item,
            currentSource: player.plan!.source.id,
            known: player.sources,
          );
          if (!current()) return;
          _results = result;
        case _Source.web:
          final saved = await _preferences.read(_key);
          if (!current()) return;
          _endpoints = saved == null || saved.isEmpty
              ? []
              : saved.split('\n').map(audioEndpoint).take(5).toList();
          if (!submit) return;
          if (query.isEmpty) {
            _message = '请输入片名或关键词';
            return;
          }
          final failed = <String>[];
          Future<void> listings() async {
            try {
              final hits = await searchAudioListings(
                widget.web,
                query,
              ).timeout(const Duration(seconds: 20));
              if (current()) setState(() => _listings = hits);
            } catch (_) {
              failed.add('SubHD');
            }
          }
          await Future.wait([
            listings(),
            ..._endpoints.map((endpoint) async {
              try {
                final tracks = await searchAudioProvider(
                  widget.web,
                  endpoint,
                  query,
                  _info,
                ).timeout(const Duration(seconds: 20));
                if (current()) setState(() => _results.addAll(tracks));
              } catch (_) {
                failed.add(endpoint.host);
              }
            }),
          ]);
          if (current() && failed.isNotEmpty) {
            _message = '无法查询 ${failed.join("、")}';
          }
        case _Source.storage:
          if (share == null) {
            final shares = await _storage.repository.connections();
            if (!current()) return;
            _shares = shares.where(_storage.supports).toList();
            if (_shares.isEmpty) {
              _message = '请先在「媒体库 → 网络存储」添加 WebDAV、AList 等连接。';
            }
            return;
          }
          final listing = await searchShare(
            _storage,
            share,
            path,
            query,
            prompts: this,
          );
          if (!current()) return;
          _folders = listing.folders;
          _results = listing.tracks;
      }
      if (!current()) return;
      if (_results.isEmpty && _listings.isEmpty) {
        _message ??= switch (_source) {
          _Source.emby => '没有找到同片其他版本的内嵌音轨',
          _Source.storage => '此目录没有匹配的音轨，可清空关键词再搜索。',
          _Source.web => '未找到音轨或网页线索，可更换关键词重试。',
        };
      }
    } catch (_) {
      if (current()) _message = '读取失败，请检查连接和访问权限。';
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  void _submit() =>
      unawaited(_search(share: _share, path: _path, submit: true));

  Future<void> _address({required bool providers}) async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _AudioAddressDialog(
        providers: providers,
        initial: providers ? _endpoints.join('\n') : '',
      ),
    );
    if (!mounted || text == null) return;
    try {
      if (providers) {
        await _preferences.write(_key, text);
        if (mounted) await _search(source: _Source.web);
      } else {
        await _audio.use(remoteAudio(Uri.parse(text)));
      }
    } catch (_) {
      if (mounted) setState(() => _message = '无法使用此地址，请检查后重试。');
    }
  }

  Future<void> _openSite(bool subhd) async {
    final keyword = _query.text.trim();
    if (keyword.isEmpty) {
      setState(() => _message = '请先输入关键词');
      return;
    }
    final url = subhd
        ? subHdSearch(keyword)
        : Uri.https('www.bing.com', '/search', {
            'q': 'site:www.hdsay.net $keyword 音轨',
          });
    await _launch(url);
  }

  Future<void> _launch(Uri url) async {
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Some TVs have no browser.
    }
    if (mounted) setState(() => _message = '无法打开浏览器');
  }

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: Colors.white70),
    ),
  );

  Widget _choice(AudioChoice choice) {
    final length = choice.duration;
    final movie = widget.player.duration;
    final difference = length != null && movie > Duration.zero
        ? (length - movie).inSeconds
        : null;
    final selected = choice == _audio.active;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      selected: selected,
      leading: Icon(selected ? Icons.check_circle : Icons.play_circle_outline),
      title: Text(choice.label, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          choice.source,
          if (length != null) playerClock(length),
          if (difference != null && difference.abs() > 2)
            '时长相差 ${difference.abs()} 秒，可能不同步',
        ].join(' · '),
      ),
      enabled: !_audio.busy && !selected,
      onTap: () => unawaited(_audio.use(choice)),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _audio,
    builder: (context, _) {
      final ms = _audio.offset.inMilliseconds;
      const step = Duration(milliseconds: 100);
      return PlayerPanelFrame(
        title: '在线音轨',
        onClose: widget.onClose,
        trailing: IconButton(
          tooltip: '加载音频直链',
          icon: const Icon(Icons.add_link),
          onPressed: _audio.busy ? null : () => _address(providers: false),
        ),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
          children: [
            if (_audio.active case final active?) ...[
              ListTile(
                title: Text(
                  active.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  ms == 0 ? '无偏移' : '${ms < 0 ? "提前" : "延后"} ${ms.abs()} 毫秒',
                ),
              ),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  IconButton(
                    tooltip: '提前 100 毫秒',
                    icon: const Icon(Icons.remove),
                    onPressed: _audio.busy
                        ? null
                        : () => _audio.adjust(_audio.offset - step),
                  ),
                  TextButton(
                    onPressed: _audio.busy
                        ? null
                        : () => _audio.adjust(Duration.zero),
                    child: const Text('归零'),
                  ),
                  IconButton(
                    tooltip: '延后 100 毫秒',
                    icon: const Icon(Icons.add),
                    onPressed: _audio.busy
                        ? null
                        : () => _audio.adjust(_audio.offset + step),
                  ),
                  TextButton(
                    onPressed: _audio.busy ? null : () => _audio.restore(),
                    child: const Text('恢复原声'),
                  ),
                ],
              ),
            ],
            if (_audio.busy) const LinearProgressIndicator(),
            if (_audio.message case final message?) _note(message),
            Wrap(
              spacing: 6,
              children: [
                for (final (source, label) in [
                  if (_emby) (_Source.emby, 'Emby 其他版本'),
                  (_Source.storage, '网络存储'),
                  (_Source.web, '互联网'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: _source == source,
                    autofocus: widget.television && _source == source,
                    onSelected: (_) => _search(source: source),
                  ),
              ],
            ),
            if (_source == _Source.emby)
              _note('试听其他版本的声音，保留当前画面。会同时读取两份视频，剪辑不同可能导致音画不同步。'),
            if (_source == _Source.web || _share != null)
              Row(
                children: [
                  Expanded(
                    child: DpadTextField(
                      child: TextField(
                        controller: _query,
                        maxLength: 100,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText: '片名或关键词',
                          counterText: '',
                          suffixIcon: IconButton(
                            tooltip: '清空关键词',
                            icon: const Icon(Icons.clear),
                            onPressed: _query.clear,
                          ),
                        ),
                        onSubmitted: (_) => _submit(),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '搜索音轨',
                    onPressed: _loading ? null : _submit,
                    icon: const Icon(Icons.search),
                  ),
                ],
              ),
            if (_source == _Source.web) ...[
              TextButton.icon(
                onPressed: _loading ? null : () => _address(providers: true),
                icon: const Icon(Icons.settings_outlined),
                label: Text('配置音轨源（${_endpoints.length}）'),
              ),
              _note(
                _endpoints.isEmpty
                    ? '搜索会向 SubHD 发送关键词，查找网页线索。可另加已获授权的直连源。'
                    : '向 SubHD 查询关键词，同时向 ${_endpoints.map((e) => e.host).join("、")} 发送关键词、年份和季集号。',
              ),
            ],
            if (_source == _Source.storage) ...[
              for (final share in _shares)
                ListTile(
                  title: Text(share.title),
                  leading: const Icon(Icons.dns_outlined),
                  onTap: () => _search(share: share),
                ),
              if (_share case final share?) ...[
                ListTile(
                  title: Text(
                    '${share.title}  $_path',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  leading: const Icon(Icons.arrow_upward),
                  onTap: () => _search(
                    share: _path == '/' ? null : share,
                    path: parentStoragePath(_path),
                  ),
                ),
                for (final folder in _folders)
                  ListTile(
                    title: Text(folder.name),
                    leading: const Icon(Icons.folder_outlined),
                    onTap: () => _search(share: share, path: folder.path),
                  ),
              ],
            ],
            if (_loading) const LinearProgressIndicator(),
            if (_message case final message?) _note(message),
            if (_results.isNotEmpty) _note('选择音轨试听，随时可以恢复原声'),
            for (final choice in _results) _choice(choice),
            if (_source == _Source.web) ...[
              const Divider(),
              _note('网页线索 · 帖子可能只提供字幕，请在浏览器确认。'),
              for (final hit in _listings)
                ListTile(
                  title: Text(
                    hit.title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: const Text('SubHD · 查看原帖'),
                  trailing: const Icon(Icons.open_in_new),
                  onTap: () => _launch(hit.url),
                ),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => _openSite(true),
                    child: const Text('SubHD'),
                  ),
                  TextButton(
                    onPressed: () => _openSite(false),
                    child: const Text('HDSay（必应）'),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    },
  );
}

class _AudioAddressDialog extends StatefulWidget {
  const _AudioAddressDialog({required this.providers, required this.initial});
  final bool providers;
  final String initial;

  @override
  State<_AudioAddressDialog> createState() => _AudioAddressDialogState();
}

class _AudioAddressDialogState extends State<_AudioAddressDialog> {
  late final _input = TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _save() {
    try {
      final text = _input.text.trim();
      if (widget.providers) {
        final lines = text
            .split('\n')
            .where((line) => line.trim().isNotEmpty)
            .map(audioEndpoint)
            .toSet();
        if (lines.length > 5) throw const FormatException('最多设置 5 个音轨源');
        Navigator.pop(context, lines.join('\n'));
      } else {
        remoteAudio(Uri.parse(text));
        Navigator.pop(context, text);
      }
    } on FormatException catch (e) {
      setState(
        () => _error = widget.providers
            ? e.message
            : '请输入以 .mka、.ac3、.m4a 等结尾的 HTTP 或 HTTPS 音频直链',
      );
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.providers ? '配置音轨源' : '加载音频直链'),
    content: SingleChildScrollView(
      child: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.providers
                  ? '每行一个可信 HTTPS 查询接口，最多 5 个。接口需返回 audioTracks 列表。清空可移除。'
                  : '仅加载可信音频文件，不保存地址。',
            ),
            DpadTextField(
              child: TextField(
                controller: _input,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                maxLines: widget.providers ? 5 : 1,
                decoration: InputDecoration(
                  errorText: _error,
                  errorMaxLines: 3,
                  hintText: widget.providers
                      ? 'https://example.org/audio'
                      : 'https://example.org/track.mka',
                ),
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _save,
        child: Text(widget.providers ? '保存' : '试听'),
      ),
    ],
  );
}
