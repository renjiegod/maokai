import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../playback/player_panels.dart';
import '../ui/tv_controls.dart';
import 'dandanplay_client.dart';
import 'danmaku_session.dart';
import 'danmaku_settings.dart';

String danmakuOffsetLabel(Duration offset) {
  final seconds = offset.inMilliseconds / 1000;
  if (seconds == 0) return '原始时间';
  return '${seconds > 0 ? '延后' : '提前'} ${seconds.abs().toStringAsFixed(1)} 秒';
}

/// Danmaku status, matching, time offset and display options, beside or
/// below the video.
class DanmakuPanel extends StatefulWidget {
  const DanmakuPanel({
    super.key,
    required this.session,
    required this.television,
    required this.onClose,
  });

  final DanmakuSession session;
  final bool television;
  final VoidCallback onClose;

  @override
  State<DanmakuPanel> createState() => _DanmakuPanelState();
}

enum _Stage { main, titles, episodes }

class _DanmakuPanelState extends State<DanmakuPanel> {
  late final _keyword = TextEditingController(
    text: widget.session.target?.keyword ?? '',
  );
  _Stage _stage = _Stage.main;
  Future<List<DandanAnime>>? _titles;
  DandanAnime? _anime;
  Future<List<DandanEpisode>>? _episodes;

  DanmakuSession get _session => widget.session;
  DanmakuSettings get _settings => _session.settings;

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  void _search() {
    final keyword = _keyword.text.trim();
    if (keyword.isEmpty) return;
    setState(() {
      _stage = _Stage.titles;
      _titles = _session.search(keyword);
    });
  }

  void _back() => setState(() {
    _stage = _stage == _Stage.episodes ? _Stage.titles : _Stage.main;
  });

