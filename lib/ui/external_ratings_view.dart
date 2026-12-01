import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../emby/emby.dart';
import '../metadata/ratings.dart';
import 'detail_widgets.dart';
import 'theme.dart';
import 'widgets.dart';

/// What Douban knows the film, or the series and [season], by.
DoubanQuery doubanQueryFor(EmbyItem item, {int? season}) => DoubanQuery(
  doubanId: doubanIdOf(item.providerIds),
  imdbId: item.providerIds['imdb'],
  titles: [item.name, ?item.originalTitle],
  year: item.productionYear ?? item.premiereDate?.toUtc().year,
  tv: item.type == 'Series',
  season: season,
);

/// The Douban ID a server's Douban plugin saved, whatever it named it.
String? doubanIdOf(Map<String, String> providerIds) {
  for (final MapEntry(:key, :value) in providerIds.entries) {
    final id = value.trim();
    if (key.contains('douban') && RegExp(r'^\d{1,12}$').hasMatch(id)) {
      return id;
    }
  }
  return null;
}

/// 337 万人评价 or 8521 人评价.
String ratingCountLabel(int count, String noun) {
  if (count < 10000) return '$count $noun';
  final (value, unit) = count >= 100000000
      ? (count / 100000000, '亿')
      : (count / 10000, '万');
  final text = value.toStringAsFixed(1);
  final number = text.endsWith('.0')
      ? text.substring(0, text.length - 2)
      : text;
  return '$number $unit$noun';
}

/// Opens [url] in the browser. Only web addresses are opened.
Future<void> openWebPage(BuildContext context, Uri url) async {
  if (url.scheme != 'https' && url.scheme != 'http') return;
  var opened = false;
  try {
    opened = await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (_) {
    opened = false;
  }
  if (!opened && context.mounted) showMessage(context, '没有可以打开网页的应用');
}

/// Douban's and IMDb's ratings with their chart places. On phones and
/// computers each rating opens its page; on TV they are only shown, so the
/// remote moves through the page as before.
class ExternalRatingBadges extends StatelessWidget {
  const ExternalRatingBadges({
    super.key,
    required this.television,
    this.douban,
    this.imdb,
    this.showSeason = false,
    this.showDoubanHonors = true,
  });

  final bool television;
  final DoubanSubject? douban;
  final ImdbRating? imdb;

  /// Names the Douban season, for series that Douban splits by season.
  final bool showSeason;

  /// Douban's chart places belong to a film or a whole season, so episode
  /// pages leave them out.
  final bool showDoubanHonors;

  @override
  Widget build(BuildContext context) {
    final douban = this.douban;
    final imdb = this.imdb;
    final season = showSeason ? douban?.season : null;
    final honors = [
      if (showDoubanHonors) ...?douban?.honors.take(2),
      if (imdb?.rank case final int rank) 'IMDb ${imdb!.chart} #$rank',
    ];
    final badges = [
      if (douban != null)
        _RatingBadge(
          logo: const _DoubanLogo(),
          score: douban.rating?.toStringAsFixed(1) ?? '暂无评分',
          detail: [
            if (season != null) '第 $season 季',
            if (douban.rating != null && douban.ratingCount > 0)
              ratingCountLabel(douban.ratingCount, '人评价'),
          ].join(' · '),
          semanticLabel: [
            '豆瓣评分',
            if (season != null) '第 $season 季',
            douban.rating?.toStringAsFixed(1) ?? '暂无评分',
            if (douban.rating != null && douban.ratingCount > 0)
              ratingCountLabel(douban.ratingCount, '人评价'),
          ].join(' '),
          onTap: television ? null : () => openWebPage(context, douban.url),
        ),
      if (imdb != null)
        _RatingBadge(
          logo: const _ImdbLogo(),
          score: imdb.rating.toStringAsFixed(1),
          detail: imdb.votes > 0 ? ratingCountLabel(imdb.votes, '人评分') : '',
          semanticLabel: [
            'IMDb 评分 ${imdb.rating.toStringAsFixed(1)}',
            if (imdb.votes > 0) ratingCountLabel(imdb.votes, '人评分'),
          ].join(' '),
          onTap: television ? null : () => openWebPage(context, imdb.url),
        ),
      for (final honor in honors) _Honor(honor),
    ];
    if (badges.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: FocusTraversalGroup(
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: badges,
        ),
      ),
    );
  }
}

