import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../ui/detail_widgets.dart';
import '../ui/episode_pages.dart';
import '../ui/media_widgets.dart' show episodeLabel;
import '../ui/tv_controls.dart';
import '../ui/widgets.dart';

import 'dart:io';

import 'playback_controller.dart';
import 'playback_plan.dart';
import 'player_engine.dart';
import 'subtitle_cues.dart';

/// Lists the player can show over the video.
enum PlayerPanel {
  chapters,
  episodes,
  timeline,
  danmaku,
  onlineSubtitles,
  onlineAudio,
  subtitleStyle,
}

String playerClock(Duration value) {
  final negative = value.isNegative;
  final time = value.abs();
  final hour = time.inHours;
  final minute = time.inMinutes.remainder(60).toString().padLeft(2, '0');
  final second = time.inSeconds.remainder(60).toString().padLeft(2, '0');
  final clock = hour > 0 ? '$hour:$minute:$second' : '$minute:$second';
  return negative ? '-$clock' : clock;
}

const _panelColor = Color(0xF20E1418);

/// Shows a panel beside the video on wide screens and in landscape, and in
/// the letterbox below the video on portrait phones. Tapping outside closes
/// it.
class PlayerPanelFrame extends StatelessWidget {
  const PlayerPanelFrame({
    super.key,
    required this.title,
    required this.onClose,
    required this.child,
    this.trailing,
  });

  final String title;
  final VoidCallback onClose;
  final Widget child;
  final Widget? trailing;

  static bool sideways(Size size) =>
      size.width >= 720 || size.width > size.height;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final size = bounds.biggest;
      // Scaffold shrinks the body for the keyboard. Moving the panel into
      // a different subtree here would dispose the focused search field.
      final window = MediaQuery.sizeOf(context);
      final side = sideways(window);
      final compact = size.height < window.height - 80;
      // Its own scope lets a row's autofocus take focus from the player's
      // shortcut handler on TV.
      final panel = FocusScope(child: _panelBody(context, side));
      // A 16:9 picture leaves this much black below it on a portrait phone.
      final letterbox = (size.height - size.width * 9 / 16) / 2;
      return Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onClose,
            ),
          ),
          if (side)
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: math.min(420, size.width * 0.46),
              child: SafeArea(
                left: false,
                child: Padding(padding: const EdgeInsets.all(12), child: panel),
              ),
            )
          else
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: compact
                  ? size.height
                  : math.max(letterbox, size.height * 0.45),
              child: SafeArea(top: compact, child: panel),
            ),
        ],
      );
    },
  );

  Widget _panelBody(BuildContext context, bool side) => Material(
    color: _panelColor,
    clipBehavior: Clip.antiAlias,
    borderRadius: side
        ? BorderRadius.circular(16)
        : const BorderRadius.vertical(top: Radius.circular(18)),
    child: FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 6, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                ?trailing,
                IconButton(
                  tooltip: '关闭',
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          Expanded(child: child),
        ],
      ),
    ),
  );
}

/// Scrolls a fixed-extent list so that [index] sits near the middle.
double centeredOffset(int index, double extent, double viewport) =>
    math.max(0, index * extent - (viewport - extent) / 2);

class _PanelRow extends StatelessWidget {
  const _PanelRow({
    required this.selected,
    required this.onTap,
    required this.child,
    this.autofocus = false,
  });

  final bool selected;
  final VoidCallback onTap;
  final Widget child;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Material(
        color: selected ? accent.withValues(alpha: 0.16) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: autofocus,
          onTap: onTap,
          focusColor: accent.withValues(alpha: 0.28),
          child: child,
        ),
      ),
    );
  }
}

/// Chapters with their stills; choosing one jumps there.
class ChaptersPanel extends StatefulWidget {
  const ChaptersPanel({
    super.key,
    required this.controller,
    required this.television,
    required this.onClose,
  });

  final PlaybackController controller;
  final bool television;
  final VoidCallback onClose;

  @override
  State<ChaptersPanel> createState() => _ChaptersPanelState();
}

