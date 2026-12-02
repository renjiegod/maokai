import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/models.dart' show recordFailure;
import '../ui/theme.dart';
import '../ui/widgets.dart' show showFailure;
import 'anime4k.dart';
import 'player_engine.dart';
import 'player_extras.dart';

/// Anime4K in one player page. It starts with the saved default where the
/// engine can run it; the toolbar changes it for this playback only.
class Anime4kSession extends ChangeNotifier {
  Anime4kSession({required this.engine, required this.store});

  final PlayerEngine engine;
  final Anime4kStore store;
  Anime4kPreset? _preset;
  bool _chosen = false;
  bool _disposed = false;

  /// The preset running, or null when Anime4K is off.
  Anime4kPreset? get preset => _preset;

  /// Whether the engine can run Anime4K; only mpv can.
  bool get available => engine.supportsAnime4k;

  /// Turns on the saved default, if it is on.
  Future<void> start() async {
    if (!available) return;
    await store.load();
    final settings = store.settings;
    if (_disposed || _chosen || !settings.enabled) return;
    try {
      await _run(settings.preset);
    } catch (error, stack) {
      recordFailure(
        error,
        stack,
        operation: '开启 Anime4K 超分',
        message: '无法开启 Anime4K 超分。',
      );
    }
  }

  /// Runs [next] for the rest of this playback, or turns Anime4K off.
  Future<void> choose(Anime4kPreset? next) {
    _chosen = true;
    return _run(next);
  }

  Future<void> _run(Anime4kPreset? next) async {
    final previous = _preset;
    _set(next);
    try {
      await engine.anime4k(next);
    } catch (_) {
      _set(previous);
      rethrow;
    }
  }

  void _set(Anime4kPreset? preset) {
    _preset = preset;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The player's Anime4K menu. Engines without Anime4K explain that it needs
/// mpv; the result is true when the user then asks to switch to mpv.
Future<bool> showAnime4kMenu(
  BuildContext context,
  Anime4kSession session, {
  required bool canSwitchToMpv,
}) async {
  if (!session.available) {
    final switchToMpv = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Anime4K 超分'),
        content: Text(
          canSwitchToMpv ? '需要 mpv 内核。切换后从当前进度继续播放，不改默认设置。' : '需要 mpv 内核。',
        ),
        actions: [
          TextButton(
            autofocus: !canSwitchToMpv,
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(canSwitchToMpv ? '取消' : '知道了'),
          ),
          if (canSwitchToMpv)
            FilledButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('切换到 mpv'),
            ),
        ],
      ),
    );
    return switchToMpv ?? false;
  }
  final choice = await showDialog<({Anime4kMode? mode})>(
    context: context,
    builder: (context) => _Anime4kMenu(
      current: session.preset,
      quality: session.store.settings.quality,
    ),
  );
  if (choice == null || !context.mounted) return false;
  final mode = choice.mode;
  try {
    await session.choose(
      mode == null ? null : Anime4kPreset(mode, session.store.settings.quality),
    );
  } catch (error, stack) {
    final failure = recordFailure(
      error,
      stack,
      operation: '切换 Anime4K 超分',
      message: '无法切换 Anime4K 超分。',
    );
    if (context.mounted) showFailure(context, failure);
  }
  return false;
}

class _Anime4kMenu extends StatelessWidget {
  const _Anime4kMenu({required this.current, required this.quality});

  final Anime4kPreset? current;
  final Anime4kQuality quality;

  @override
  Widget build(BuildContext context) => SimpleDialog(
    title: const Text('Anime4K 超分（仅本次播放）'),
    children: [
      _Choice(
        label: '关闭',
        selected: current == null,
        autofocus: current == null,
        onTap: () => Navigator.of(context).pop((mode: null)),
      ),
      for (final mode in Anime4kMode.values)
        _Choice(
          label: mode.label,
          description: mode.description,
          selected: current?.mode == mode,
          autofocus: current?.mode == mode,
          onTap: () => Navigator.of(context).pop((mode: mode)),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
        child: Text(
          '画质：${quality.label}，可在设置中更改。超分很吃 GPU，卡顿或发热时请关闭。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
    ],
  );
}

/// A choice in a list of exclusive options, marked like a radio button.
class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onTap,
    this.description,
    this.autofocus = false,
  });

  final String label;
  final String? description;
  final bool selected;
  final bool autofocus;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    autofocus: autofocus,
    selected: selected,
    contentPadding: const EdgeInsets.symmetric(horizontal: 24),
    leading: Icon(
      selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
    ),
    title: Text(label),
    subtitle: description == null ? null : Text(description!),
    onTap: onTap,
  );
}

