import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'media_detail.dart';
import 'navigation.dart';
import 'widgets.dart';

/// Starts [item] in the player with [queue] as the titles around it.
typedef QueuePlayer = Future<void> Function(
  BuildContext context,
  BrowseScope scope,
  EmbyItem item,
  List<EmbyItem> queue,
);

/// Opens the player for 播放全部 and 随机播放; tests replace it to record
/// what would play.
QueuePlayer playQueue = (context, scope, item, queue) => openPlayer(
  context,
  controller: scope.controller,
  account: scope.account,
  item: item,
  queue: queue,
);

/// The most videos one 随机播放 queues.
const randomPlayLimit = 100;

/// What 随机播放 asks for: random videos matching [query]'s filters, from
/// inside its folders, series and collections. Series become their
/// episodes; collections and folders take any video.
EmbyQuery randomVideos(EmbyQuery query) => query.copyWith(
  includeTypes: {
    for (final type in query.includeTypes)
      ?switch (type) {
        'Series' || 'Season' => 'Episode',
        'BoxSet' || 'Folder' || 'CollectionFolder' || 'Playlist' => null,
        _ => type,
      },
  }.toList(),
  recursive: true,
  sortBy: const ['Random'],
  isFolder: false,
  mediaTypes: const ['Video'],
);

/// Whether the player can open [item] as part of a queue.
bool canQueue(EmbyItem item) => item.isPlayable && !item.isVirtual;

/// The titles of [items] the player can open, in order and each once, so
/// next and previous never loop back to an earlier copy.
List<EmbyItem> playableQueue(Iterable<EmbyItem> items) {
  final seen = <String>{};
  return [
    for (final item in items)
      if (canQueue(item) && seen.add(item.id)) item,
  ];
}

/// The queue for playing [items] from [index] on. A title listed twice
/// keeps the copy at [index], so next goes on below the picked row.
List<EmbyItem> queueFrom(List<EmbyItem> items, int index) {
  final start = items[index];
  return playableQueue([
    for (final (position, item) in items.indexed)
      if (position >= index || item.id != start.id) item,
  ]);
}

/// [queue] in random order, at most [randomPlayLimit] titles.
List<EmbyItem> shuffledQueue(List<EmbyItem> queue, [math.Random? random]) =>
    ([...queue]..shuffle(random)).take(randomPlayLimit).toList();

/// 随机播放: plays up to [randomPlayLimit] random videos matching [query]
/// one after another.
Future<void> playRandom(
  BuildContext context,
  BrowseScope scope,
  EmbyQuery query,
) async {
  final List<EmbyItem> queue;
  try {
    final owner = scope.controller.cloudUserId;
    final saved = query.filters.contains('IsFavorite') && owner != null;
    final page = saved
        ? await loadFavorites(
            scope.api,
            scope.account,
            randomVideos(query),
            scope.activity.favoriteTimes,
            CancelToken(),
            maokai: true,
          )
        : await scope.api.browse(
            scope.account,
            randomVideos(query),
            limit: randomPlayLimit,
          );
    if (scope.controller.cloudUserId != owner) return;
    final playable = playableQueue(page.items);
    queue = query.filters.contains('IsFavorite')
        ? uniqueFavorites(playable).take(randomPlayLimit).toList()
        : playable;
  } catch (error, stack) {
    final failure = recordFailure(error, stack, operation: '随机播放');
    if (context.mounted) showFailure(context, failure);
    return;
  }
  if (!context.mounted) return;
  if (queue.isEmpty) {
    showMessage(context, '没有可以播放的视频');
    return;
  }
  await playQueue(context, scope, queue.first, queue);
  scope.changed();
}

/// A 随机播放 button that shows progress while the queue loads. It stays
/// focusable meanwhile, so the remote does not lose its place.
class RandomPlayButton extends StatefulWidget {
  const RandomPlayButton({
    super.key,
    required this.onPressed,
    this.label = '随机播放',
  });

  final Future<void> Function() onPressed;
  final String label;

  @override
  State<RandomPlayButton> createState() => _RandomPlayButtonState();
}

class _RandomPlayButtonState extends State<RandomPlayButton> {
  bool _busy = false;

  Future<void> _run() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onPressed();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: _run,
    icon: _busy
        ? const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.shuffle_rounded, size: 18),
    label: Text(widget.label),
  );
}
