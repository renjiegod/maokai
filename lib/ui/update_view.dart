import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../updates/update_controller.dart';
import 'global_proxy_view.dart';
import 'theme.dart';
import 'widgets.dart';

Future<void> openUpdatePage(BuildContext context, bool television) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        settings: const RouteSettings(name: 'updates:应用更新'),
        builder: (_) => _UpdatePage(television: television),
      ),
    );

class UpdateEntry extends ConsumerWidget {
  const UpdateEntry({
    super.key,
    this.noticeOnly = false,
    this.television = appFlavor == 'tv',
  });

  final bool noticeOnly;
  final bool television;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final updates = ref.watch(updateControllerProvider);
    return ListenableBuilder(
      listenable: updates,
      builder: (context, _) {
        final release = updates.release;
        if (noticeOnly && release == null) return const SizedBox.shrink();
        return ListTile(
          dense: noticeOnly,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          leading: Icon(
            Icons.system_update_alt_rounded,
            color: release == null ? null : MaokaiColors.accent,
          ),
          title: Text(release == null ? '应用更新' : '新版 ${release.version}'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => _UpdatePage(television: television),
            ),
          ),
        );
      },
    );
  }
}

class _UpdatePage extends ConsumerStatefulWidget {
  const _UpdatePage({required this.television});

  final bool television;

  @override
  ConsumerState<_UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends ConsumerState<_UpdatePage> {
  @override
  void initState() {
    super.initState();
    final updates = ref.read(updateControllerProvider);
    if (updates.version == null) unawaited(updates.loadVersion());
  }

  @override
  Widget build(BuildContext context) {
    final updates = ref.watch(updateControllerProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('应用更新')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: updates,
          builder: (context, _) {
            final release = updates.release;
            final install = updates.installing;
            final busy = updates.checking || install != null;
            final status = switch (install) {
              UpdateInstallPhase.preparing => '正在准备安装…',
              UpdateInstallPhase.downloading =>
                '正在下载 ${(updates.progress * 100).floor()}%',
              UpdateInstallPhase.verifying => '正在校验安装包…',
              UpdateInstallPhase.opening => '正在打开安装程序…',
              UpdateInstallPhase.saving => '正在保存 APK…',
              null when updates.checking => '正在检查更新…',
              null when updates.installMessage != null =>
                updates.installMessage!,
              null when !updates.configured => '此构建未配置更新源。',
              null when release != null => '新版 ${release.version} 可用',
              null when updates.checked && updates.checkError == null =>
                '当前已是最新版本。',
              null => null,
            };
            return SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 600),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Maokai ${updates.version ?? ''}'.trimRight(),
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      GlobalProxyEntry(
                        television: widget.television,
                        enabled: !busy,
                      ),
                      if (status != null) ...[
                        const SizedBox(height: 12),
                        Text(status),
                      ],
                      if (busy) ...[
                        const SizedBox(height: 12),
                        LinearProgressIndicator(
                          value: install == UpdateInstallPhase.downloading
                              ? updates.progress
                              : null,
                        ),
                      ],
                      for (final failure in [
                        updates.checkError,
                        updates.installError,
                      ].nonNulls) ...[
                        const SizedBox(height: 12),
                        Text(
                          failure.message,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                        FailureDetailsButton(failure: failure),
                      ],
                      const SizedBox(height: 20),
                      Wrap(
                        spacing: 12,
                        runSpacing: 8,
                        children: [
                          OutlinedButton(
                            autofocus: true,
                            onPressed: busy || !updates.configured
                                ? null
                                : () => updates.check(),
                            child: const Text('检查更新'),
                          ),
                          if (release != null)
                            FilledButton.icon(
                              onPressed: busy ? null : updates.install,
                              icon: const Icon(Icons.download_rounded),
                              label: const Text('下载并安装'),
                            ),
                          if (release != null && widget.television)
                            OutlinedButton(
                              onPressed: busy ? null : updates.saveApk,
                              child: const Text('保存 APK'),
                            ),
                        ],
                      ),
                      // Long notes come after the buttons so the focused
                      // button shows on a TV; each line is a stop the remote
                      // can scroll the notes with.
                      if (release != null && release.notes.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        for (final line in release.notes.split('\n'))
                          if (line.trim().isNotEmpty) _NoteLine(line.trim()),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _NoteLine extends StatefulWidget {
  const _NoteLine(this.text);

  final String text;

  @override
  State<_NoteLine> createState() => _NoteLineState();
}

class _NoteLineState extends State<_NoteLine> {
  bool _focused = false;

  void _onFocus(bool focused) {
    setState(() => _focused = focused);
    if (!focused) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _focused) {
        unawaited(
          Scrollable.ensureVisible(
            context,
            duration: const Duration(milliseconds: 140),
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // Taps never focus a line; only keys and remotes move onto the notes.
    return Focus(
      onFocusChange: _onFocus,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          border: Border.all(
            color: _focused ? MaokaiColors.accent : Colors.transparent,
            width: 2,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(widget.text),
      ),
    );
  }
}
