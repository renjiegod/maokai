import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/ui/episode_pages.dart';
import 'package:material_ui/material_ui.dart';

List<EmbyItem> episodes(int count, {int season = 1}) => [
  for (var i = 1; i <= count; i++)
    EmbyItem(
      id: '$season-$i',
      name: '第 $i 话',
      type: 'Episode',
      seriesId: 'series',
      seasonNumber: season,
      episodeNumber: i,
    ),
];

Widget view(List<EmbyItem> items, {int target = 0}) => MaterialApp(
  home: Scaffold(
    body: EpisodePages(
      items: items,
      target: target,
      builder: (context, start, end) => Text('$start..$end'),
    ),
  ),
);

void main() {
  testWidgets('ranges include season numbers and keep queue order', (
    tester,
  ) async {
    final queue = [...episodes(12), ...episodes(12, season: 2)];
    await tester.pumpWidget(view(queue));
    expect(find.text('S1E1–S2E8'), findsOneWidget);
    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('S2E9–S2E12'), findsOneWidget);
    expect(find.text('20..24'), findsOneWidget);

    await tester.pumpWidget(view(queue.reversed.toList()));
    expect(find.text('第 21–24 项'), findsOneWidget);
    await tester.tap(find.byTooltip('上一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 1–20 项'), findsOneWidget);
  });

  testWidgets(
    'late progress follows the target until the user browses, then clamps after deletion',
    (tester) async {
      final items = episodes(60);
      await tester.pumpWidget(view(items));
      await tester.pumpWidget(view(items, target: 20));
      expect(find.text('第 21–40 集'), findsOneWidget);
      await tester.tap(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(view(items, target: 1));
      expect(find.text('40..60'), findsOneWidget);
      await tester.pumpWidget(view(episodes(21)));
      expect(find.text('20..21'), findsOneWidget);
      await tester.pumpWidget(view(episodes(20)));
      expect(find.byTooltip('上一页'), findsNothing);
      expect(find.byTooltip('下一页'), findsNothing);
      expect(find.text('0..20'), findsOneWidget);
      await tester.pumpWidget(view([]));
      expect(find.text('0..0'), findsOneWidget);
    },
  );
}