class _ChaptersPanelState extends State<ChaptersPanel> {
  static const _extent = 78.0;
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlayerPanelFrame(
    title: '章节',
    onClose: widget.onClose,
    child: ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final player = widget.controller;
        final chapters = player.item.mediaSegments;
        final current = player.chapterIndex;
        return LayoutBuilder(
          builder: (context, bounds) {
            _scroll ??= ScrollController(
              initialScrollOffset: centeredOffset(
                math.max(current, 0),
                _extent,
                bounds.maxHeight,
              ),
            );
            return ListView.builder(
              controller: _scroll,
              itemExtent: _extent,
              padding: const EdgeInsets.only(bottom: 10),
              itemCount: chapters.length,
              itemBuilder: (context, index) {
                final chapter = chapters[index];
                final start = fromTicks(chapter.startTicks);
                return _PanelRow(
                  selected: index == current,
                  autofocus: widget.television && index == math.max(current, 0),
                  onTap: () {
                    unawaited(player.seek(start));
                    widget.onClose();
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 104,
                          child: AspectRatio(
                            aspectRatio: 16 / 9,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(7),
                              child: _ChapterImage(
                                controller: player,
                                chapter: chapter,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                chapter.name.trim().isEmpty
                                    ? '第 ${index + 1} 章'
                                    : chapter.name.trim(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: index == current
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                playerClock(start),
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    ),
  );
}

class _ChapterImage extends StatefulWidget {
  const _ChapterImage({required this.controller, required this.chapter});

  final PlaybackController controller;
  final EmbyMediaSegment chapter;

  @override
  State<_ChapterImage> createState() => _ChapterImageState();
}

class _ChapterImageState extends State<_ChapterImage> {
  final _request = CancelToken();
  late final Future<Uint8List?> _image = widget.controller.api
      .chapterImage(
        widget.controller.account,
        widget.controller.item,
        widget.chapter,
        width: 320,
        cancelToken: _request,
      )
      .catchError((Object _) => null);

  @override
  void dispose() {
    _request.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _image,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes == null) {
        return const ColoredBox(
          color: Color(0xFF1C2931),
          child: Center(
            child: Icon(Icons.image_outlined, color: Colors.white38, size: 20),
          ),
        );
      }
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF1C2931)),
      );
    },
  );
}

/// The episodes of the queue; choosing one plays it.
class EpisodesPanel extends StatelessWidget {
  const EpisodesPanel({
    super.key,
    required this.controller,
    required this.television,
    required this.onClose,
  });

  final PlaybackController controller;
  final bool television;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => PlayerPanelFrame(
    title: '选集',
    onClose: onClose,
    child: EpisodePages(
      items: controller.queue,
      target: controller.index,
      inPanel: true,
      builder: (context, start, end) => _QueuePage(
        key: ValueKey(start),
        controller: controller,
        television: television,
        onClose: onClose,
        start: start,
        end: end,
      ),
    ),
  );
}

/// Each range opens at the top, or centered on the current episode.
class _QueuePage extends StatefulWidget {
  const _QueuePage({
    super.key,
    required this.controller,
    required this.television,
    required this.onClose,
    required this.start,
    required this.end,
  });

  final PlaybackController controller;
  final bool television;
  final VoidCallback onClose;
  final int start;
  final int end;

  @override
  State<_QueuePage> createState() => _QueuePageState();
}

class _QueuePageState extends State<_QueuePage> {
  static const _extent = 82.0;
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.controller;
    final queue = player.queue;
    final current = player.index;
    return LayoutBuilder(
      builder: (context, bounds) {
        _scroll ??= ScrollController(
          initialScrollOffset: centeredOffset(
            current >= widget.start && current < widget.end
                ? current - widget.start
                : 0,
            _extent,
            bounds.maxHeight,
          ),
        );
        return ListView.builder(
          controller: _scroll,
          itemExtent: _extent,
          padding: const EdgeInsets.only(bottom: 10),
          itemCount: widget.end - widget.start,
          itemBuilder: (context, row) {
            final index = row + widget.start;
            final entry = queue[index];
            final playing = index == current;
            final runtime = entry.runtimeTicks ?? 0;
            return _PanelRow(
              selected: playing,
              autofocus: widget.television && playing,
              onTap: () {
                if (!playing) unawaited(player.jumpTo(entry));
                widget.onClose();
              },
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Row(
                  children: [
                    SizedBox(
                      width: 112,
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(7),
                          child: EmbyArtwork(
                            api: player.api,
                            account: player.account,
                            item: entry,
                            width: 320,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            episodeLabel(entry, withName: true),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: playing
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            [
                              if (playing) '正在播放',
                              if (runtime >= 600000000) runtimeLabel(runtime),
                            ].join(' · '),
                            style: TextStyle(
                              fontSize: 12,
                              color: playing
                                  ? Theme.of(context).colorScheme.primary
                                  : Colors.white70,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (entry.userData.played)
                      Padding(
                        padding: const EdgeInsets.only(left: 6, right: 4),
                        child: Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: Theme.of(context).colorScheme.primary,
                          semanticLabel: '已观看',
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// The subtitle as a list of lines: follows playback, jumps to a line on
/// selection and searches the dialogue.
class SubtitleTimelinePanel extends StatefulWidget {
  const SubtitleTimelinePanel({
    super.key,
    required this.controller,
    required this.television,
    required this.onClose,
  });

  final PlaybackController controller;
  final bool television;
  final VoidCallback onClose;

  @override
  State<SubtitleTimelinePanel> createState() => _SubtitleTimelinePanelState();
}

class _SubtitleTimelinePanelState extends State<SubtitleTimelinePanel> {
  static const _extent = 64.0;

  /// Parsed subtitles of recently opened streams, so reopening is instant.
  static final _cache = <String, List<SubtitleCue>>{};

  final _search = TextEditingController();
  final _scroll = ScrollController();
  CancelToken? _request;
  int? _streamIndex;
  Future<List<SubtitleCue>>? _cues;
  String _query = '';
  bool _follow = true;
  int _shown = -1;
  String? _itemKey;

  PlaybackController get _player => widget.controller;

  @override
  void initState() {
    super.initState();
    _player.addListener(_onPlayback);
    _choose(_preferredStream());
  }

  @override
  void dispose() {
    _player.removeListener(_onPlayback);
    _request?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String get _sourceKey =>
      '${_player.account.key}|${_player.item.id}|${_player.plan?.source.id}';

  /// Emby's text streams, then subtitle files attached while playing.
  List<EmbyMediaStream> get _streams => [
    ..._player.textSubtitles,
    for (final file in _player.attachedSubtitles)
      EmbyMediaStream(
        index: file.index,
        type: 'Subtitle',
        codec: 'srt',
        title: file.label,
        isExternal: true,
      ),
  ];

  PlayerSubtitle? _attached(int index) => _player.attachedSubtitles
      .where((file) => file.index == index)
      .firstOrNull;

  int? _preferredStream() {
    final streams = _streams;
    final attached = _player.attachedSubtitleShown;
    if (attached != null && streams.any((stream) => stream.index == attached)) {
      return attached;
    }
    final onScreen = _player.subtitleStreamIndex;
    if (streams.any((stream) => stream.index == onScreen)) return onScreen;
    return (streams.where(isChineseSubtitle).firstOrNull ?? streams.firstOrNull)
        ?.index;
  }

  void _choose(int? index) {
    _request?.cancel();
    _itemKey = _sourceKey;
    _streamIndex = index;
    _shown = -1;
    _follow = true;
    if (index == null) {
      _cues = null;
      return;
    }
    final file = _attached(index);
    final key = file == null ? '$_sourceKey|$index' : 'file|${file.url}';
    final cached = _cache[key];
    if (cached != null) {
      _cues = Future.value(cached);
      return;
    }
    if (file != null) {
      _cues = File.fromUri(file.url).readAsString().then((text) {
        final cues = parseSubtitles(text);
        if (_cache.length >= 6) _cache.remove(_cache.keys.first);
        _cache[key] = cues;
        return cues;
      });
      return;
    }
    final source = _player.plan?.source;
    final stream = _player.textSubtitles
        .where((candidate) => candidate.index == index)
        .firstOrNull;
    if (source == null || stream == null) {
      _cues = null;
      return;
    }
    final request = CancelToken();
    _request = request;
    final codec = stream.codec?.toLowerCase();
    _cues = _player.api
        .subtitleText(
          _player.account,
          itemId: _player.item.id,
          mediaSourceId: source.id,
          streamIndex: index,
          // Asking for another format makes Emby convert, which also
          // normalizes the text encoding.
          format: codec == 'vtt' || codec == 'webvtt' ? 'srt' : 'vtt',
          cancelToken: request,
        )
        .then((text) {
          final cues = parseSubtitles(text);
          if (_cache.length >= 6) _cache.remove(_cache.keys.first);
          _cache[key] = cues;
          return cues;
        });
  }

  /// Keeps the current line in view while playback moves on.
  void _onPlayback() {
    if (!mounted) return;
    if (_itemKey != _sourceKey) {
      // The episode or version changed under the panel.
      setState(() => _choose(_preferredStream()));
      return;
    }
    setState(() {});
  }

  Duration get _offset => _player.subtitleOffset;

  void _jump(SubtitleCue cue) {
    setState(() => _follow = true);
    unawaited(_player.seek(cue.start + _offset));
  }

  void _scrollTo(int index) {
    if (!_scroll.hasClients) return;
    final target = centeredOffset(
      index,
      _extent,
      _scroll.position.viewportDimension,
    ).clamp(0.0, _scroll.position.maxScrollExtent);
    if ((target - _scroll.offset).abs() < 1) return;
    unawaited(
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  String _streamLabel(EmbyMediaStream stream) {
    final title = stream.title?.trim();
    if (title != null && title.isNotEmpty) return title;
    return [
      stream.language ?? '字幕 ${stream.index}',
      if (stream.codec case final String codec) codec.toUpperCase(),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final streams = _streams;
    return PlayerPanelFrame(
      title: '字幕时间线',
      onClose: widget.onClose,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (streams.length > 1)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final stream in streams)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(
                          _streamLabel(stream),
                          overflow: TextOverflow.ellipsis,
                        ),
                        selected: stream.index == _streamIndex,
                        onSelected: (_) =>
                            setState(() => _choose(stream.index)),
                      ),
                    ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
            child: DpadTextField.tv(
              enabled: widget.television,
              child: TextField(
                controller: _search,
                textInputAction: TextInputAction.search,
                onChanged: (value) => setState(() => _query = value.trim()),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '搜索台词',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          onPressed: () {
                            _search.clear();
                            setState(() => _query = '');
                          },
                          icon: const Icon(Icons.close_rounded),
                        ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ),
          Expanded(child: _body(streams)),
        ],
      ),
    );
  }

  Widget _body(List<EmbyMediaStream> streams) {
    if (streams.isEmpty) {
      return _PanelMessage(
        icon: Icons.subtitles_off_outlined,
        text: _player.hasSubtitleStreams
            ? '这个版本只有图形字幕（如 PGS），无法转成文字，时间线暂不支持。'
            : '当前版本没有字幕。',
      );
    }
    final cues = _cues;
    if (cues == null) {
      return const _PanelMessage(
        icon: Icons.subtitles_off_outlined,
        text: '请选择一条字幕。',
      );
    }
    return FutureBuilder<List<SubtitleCue>>(
      future: cues,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _PanelMessage(
            icon: Icons.cloud_off_outlined,
            text: switch (snapshot.error) {
              EmbyException(:final message) => '字幕读取失败：$message',
              _ => '字幕读取失败。',
            },
            action: OutlinedButton.icon(
              onPressed: () => setState(() => _choose(_streamIndex)),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
          );
        }
        final lines = snapshot.data;
        if (lines == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (lines.isEmpty) {
          return const _PanelMessage(
            icon: Icons.subtitles_off_outlined,
            text: '没有读到字幕内容。',
          );
        }
        return _list(lines);
      },
    );
  }

  Widget _list(List<SubtitleCue> cues) {
    final current = cueIndexAt(cues, _player.position - _offset);
    final searching = _query.isNotEmpty;
    final visible = searching
        ? searchCues(cues, _query)
        : [for (var i = 0; i < cues.length; i++) i];
    if (!searching && _follow && current >= 0 && current != _shown) {
      _shown = current;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollTo(current);
      });
    }
    if (visible.isEmpty) {
      return const _PanelMessage(
        icon: Icons.search_off_rounded,
        text: '没有找到这句台词。',
      );
    }
    final accent = Theme.of(context).colorScheme.primary;
    final initial = searching ? 0 : math.max(current, 0);
    return Stack(
      children: [
        NotificationListener<UserScrollNotification>(
          onNotification: (notification) {
            if (!searching && _follow) setState(() => _follow = false);
            return false;
          },
          child: ListView.builder(
            controller: _scroll,
            itemExtent: _extent,
            padding: const EdgeInsets.only(bottom: 56),
            itemCount: visible.length,
            itemBuilder: (context, row) {
              final index = visible[row];
              final cue = cues[index];
              final active = index == current;
              return _PanelRow(
                selected: active,
                autofocus: widget.television && row == initial,
                onTap: () => _jump(cue),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 62,
                        child: Text(
                          playerClock(cue.start + _offset),
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.6,
                            color: active ? accent : Colors.white60,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          cue.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            height: 1.35,
                            color: active ? Colors.white : Colors.white70,
                            fontWeight: active
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        if (!searching && !_follow && current >= 0)
          Positioned(
            right: 12,
            bottom: 10,
            child: FilledButton.tonalIcon(
              onPressed: () {
                setState(() {
                  _follow = true;
                  _shown = -1;
                });
              },
              icon: const Icon(Icons.my_location_rounded, size: 18),
              label: const Text('回到当前台词'),
            ),
          ),
      ],
    );
  }
}

class _PanelMessage extends StatelessWidget {
  const _PanelMessage({required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 30, color: Colors.white54),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, height: 1.5),
          ),
          if (action != null) ...[const SizedBox(height: 12), action!],
        ],
      ),
    ),
  );
}

/// Offers the next episode while the closing credits run.
class NextEpisodeCard extends StatelessWidget {
  const NextEpisodeCard({
    super.key,
    required this.controller,
    required this.next,
    required this.television,
    this.secondsLeft,
  });

  final PlaybackController controller;
  final EmbyItem next;
  final int? secondsLeft;
  final bool television;

  @override
  Widget build(BuildContext context) {
    final number = switch ((next.seasonNumber, next.episodeNumber)) {
      (final int s, final int e) => 'S${s}E$e ',
      (null, final int e) => '第 $e 集 ',
      _ => '',
    };
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Material(
        color: _panelColor,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 104,
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(7),
                        child: EmbyArtwork(
                          api: controller.api,
                          account: controller.account,
                          item: next,
                          width: 320,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '下一集 · $number${next.name}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        if (secondsLeft != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            '$secondsLeft 秒后自动播放',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ] else if (television) ...[
                          const SizedBox(height: 4),
                          const Text(
                            '按确认键立即播放',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.white60,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: controller.dismissNext,
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 6),
                  FilledButton.icon(
                    onPressed: controller.playNext,
                    icon: const Icon(Icons.skip_next_rounded),
                    label: const Text('立即播放'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Touch gestures for phones: double-tap to seek or pause, long press for
/// double speed, horizontal drag to scrub, vertical drag on the right for
/// volume and, given [brightness], on the left for screen brightness. A
/// single tap still toggles the controls.
class PlayerGestureLayer extends StatefulWidget {
  const PlayerGestureLayer({
    super.key,
    required this.onTap,
    required this.position,
    required this.duration,
    required this.canSeek,
    required this.volume,
    required this.onSeek,
    required this.onTogglePlay,
    required this.onBoost,
    required this.onVolume,
    this.brightness,
    this.onBrightness,
    this.boostRate = PlaybackController.boostRate,
    this.scrubPreview,
  });

  final VoidCallback onTap;
  final Duration Function() position;
  final Duration Function() duration;
  final bool Function() canSeek;
  final double Function() volume;
  final void Function(Duration target) onSeek;
  final VoidCallback onTogglePlay;
  final void Function(bool active) onBoost;
  final void Function(double value) onVolume;

  /// The screen brightness from 0 to 1; without it the left half does not
  /// react to vertical drags.
  final double Function()? brightness;
  final void Function(double value)? onBrightness;
  final double boostRate;

  /// Shown above the time while a horizontal drag scrubs, e.g. a thumbnail
  /// of the target.
  final Widget Function(Duration target)? scrubPreview;

  /// Seconds one full-width horizontal drag moves.
  static const scrubSpan = 100;
  static const doubleTapStep = Duration(seconds: 10);

  @override
  State<PlayerGestureLayer> createState() => _PlayerGestureLayerState();
}

/// What a vertical drag sets.
enum _Level { volume, brightness }

class _PlayerGestureLayerState extends State<PlayerGestureLayer> {
  Offset? _tap;
  Timer? _seekReset;
  Duration _seekBase = Duration.zero;
  int _seekSteps = 0;
  bool _seekForward = true;
  String? _seekLabel;
  Duration? _dragOrigin;
  double _dragDx = 0;
  Duration? _scrubTarget;
  _Level? _level;
  double _levelStart = 0;
  double _dragDy = 0;
  ({_Level level, double value})? _levelShown;
  Timer? _levelHide;
  bool _boosting = false;

  @override
  void dispose() {
    _seekReset?.cancel();
    _levelHide?.cancel();
    if (_boosting) widget.onBoost(false);
    super.dispose();
  }

  Duration _clamp(Duration value) {
    final total = widget.duration();
    if (value < Duration.zero) return Duration.zero;
    return total > Duration.zero && value > total ? total : value;
  }

  void _doubleTap(Size size) {
    final x = _tap?.dx ?? size.width / 2;
    if (x > size.width / 3 && x < size.width * 2 / 3) {
      widget.onTogglePlay();
      return;
    }
    if (!widget.canSeek()) return;
    final forward = x >= size.width * 2 / 3;
    if (_seekReset == null || forward != _seekForward) {
      _seekSteps = 0;
      _seekBase = widget.position();
    }
    _seekForward = forward;
    _seekSteps++;
    final step = PlayerGestureLayer.doubleTapStep * _seekSteps;
    widget.onSeek(_clamp(forward ? _seekBase + step : _seekBase - step));
    _seekReset?.cancel();
    _seekReset = Timer(const Duration(milliseconds: 900), () {
      if (mounted) {
        setState(() {
          _seekReset = null;
          _seekLabel = null;
        });
      }
    });
    setState(() => _seekLabel = '${forward ? '+' : '−'}${step.inSeconds} 秒');
  }

  void _scrubStart(DragStartDetails details) {
    if (!widget.canSeek()) return;
    _dragOrigin = widget.position();
    _dragDx = 0;
  }

  void _scrubUpdate(DragUpdateDetails details, double width) {
    final origin = _dragOrigin;
    if (origin == null || width <= 0) return;
    _dragDx += details.delta.dx;
    final seconds = _dragDx / width * PlayerGestureLayer.scrubSpan;
    setState(
      () => _scrubTarget = _clamp(
        origin + Duration(milliseconds: (seconds * 1000).round()),
      ),
    );
  }

  void _scrubEnd() {
    final target = _scrubTarget;
    _dragOrigin = null;
    if (target != null) widget.onSeek(target);
    setState(() => _scrubTarget = null);
  }

  /// Volume on the right half, brightness on the left.
  void _levelStartDrag(DragStartDetails details, double width) {
    final brightness = widget.brightness;
    _level = details.localPosition.dx >= width / 2
        ? _Level.volume
        : brightness == null
        ? null
        : _Level.brightness;
    if (_level == null) return;
    _levelHide?.cancel();
    _levelStart = _level == _Level.volume ? widget.volume() : brightness!();
    _dragDy = 0;
  }

  void _levelUpdate(DragUpdateDetails details, double height) {
    final level = _level;
    if (level == null || height <= 0) return;
    _dragDy += details.delta.dy;
    final value = (_levelStart - _dragDy / (height * 0.7)).clamp(0.0, 1.0);
    switch (level) {
      case _Level.volume:
        widget.onVolume(value);
      case _Level.brightness:
        widget.onBrightness?.call(value);
    }
    setState(() => _levelShown = (level: level, value: value));
  }

  void _levelEnd() {
    _level = null;
    _levelHide?.cancel();
    _levelHide = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _levelShown = null);
    });
  }

  void _boost(bool active) {
    if (_boosting == active) return;
    _boosting = active;
    widget.onBoost(active);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final size = bounds.biggest;
      final scrub = _scrubTarget;
      final origin = _dragOrigin;
      final level = _levelShown;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onDoubleTapDown: (details) => _tap = details.localPosition,
        onDoubleTap: () => _doubleTap(size),
        onLongPressStart: (_) => _boost(true),
        onLongPressEnd: (_) => _boost(false),
        onLongPressCancel: () => _boost(false),
        onHorizontalDragStart: _scrubStart,
        onHorizontalDragUpdate: (details) => _scrubUpdate(details, size.width),
        onHorizontalDragEnd: (_) => _scrubEnd(),
        onHorizontalDragCancel: () {
          _dragOrigin = null;
          setState(() => _scrubTarget = null);
        },
        onVerticalDragStart: (details) => _levelStartDrag(details, size.width),
        onVerticalDragUpdate: (details) => _levelUpdate(details, size.height),
        onVerticalDragEnd: (_) => _levelEnd(),
        onVerticalDragCancel: _levelEnd,
        child: IgnorePointer(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (_seekLabel case final String label)
                Align(
                  alignment: Alignment(_seekForward ? 0.72 : -0.72, 0),
                  child: _GesturePill(
                    icon: _seekForward
                        ? Icons.fast_forward_rounded
                        : Icons.fast_rewind_rounded,
                    label: label,
                  ),
                ),
              if (scrub != null && origin != null)
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ?widget.scrubPreview?.call(scrub),
                      _GesturePill(
                        icon: scrub >= origin
                            ? Icons.fast_forward_rounded
                            : Icons.fast_rewind_rounded,
                        label:
                            '${playerClock(scrub)} / ${playerClock(widget.duration())}',
                        detail:
                            '${scrub >= origin ? '+' : '−'}${(scrub - origin).abs().inSeconds} 秒',
                      ),
                    ],
                  ),
                ),
              if (level case (level: _Level.volume, :final value))
                Center(
                  child: _GesturePill(
                    icon: value == 0
                        ? Icons.volume_off_rounded
                        : value < 0.5
                        ? Icons.volume_down_rounded
                        : Icons.volume_up_rounded,
                    label: '音量 ${(value * 100).round()}%',
                    progress: value,
                  ),
                ),
              if (level case (level: _Level.brightness, :final value))
                Center(
                  child: _GesturePill(
                    icon: value < 1 / 3
                        ? Icons.brightness_low_rounded
                        : value < 2 / 3
                        ? Icons.brightness_medium_rounded
                        : Icons.brightness_high_rounded,
                    label: '亮度 ${(value * 100).round()}%',
                    progress: value,
                  ),
                ),
              if (_boosting)
                Align(
                  alignment: const Alignment(0, -0.78),
                  child: _GesturePill(
                    icon: Icons.speed_rounded,
                    label: '${_rate(widget.boostRate)}× 倍速播放中',
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );

  static String _rate(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toString();
}

class _GesturePill extends StatelessWidget {
  const _GesturePill({
    required this.icon,
    required this.label,
    this.detail,
    this.progress,
  });

  final IconData icon;
  final String label;
  final String? detail;
  final double? progress;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.66),
      borderRadius: BorderRadius.circular(22),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22),
              const SizedBox(width: 8),
              Text(
                label,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          if (detail != null) ...[
            const SizedBox(height: 2),
            Text(
              detail!,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
          if (progress != null) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: 140,
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 4,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}