  void _set(DanmakuSettings next) => unawaited(_session.updateSettings(next));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) => PlayerPanelFrame(
      title: switch (_stage) {
        _Stage.main => '弹幕',
        _Stage.titles => '手动匹配 · 选择作品',
        _Stage.episodes => _anime?.title ?? '选择分集',
      },
      onClose: widget.onClose,
      trailing: _stage == _Stage.main
          ? null
          : IconButton(
              tooltip: '返回上一步',
              onPressed: _back,
              icon: const Icon(Icons.arrow_back_rounded),
            ),
      child: switch (_stage) {
        _Stage.main => _main(context),
        _Stage.titles => _titleList(),
        _Stage.episodes => _episodeList(),
      },
    ),
  );

  Widget _main(BuildContext context) {
    final settings = _settings;
    final muted = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Colors.white60);
    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      children: [
        SwitchListTile(
          autofocus: widget.television,
          title: const Text('显示弹幕'),
          value: settings.enabled,
          onChanged: (value) => unawaited(_session.setEnabled(value)),
        ),
        _status(context),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              FilledButton.tonalIcon(
                onPressed: () => setState(() {
                  _keyword.text = _session.target?.keyword ?? _keyword.text;
                  _stage = _Stage.titles;
                  _titles = null;
                }),
                icon: const Icon(Icons.manage_search_rounded, size: 18),
                label: const Text('手动匹配'),
              ),
              OutlinedButton.icon(
                onPressed: _session.busy || _session.target == null
                    ? null
                    : () => unawaited(_session.rematch(forget: true)),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重新自动匹配'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _heading(context, '时间偏移 · ${danmakuOffsetLabel(_session.offset)}'),
        directionalSlider(
          widget.television,
          Slider(
            min: -5,
            max: 5,
            divisions: 20,
            label: danmakuOffsetLabel(_session.offset),
            value: (_session.offset.inMilliseconds / 1000).clamp(-5.0, 5.0),
            onChanged: (value) => _session.setOffset(
              Duration(milliseconds: (value * 1000).round()),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _session.offsetSaved ? '已是本剧默认偏移' : '仅本次播放有效',
                  style: muted,
                ),
              ),
              TextButton(
                onPressed: _session.offsetSaved || _session.target == null
                    ? null
                    : () => unawaited(_session.saveOffsetForSeries()),
                child: const Text('保存为本剧默认'),
              ),
            ],
          ),
        ),
        const Divider(height: 24),
        _heading(context, '不透明度 · ${(settings.opacity * 100).round()}%'),
        directionalSlider(
          widget.television,
          Slider(
            min: 0.1,
            max: 1,
            divisions: 9,
            value: settings.opacity,
            onChanged: (value) => _set(settings.copyWith(opacity: value)),
          ),
        ),
        _heading(context, '字号 · ${settings.fontScale.toStringAsFixed(1)}×'),
        directionalSlider(
          widget.television,
          Slider(
            min: 0.5,
            max: 2,
            divisions: 15,
            value: settings.fontScale,
            onChanged: (value) => _set(settings.copyWith(fontScale: value)),
          ),
        ),
        _heading(context, '速度 · ${settings.speed.toStringAsFixed(1)}×'),
        directionalSlider(
          widget.television,
          Slider(
            min: 0.5,
            max: 2,
            divisions: 15,
            value: settings.speed,
            onChanged: (value) => _set(settings.copyWith(speed: value)),
          ),
        ),
        _heading(context, '显示区域'),
        _chips([
          for (final area in danmakuAreas)
            (
              label: '${(area * 100).round()}%',
              selected: settings.area == area,
              onSelected: () => _set(settings.copyWith(area: area)),
            ),
        ]),
        _heading(context, '密度'),
        _chips([
          for (final density in DanmakuDensity.values)
            (
              label: density.label,
              selected: settings.density == density,
              onSelected: () => _set(settings.copyWith(density: density)),
            ),
        ]),
        SwitchListTile(
          title: const Text('防止弹幕重叠'),
          value: settings.preventOverlap,
          onChanged: (value) => _set(settings.copyWith(preventOverlap: value)),
        ),
      ],
    );
  }

  Widget _heading(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
    child: Text(text, style: Theme.of(context).textTheme.labelLarge),
  );

  Widget _chips(
    List<({String label, bool selected, VoidCallback onSelected})> chips,
  ) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
    child: Wrap(
      spacing: 8,
      children: [
        for (final chip in chips)
          ChoiceChip(
            label: Text(chip.label),
            selected: chip.selected,
            onSelected: (_) => chip.onSelected(),
          ),
      ],
    ),
  );

  Widget _status(BuildContext context) {
    final match = _session.match;
    final (IconData icon, String title, String? detail) = switch (_session) {
      DanmakuSession(enabled: false) => (
        Icons.comments_disabled_outlined,
        '弹幕已关闭',
        '打开后自动匹配当前影片的弹幕。',
      ),
      DanmakuSession(busy: true) => (
        Icons.hourglass_top_rounded,
        _session.message ?? '正在加载弹幕…',
        _session.target?.keyword,
      ),
      _ when match != null && _session.status == DanmakuStatus.ready => (
        Icons.check_circle_outline_rounded,
        '${match.anime.title} · ${match.episode.title}',
        [
          '${match.count} 条弹幕',
          if (_session.comments.length != match.count)
            '屏蔽后 ${_session.comments.length} 条',
          match.manual ? '手动匹配' : '自动匹配',
          ?_session.message,
        ].join(' · '),
      ),
      _ => (
        Icons.info_outline_rounded,
        _session.message ?? '尚未匹配弹幕',
        _session.target == null ? null : '关键词：${_session.target!.keyword}',
      ),
    };
    return ListTile(
      leading: _session.busy
          ? const SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            )
          : Icon(icon),
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: detail == null ? null : Text(detail),
    );
  }

  Widget _message(String text, {Widget? action}) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, height: 1.5),
          ),
          if (action != null) ...[const SizedBox(height: 12), action],
        ],
      ),
    ),
  );

  Widget _searchField() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
    child: Row(
      children: [
        Expanded(
          child: DpadTextField.tv(
            enabled: widget.television,
            child: TextField(
              controller: _keyword,
              autofocus: !widget.television,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                isDense: true,
                hintText: '作品名称',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        IconButton.filled(
          tooltip: '搜索弹幕作品',
          autofocus: widget.television,
          onPressed: _search,
          icon: const Icon(Icons.search_rounded),
        ),
      ],
    ),
  );

  Widget _titleList() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _searchField(),
      Expanded(
        child: _titles == null
            ? _message('输入作品名称后搜索。')
            : FutureBuilder<List<DandanAnime>>(
                future: _titles,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return _message('搜索失败：${snapshot.error}');
                  }
                  final titles = snapshot.data;
                  if (titles == null) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (titles.isEmpty) return _message('没有找到作品，换个关键词试试。');
                  return ListView.builder(
                    itemCount: titles.length,
                    itemBuilder: (context, index) {
                      final anime = titles[index];
                      return ListTile(
                        title: Text(anime.title),
                        subtitle: Text(
                          [
                            if (anime.typeDescription.isNotEmpty)
                              anime.typeDescription,
                            if (anime.episodeCount case final int count)
                              '$count 集',
                          ].join(' · '),
                        ),
                        onTap: () => setState(() {
                          _anime = anime;
                          _stage = _Stage.episodes;
                          _episodes = _session.episodes(anime);
                        }),
                      );
                    },
                  );
                },
              ),
      ),
    ],
  );

  Widget _episodeList() => FutureBuilder<List<DandanEpisode>>(
    future: _episodes,
    builder: (context, snapshot) {
      if (snapshot.hasError) return _message('读取分集失败：${snapshot.error}');
      final episodes = snapshot.data;
      if (episodes == null) {
        return const Center(child: CircularProgressIndicator());
      }
      if (episodes.isEmpty) return _message('这部作品没有分集。');
      final wanted = _session.target?.episode;
      return ListView.builder(
        itemCount: episodes.length,
        itemBuilder: (context, index) {
          final episode = episodes[index];
          return ListTile(
            autofocus: widget.television && index == 0,
            selected: episode.number != null && episode.number == wanted,
            title: Text(episode.title),
            onTap: () {
              final anime = _anime;
              if (anime == null) return;
              unawaited(_session.choose(anime, episode, episodes));
              setState(() => _stage = _Stage.main);
            },
          );
        },
      );
    },
  );
}