class _RatingBadge extends StatelessWidget {
  const _RatingBadge({
    required this.logo,
    required this.score,
    required this.detail,
    required this.semanticLabel,
    this.onTap,
  });

  final Widget logo;
  final String score;
  final String detail;
  final String semanticLabel;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => FocusCard(
    radius: 10,
    label: semanticLabel,
    onTap: onTap,
    child: ExcludeSemantics(
      child: Container(
        padding: const EdgeInsets.fromLTRB(5, 5, 11, 5),
        decoration: BoxDecoration(
          color: MaokaiColors.raised,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            logo,
            const SizedBox(width: 8),
            Text(
              score,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: MaokaiColors.foreground,
              ),
            ),
            if (detail.isNotEmpty) ...[
              const SizedBox(width: 6),
              Text(
                detail,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: MaokaiColors.muted,
                ),
              ),
            ],
            if (onTap != null) ...[
              const SizedBox(width: 2),
              const Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: MaokaiColors.muted,
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class _DoubanLogo extends StatelessWidget {
  const _DoubanLogo();

  @override
  Widget build(BuildContext context) => Container(
    width: 24,
    height: 24,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: const Color(0xFF00A33A),
      borderRadius: BorderRadius.circular(6),
    ),
    child: const Text(
      '豆',
      style: TextStyle(
        color: Colors.white,
        fontSize: 14,
        height: 1.1,
        fontWeight: FontWeight.w800,
      ),
    ),
  );
}

class _ImdbLogo extends StatelessWidget {
  const _ImdbLogo();

  @override
  Widget build(BuildContext context) => Container(
    height: 24,
    padding: const EdgeInsets.symmetric(horizontal: 5),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: const Color(0xFFF5C518),
      borderRadius: BorderRadius.circular(5),
    ),
    child: const Text(
      'IMDb',
      style: TextStyle(
        color: Colors.black,
        fontSize: 12.5,
        height: 1.1,
        fontWeight: FontWeight.w900,
        letterSpacing: -0.2,
      ),
    ),
  );
}

class _Honor extends StatelessWidget {
  const _Honor(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: const Color(0x66E7C55A)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.emoji_events_outlined,
          size: 15,
          color: Color(0xFFE7C55A),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(fontSize: 12.5, color: Color(0xFFEBD9A0)),
        ),
      ],
    ),
  );
}

/// A labelled fact for the 详细资料 card.
typedef DetailFact = ({String label, String value});

