import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'subtitle_style.dart';
import 'subtitle_style_page.dart';

/// Subtitle size and position while playing. It sits at the top, so that
/// the subtitles below stay in view while they change. Tapping outside
/// closes it.
class SubtitleStylePanel extends StatelessWidget {
  const SubtitleStylePanel({
    super.key,
    required this.store,
    required this.television,
    required this.onClose,
  });

  final SubtitleStyleStore store;
  final bool television;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
          ),
        ),
        Align(
          alignment: Alignment.topCenter,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: Material(
                  color: const Color(0xF20E1418),
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  // Its own scope lets autofocus take focus from the
                  // player's shortcut handler on TV.
                  child: FocusScope(
                    child: FocusTraversalGroup(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(18, 6, 6, 0),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '字幕样式',
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '关闭',
                                  onPressed: onClose,
                                  icon: const Icon(Icons.close_rounded),
                                ),
                              ],
                            ),
                          ),
                          SubtitleSizeSteppers(
                            store: store,
                            autofocus: television,
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(8, 2, 16, 10),
                            child: Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              children: [
                                TextButton(
                                  onPressed: () => unawaited(
                                    store.update(
                                      store.style.copyWith(size: 100, lift: 0),
                                    ),
                                  ),
                                  child: const Text('恢复默认大小和位置'),
                                ),
                                Text(
                                  '颜色和边框在「设置 → 弹幕与字幕 → 字幕样式」中修改',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: Colors.white60,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
