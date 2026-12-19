import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../playback/player_panels.dart';
import '../ui/tv_controls.dart';
import 'online_subtitle_session.dart';
import 'online_subtitles.dart';
import 'subtitle_library.dart';
import 'subtitle_settings.dart';

String _offsetLabel(Duration offset) {
  final seconds = offset.inMilliseconds / 1000;
  if (seconds == 0) return '无偏移';
  return '${seconds > 0 ? '延后' : '提前'} ${seconds.abs().toStringAsFixed(1)} 秒';
}

/// Searches online subtitles for the title on screen and manages the ones
/// saved for it.
class OnlineSubtitlePanel extends StatefulWidget {
  const OnlineSubtitlePanel({
    super.key,
    required this.session,
    required this.television,
    required this.onClose,
  });

  final OnlineSubtitleSession session;
  final bool television;
  final VoidCallback onClose;

  @override
  State<OnlineSubtitlePanel> createState() => _OnlineSubtitlePanelState();
}

class _OnlineSubtitlePanelState extends State<OnlineSubtitlePanel> {
  late final _keyword = TextEditingController(text: widget.session.keyword);

  OnlineSubtitleSession get _session => widget.session;

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  String _providerName(String id) =>
      onlineSubtitleProviders[id] ??
      _session.available
          .where((provider) => provider.id == id)
          .firstOrNull
          ?.label ??
      id;

  void _search() {
    _session.setKeyword(_keyword.text);
    unawaited(_session.search());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) {
      final muted = Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: Colors.white60);
      return PlayerPanelFrame(
        title: '在线字幕',
        onClose: widget.onClose,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: DpadTextField.tv(
                      enabled: widget.television,
                      child: TextField(
                        controller: _keyword,
                        textInputAction: TextInputAction.search,
                        onChanged: _session.setKeyword,
                        onSubmitted: (_) => _search(),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '搜索关键词',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: '搜索字幕',
                    autofocus: widget.television,
                    onPressed: _session.searching ? null : _search,
                    icon: const Icon(Icons.search_rounded),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final provider in _session.available)
                    FilterChip(
                      label: Text(_providerName(provider.id)),
                      selected: _session.providers.contains(provider.id),
                      onSelected: (_) => _session.toggleProvider(provider.id),
                    ),
                ],
              ),
            ),
            if (_session.message case final String message)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(message, style: muted),
              ),
            if (_session.saved.isNotEmpty) ...[
              _heading(context, '已保存的字幕'),
              for (final entry in _session.saved) _savedTile(entry, muted),
            ],
            _heading(context, '搜索结果'),
            ..._results(muted),
          ],
        ),
      );
    },
  );

  Widget _heading(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
    child: Text(text, style: Theme.of(context).textTheme.labelLarge),
  );

  Widget _savedTile(SavedSubtitle entry, TextStyle? muted) {
    final shown = _session.isShown(entry);
    const step = Duration(milliseconds: 500);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Material(
        color: shown
            ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(entry.name, maxLines: 2, overflow: TextOverflow.ellipsis),
              Text(
                [
                  _providerName(entry.provider),
                  entry.format.toUpperCase(),
                  _offsetLabel(entry.offset),
                  if (entry.preferred) '首选',
                  if (shown) '正在显示',
                ].join(' · '),
                style: muted,
              ),
              Wrap(
                children: [
                  IconButton(
                    tooltip: shown ? '重新加载字幕' : '加载字幕',
                    onPressed: () => unawaited(_session.attach(entry)),
                    icon: Icon(
                      shown
                          ? Icons.check_circle_rounded
                          : Icons.play_circle_outline,
                    ),
                  ),
                  IconButton(
                    tooltip: entry.preferred ? '取消首选' : '设为首选',
                    onPressed: () => unawaited(
                      _session.setPreferred(entry, !entry.preferred),
                    ),
                    icon: Icon(
                      entry.preferred
                          ? Icons.star_rounded
                          : Icons.star_border_rounded,
                    ),
                  ),
                  IconButton(
                    tooltip: '字幕提前 0.5 秒',
                    onPressed: () => unawaited(
                      _session.setOffset(entry, entry.offset - step),
                    ),
                    icon: const Icon(Icons.fast_rewind_rounded),
                  ),
                  IconButton(
                    tooltip: '字幕延后 0.5 秒',
                    onPressed: () => unawaited(
                      _session.setOffset(entry, entry.offset + step),
                    ),
                    icon: const Icon(Icons.fast_forward_rounded),
                  ),
                  IconButton(
                    tooltip: '删除字幕',
                    onPressed: () => unawaited(_session.delete(entry)),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _results(TextStyle? muted) {
    if (_session.searching) {
      return const [
        Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    return [
      for (final error in _session.errors.entries)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
          child: Text(
            '${_providerName(error.key)}：${error.value}',
            style: muted?.copyWith(color: Colors.orange.shade200),
          ),
        ),
      if (!_session.searched)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text('确认关键词后点搜索。', style: muted),
        )
      else if (_session.results.isEmpty)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text('没有找到字幕，换个关键词试试。', style: muted),
        ),
      for (final result in _session.results)
        ListTile(
          title: Text(
            result.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            [
              _providerName(result.provider),
              '${subtitleScoreLabel(result.score)} ${result.score}',
              if (result.format case final String format) format.toUpperCase(),
              ?result.detail,
            ].join(' · '),
          ),
          trailing: _session.downloading == result.id
              ? const SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                )
              : const Icon(Icons.download_rounded),
          onTap: _session.downloading != null
              ? null
              : () => unawaited(_session.download(result)),
        ),
    ];
  }
}