/// The settings row that opens [Anime4kSettingsPage].
class Anime4kSettingsEntry extends StatefulWidget {
  const Anime4kSettingsEntry({super.key, this.store, this.needsMpv = false});

  /// The app's settings if null.
  final Anime4kStore? store;

  /// Whether players start with a kernel that cannot run Anime4K.
  final bool needsMpv;

  @override
  State<Anime4kSettingsEntry> createState() => _Anime4kSettingsEntryState();
}

class _Anime4kSettingsEntryState extends State<Anime4kSettingsEntry> {
  Anime4kStore get _store => widget.store ?? PlayerExtras.shared.anime4k;

  @override
  void initState() {
    super.initState();
    unawaited(_store.load());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _store,
    builder: (context, _) {
      final settings = _store.settings;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Anime4K 超分'),
        subtitle: Text(
          !settings.enabled
              ? '关闭'
              : widget.needsMpv
              ? '${settings.preset.label}，需要 mpv 内核'
              : settings.preset.label,
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                Anime4kSettingsPage(store: _store, needsMpv: widget.needsMpv),
          ),
        ),
      );
    },
  );
}

class Anime4kSettingsPage extends StatefulWidget {
  const Anime4kSettingsPage({
    super.key,
    required this.store,
    this.needsMpv = false,
  });

  final Anime4kStore store;

  /// Whether players start with a kernel that cannot run Anime4K.
  final bool needsMpv;

  @override
  State<Anime4kSettingsPage> createState() => _Anime4kSettingsPageState();
}

class _Anime4kSettingsPageState extends State<Anime4kSettingsPage> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.store.load());
  }

  void _set(Anime4kSettings next) => unawaited(widget.store.update(next));

  Future<void> _license() async {
    final text = await rootBundle.loadString('assets/anime4k/LICENSE');
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Anime4K 许可证'),
        content: SingleChildScrollView(child: Text(text)),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Anime4K 超分')),
    body: ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final settings = widget.store.settings;
        return ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            SwitchListTile(
              autofocus: true,
              title: const Text('开启 Anime4K 超分'),
              subtitle: const Text(
                '用 Anime4K 修复并放大动画画面，适合动画，不适合真人影视。'
                '开启后每次播放自动使用，也可在播放器工具栏为当前影片开关。',
              ),
              value: settings.enabled,
              onChanged: (value) => _set(settings.copyWith(enabled: value)),
            ),
            if (widget.needsMpv)
              const _Note(
                icon: Icons.info_outline_rounded,
                text: '需要 mpv 内核。可在“设置 → 播放 → 播放内核”选择 mpv，或播放时在工具栏切换。',
              ),
            const _Note(
              icon: Icons.warning_amber_rounded,
              text: '超分很吃 GPU，可能掉帧、发热和更耗电。卡顿时请用快速画质或关闭。',
            ),
            const _Heading('模式'),
            for (final mode in Anime4kMode.values)
              _Choice(
                label: mode.label,
                description: mode.description,
                selected: settings.mode == mode,
                onTap: () => _set(settings.copyWith(mode: mode)),
              ),
            const _Heading('画质'),
            for (final quality in Anime4kQuality.values)
              _Choice(
                label: quality.label,
                description: quality.description,
                selected: settings.quality == quality,
                onTap: () => _set(settings.copyWith(quality: quality)),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('Anime4K 许可证'),
              subtitle: const Text(
                'Anime4K v$anime4kVersion 由 bloc97 开发，以 MIT 许可证发布',
              ),
              onTap: _license,
            ),
          ],
        );
      },
    ),
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall),
  );
}

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: MaokaiColors.muted),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(color: MaokaiColors.muted, fontSize: 13),
          ),
        ),
      ],
    ),
  );
}