/// Facts the header does not show: names, places, languages and dates,
/// from the server first and from Douban where the server has none.
List<DetailFact> detailFacts(EmbyItem item, {DoubanSubject? douban}) {
  List<String> credited(String type) => {
    for (final person in item.people)
      if (person.type == type) person.name,
  }.toList();
  final directors = credited('Director');
  final writers = credited('Writer');
  final actors = credited('Actor');
  final name = normalizeTitle(item.name);
  final doubanTitle = douban == null ? null : doubanBaseTitle(douban.title);
  final original =
      [
        item.originalTitle,
        if (douban?.originalTitle case final String title)
          doubanBaseTitle(title),
      ].nonNulls.map((title) => title.trim()).where((title) {
        final normalized = normalizeTitle(title);
        return normalized.isNotEmpty &&
            normalized != name &&
            normalized != normalizeTitle(doubanTitle ?? '');
      }).firstOrNull;
  // Libraries with English metadata get Douban's Chinese title.
  final chinese =
      doubanTitle != null &&
          !_cjk.hasMatch(item.name) &&
          normalizeTitle(doubanTitle) != name
      ? doubanTitle
      : null;
  final countries = douban?.countries.isNotEmpty == true
      ? douban!.countries
      : item.productionLocations;
  final date = item.premiereDate;
  final known = {'', name, normalizeTitle(chinese ?? '')};
  final aliases = <String>{
    for (final alias in douban?.aliases ?? const <String>[])
      if (!known.contains(normalizeTitle(doubanBaseTitle(alias))))
        doubanBaseTitle(alias),
  };
  return [
    if (chinese != null) (label: '中文名', value: chinese),
    if (original != null) (label: '原名', value: original),
    if (aliases.isNotEmpty) (label: '又名', value: aliases.take(4).join(' / ')),
    if (directors.isNotEmpty)
      (label: '导演', value: directors.take(4).join(' / '))
    else if (douban?.directors.isNotEmpty == true)
      (label: '导演', value: douban!.directors.take(4).join(' / ')),
    if (writers.isNotEmpty) (label: '编剧', value: writers.take(4).join(' / ')),
    if (actors.isEmpty && douban?.actors.isNotEmpty == true)
      (label: '主演', value: douban!.actors.take(6).join(' / ')),
    if (countries.isNotEmpty)
      (label: '国家/地区', value: countries.take(4).join(' / ')),
    if (douban?.languages.isNotEmpty == true)
      (label: '语言', value: douban!.languages.take(4).join(' / ')),
    if (date != null)
      (
        label: switch (item.type) {
          'Series' => '首播日期',
          'Episode' => '播出日期',
          _ => '上映日期',
        },
        value: dateLabel(date),
      )
    else if (douban?.releaseDates.isNotEmpty == true)
      (label: '上映日期', value: douban!.releaseDates.take(3).join(' / ')),
    if (item.type == 'Series' && item.status == 'Ended')
      if (item.endDate case final DateTime end)
        (label: '完结日期', value: dateLabel(end)),
    if (item.dateCreated case final DateTime added)
      (label: '加入时间', value: dateLabel(added)),
  ];
}

final _cjk = RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]');

/// A page about the item on a metadata site.
typedef DetailLink = ({String label, String id, Uri url});

/// Douban, IMDb, TMDb and TheTVDB pages for the item: the server's links
/// when it gives them, else ones made from its provider IDs.
List<DetailLink> detailLinks(EmbyItem item, {DoubanSubject? douban}) {
  final ids = item.providerIds;
  final links = <DetailLink>[];
  void add(String label, String id, Uri? url) {
    if (url == null || (url.scheme != 'https' && url.scheme != 'http')) {
      return;
    }
    if (links.any((link) => link.label == label || link.url == url)) return;
    links.add((label: label, id: id, url: url));
  }

  final doubanId = douban?.id ?? doubanIdOf(ids);
  if (doubanId != null) {
    add('豆瓣', doubanId, Uri.https('movie.douban.com', '/subject/$doubanId/'));
  }
  for (final link in item.externalUrls) {
    final url = Uri.tryParse(link.url);
    final label = switch (link.name.toLowerCase()) {
      'imdb' => 'IMDb',
      'themoviedb' || 'tmdb' => 'TMDb',
      'thetvdb' || 'tvdb' => 'TheTVDB',
      _ => link.name,
    };
    add(label, _providerId(label, ids) ?? '', url);
  }
  final imdb = ids['imdb'];
  if (imdb != null && RegExp(r'^tt\d{5,10}$').hasMatch(imdb)) {
    add('IMDb', imdb, Uri.https('www.imdb.com', '/title/$imdb/'));
  }
  final tmdb = ids['tmdb'];
  if (tmdb != null && RegExp(r'^\d+$').hasMatch(tmdb)) {
    final kind = switch (item.type) {
      'Movie' => 'movie',
      'Series' => 'tv',
      'BoxSet' => 'collection',
      _ => null,
    };
    if (kind != null) {
      add('TMDb', tmdb, Uri.https('www.themoviedb.org', '/$kind/$tmdb'));
    }
  }
  final tvdb = ids['tvdb'];
  if (tvdb != null && RegExp(r'^\d+$').hasMatch(tvdb)) {
    final kind = switch (item.type) {
      'Movie' => 'movie',
      'Series' => 'series',
      'Episode' => 'episode',
      _ => null,
    };
    if (kind != null) {
      add('TheTVDB', tvdb, Uri.https('thetvdb.com', '/dereferrer/$kind/$tvdb'));
    }
  }
  return links;
}

