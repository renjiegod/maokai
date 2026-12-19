import 'package:material_ui/material_ui.dart';

import '../cloud/remote.dart';
import 'theme.dart';
import 'tv_controls.dart';
import 'widgets.dart' show TvDisplayScope;

String castStatusLabel(RemoteStatus status) => switch (status) {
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

/// Shared transport for account playback and LAN casting. Only the extra
/// actions below the transport depend on how the player was reached.
class CastControls extends StatefulWidget {
  const CastControls({
    super.key,
    required this.state,
    required this.onSeek,
    required this.onSkip,
    required this.onToggle,
    required this.onPrevious,
    required this.onNext,
    required this.onVolume,
    required this.onStop,
    this.restoreVolume,
    this.detail,
    this.failure,
    this.actions = const [],
  });

  final RemoteState state;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<int> onSkip;
  final VoidCallback? onToggle;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final ValueChanged<int> onVolume;
  final VoidCallback? onStop;
  final int? restoreVolume;
  final String? detail;
  final Widget? failure;
  final List<Widget> actions;

  @override
  State<CastControls> createState() => _CastControlsState();
}

class _CastControlsState extends State<CastControls> {
  double? _drag;
  double? _volume;
  int? _lastAudible;

  @override
  void didUpdateWidget(CastControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.itemId != widget.state.itemId) _drag = null;
    final previous = oldWidget.state.volume;
    if (previous != null && previous > 0) _lastAudible = previous;
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final playing = state.status == RemoteStatus.playing;
    final ready =
        playing ||
        state.status == RemoteStatus.paused ||
        state.status == RemoteStatus.buffering;
    final max = state.duration.inMilliseconds.toDouble();
    final value =
        (_drag ?? state.positionAt(DateTime.now()).inMilliseconds.toDouble())
            .clamp(0.0, max);
    final active = state.active || widget.onToggle != null;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 28, 16, 28),
          children: [
            Text(
              active ? state.title ?? '未知影片' : '没有在播放',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 6),
            Text(
              [
                castStatusLabel(state.status),
                if (active) ?state.subtitle,
                ?widget.detail,
              ].join(' · '),
              textAlign: TextAlign.center,
              style: const TextStyle(color: MaokaiColors.muted),
            ),
            if (state.status == RemoteStatus.loading) ...[
              const SizedBox(height: 20),
              const LinearProgressIndicator(),
            ],
            ?widget.failure,
            const SizedBox(height: 24),
            if (active && max > 0) ...[
              directionalSlider(
                TvDisplayScope.isTelevision(context),
                Slider(
                  value: value,
                  max: max,
                  onChanged: ready
                      ? (next) => setState(() => _drag = next)
                      : null,
                  onChangeEnd: ready
                      ? (next) {
                          setState(() => _drag = null);
                          widget.onSeek(Duration(milliseconds: next.round()));
                        }
                      : null,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_clock(Duration(milliseconds: value.round()))),
                    Text(_clock(state.duration)),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            Wrap(
              alignment: WrapAlignment.spaceEvenly,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IconButton(
                  tooltip: '上一集',
                  iconSize: 30,
                  onPressed: active && state.hasPrevious
                      ? widget.onPrevious
                      : null,
                  icon: const Icon(Icons.skip_previous_rounded),
                ),
                IconButton(
                  tooltip: '后退 10 秒',
                  iconSize: 30,
                  onPressed: ready ? () => widget.onSkip(-10) : null,
                  icon: const Icon(Icons.replay_10_rounded),
                ),
                IconButton.filled(
                  tooltip: playing ? '暂停' : '播放',
                  iconSize: 44,
                  onPressed: widget.onToggle,
                  icon: Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  ),
                ),
                IconButton(
                  tooltip: '前进 30 秒',
                  iconSize: 30,
                  onPressed: ready ? () => widget.onSkip(30) : null,
                  icon: const Icon(Icons.forward_30_rounded),
                ),
                IconButton(
                  tooltip: '下一集',
                  iconSize: 30,
                  onPressed: active && state.hasNext ? widget.onNext : null,
                  icon: const Icon(Icons.skip_next_rounded),
                ),
              ],
            ),
            if (active && state.volume != null) ...[
              const SizedBox(height: 18),
              _volumeRow(state.volume!),
            ],
            const SizedBox(height: 22),
            Center(
              child: OutlinedButton.icon(
                onPressed: widget.onStop,
                icon: const Icon(Icons.stop_rounded),
                label: const Text('停止播放'),
              ),
            ),
            if (widget.actions.isNotEmpty) ...[
              const SizedBox(height: 24),
              ...widget.actions,
            ],
          ],
        ),
      ),
    );
  }

  Widget _volumeRow(int volume) {
    final level = _volume ?? volume.toDouble();
    final restore = widget.restoreVolume ?? _lastAudible ?? 30;
    return Row(
      children: [
        IconButton(
          tooltip: volume == 0 ? '取消静音' : '静音',
          icon: Icon(
            level == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
          ),
          onPressed: () => widget.onVolume(volume == 0 ? restore : 0),
        ),
        Expanded(
          child: directionalSlider(
            TvDisplayScope.isTelevision(context),
            Slider(
              value: level,
              max: 100,
              divisions: 100,
              semanticFormatterCallback: (value) => '播放音量 ${value.round()}%',
              onChanged: (next) => setState(() => _volume = next),
              onChangeEnd: (next) {
                setState(() => _volume = null);
                widget.onVolume(next.round());
              },
            ),
          ),
        ),
        SizedBox(
          width: 58,
          child: Text(
            level == 0 ? '已静音' : '${level.round()}%',
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}