String? _providerId(String label, Map<String, String> ids) => switch (label) {
  'IMDb' => ids['imdb'],
  'TMDb' => ids['tmdb'],
  'TheTVDB' => ids['tvdb'],
  _ => null,
};

/// The 详细资料 card: credits, places, dates, tags and outside pages.
class DetailFactsCard extends StatelessWidget {
  const DetailFactsCard({
    super.key,
    required this.item,
    required this.television,
    this.douban,
    this.onTag,
  });

  final EmbyItem item;
  final bool television;
  final DoubanSubject? douban;

  /// Opens the titles with a tag. Tags without IDs cannot be opened.
  final void Function(EmbyReference tag)? onTag;

  @override
  Widget build(BuildContext context) {
    final facts = detailFacts(item, douban: douban);
    final links = detailLinks(item, douban: douban);
    final tags = item.tags.take(12).toList();
    if (facts.isEmpty && links.isEmpty && tags.isEmpty) {
      return const SizedBox.shrink();
    }
    return Material(
      color: MaokaiColors.panel,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: MaokaiColors.border),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FocusTraversalGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('详细资料', style: Theme.of(context).textTheme.titleLarge),
              if (facts.isNotEmpty) ...[
                const SizedBox(height: 10),
                _ReadingStop(
                  enabled: television,
                  child: LayoutBuilder(
                    builder: (context, bounds) {
                      final columns = bounds.maxWidth >= 680 ? 2 : 1;
                      final width =
                          (bounds.maxWidth - (columns - 1) * 24) / columns;
                      return Wrap(
                        spacing: 24,
                        runSpacing: 8,
                        children: [
                          for (final fact in facts)
                            SizedBox(width: width, child: _FactRow(fact)),
                        ],
                      );
                    },
                  ),
                ),
              ],
              if (tags.isNotEmpty) ...[
                const SizedBox(height: 14),
                const _Caption('标签'),
                const SizedBox(height: 7),
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: [
                    for (final tag in tags)
                      LinkChip(
                        label: tag.name,
                        television: television,
                        onTap: tag.id.isEmpty || onTag == null
                            ? null
                            : () => onTag!(tag),
                      ),
                  ],
                ),
              ],
              if (links.isNotEmpty) ...[
                const SizedBox(height: 14),
                const _Caption('外部链接'),
                const SizedBox(height: 7),
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: [
                    for (final link in links)
                      // A TV has no browser, so it shows the IDs instead.
                      television
                          ? LinkChip(
                              label: link.id.isEmpty
                                  ? link.label
                                  : '${link.label} ${link.id}',
                              television: true,
                            )
                          : LinkChip(
                              label: link.label,
                              television: false,
                              onTap: () => openWebPage(context, link.url),
                            ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// On TV, a place the remote can stop at to read the facts: a screen
/// that only scrolls with focus would otherwise pass the card by, and the
/// tags below it would be out of reach from the cast row's right side.
class _ReadingStop extends StatefulWidget {
  const _ReadingStop({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<_ReadingStop> createState() => _ReadingStopState();
}

class _ReadingStopState extends State<_ReadingStop> {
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
            alignment: 0.28,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return Focus(
      onFocusChange: _onFocus,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: _focused
              ? MaokaiColors.accent.withValues(alpha: 0.06)
              : Colors.transparent,
          border: Border.all(
            color: _focused ? MaokaiColors.accent : Colors.transparent,
            width: 2,
          ),
          borderRadius: BorderRadius.circular(10),
        ),
        child: widget.child,
      ),
    );
  }
}

class _FactRow extends StatelessWidget {
  const _FactRow(this.fact);

  final DetailFact fact;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(width: 76, child: _Caption(fact.label)),
      Expanded(
        child: Text(
          fact.value,
          style: const TextStyle(fontSize: 14, height: 1.45),
        ),
      ),
    ],
  );
}

class _Caption extends StatelessWidget {
  const _Caption(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      color: MaokaiColors.muted,
      fontSize: 13,
      height: 1.55,
      fontWeight: FontWeight.w600,
    ),
  );
}
