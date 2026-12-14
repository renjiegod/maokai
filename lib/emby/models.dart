import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../diagnostics.dart';

String embyStorageKey(Iterable<Object?> values) =>
    sha256.convert(utf8.encode(jsonEncode(values.toList()))).toString();

Map<String, dynamic> embyObject(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : const {};

List<Map<String, dynamic>> embyObjects(Object? value) =>
    value is List ? value.whereType<Map>().map(embyObject).toList() : const [];

String? embyString(Object? value) => switch (value) {
  String() when value.isNotEmpty => value,
  num() => value.toString(),
  _ => null,
};

int? embyInt(Object? value) => switch (value) {
  int() => value,
  String() => int.tryParse(value),
  _ => null,
};

double? embyDouble(Object? value) => switch (value) {
  num() => value.toDouble(),
  String() => double.tryParse(value),
  _ => null,
};

/// Emby sends ISO 8601 times in UTC, sometimes with 7 fractional digits.
DateTime? embyDate(Object? value) {
  if (value is! String || value.isEmpty) return null;
  final trimmed = value.replaceFirstMapped(
    RegExp(r'(\.\d{6})\d+'),
    (match) => match.group(1)!,
  );
  final parsed = DateTime.tryParse(trimmed);
  // Emby uses 0001-01-01 for unknown dates.
  return parsed == null || parsed.year < 1800 ? null : parsed;
}

List<String> embyStrings(Object? value) => value is List
    ? value.map(embyString).whereType<String>().toList()
    : const [];

enum EmbyErrorKind {
  invalidInput,
  invalidAddress,
  invalidResponse,
  wrongServer,
  unauthorized,
  forbidden,
  notFound,
  proxyAuth,
  proxyUnreachable,
  timeout,
  tls,
  network,
  cancelled,
  server,
}

class EmbyException implements Exception {
  const EmbyException(
    this.kind,
    this.message, {
    this.statusCode,
    this.details = const {},
    this.diagnostic,
  });

  final EmbyErrorKind kind;
  final String message;
  final int? statusCode;
  final Map<String, Object?> details;
  final AppDiagnostic? diagnostic;

  @override
  String toString() => diagnostic?.description ?? message;
}

AppDiagnostic? failureDiagnostic(Object? error) => switch (error) {
  AppDiagnostic() => error,
  EmbyException(:final diagnostic) => diagnostic,
  _ => null,
};

AppDiagnostic recordFailure(
  Object error,
  StackTrace? stack, {
  required String operation,
  String message = '操作未完成，请稍后重试。',
  int? statusCode,
  String? id,
  Map<String, Object?> context = const {},
  DiagnosticLog? log,
}) {
  final emby = error is EmbyException ? error : null;
  return failureDiagnostic(error) ??
      (log ?? DiagnosticLog.shared).record(
        id: id,
        operation: operation,
        code: emby?.kind.name ?? 'unexpected',
        message: emby?.message ?? message,
        statusCode: emby?.statusCode ?? statusCode,
        cause: emby == null ? error : null,
        stackTrace: stack,
        context: {...context, ...?emby?.details},
      );
}

class EmbyProxy {
  const EmbyProxy({
    required this.host,
    required this.port,
    this.username,
    this.password,
  });

  final String host;
  final int port;
  final String? username;
  final String? password;

  void validate() {
    final address = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    if (address.isEmpty ||
        RegExp(r'[\s/@?#;\\%\[\]]').hasMatch(address) ||
        (address.contains(':') && InternetAddress.tryParse(address) == null) ||
        (address != host && !address.contains(':')) ||
        port < 1 ||
        port > 65535) {
      throw const EmbyException(EmbyErrorKind.invalidAddress, '请输入有效的代理主机和端口。');
    }
    if (username?.contains(':') ?? false) {
      throw const EmbyException(
        EmbyErrorKind.invalidAddress,
        'HTTP Basic 代理的用户名不能包含冒号。',
      );
    }
  }
}

class EmbyRoute {
  const EmbyRoute({required this.baseUri, this.proxy});

  final Uri baseUri;
  final EmbyProxy? proxy;

  Map<String, Object?> get diagnosticContext => {
    'server': diagnosticOrigin(baseUri),
    'route': proxy == null ? 'direct' : 'http_proxy',
    'proxyPort': ?proxy?.port,
    if (proxy case final settings?)
      if (RegExp(r'^[a-zA-Z0-9.:_\[\]-]{1,253}$').hasMatch(settings.host))
        'proxyHost': settings.host,
  };

  String get key => embyStorageKey([
    baseUri.toString(),
    proxy?.host,
    proxy?.port,
    proxy?.username,
  ]);

  Map<String, Object?> toPlatformMap() => {
    'id': key,
    'baseUrl': baseUri.toString(),
    'proxyHost': proxy?.host,
    'proxyPort': proxy?.port,
    'proxyUsername': proxy?.username,
    'proxyPassword': proxy?.password,
  };

  bool sameOrigin(Uri uri) =>
      uri.hasAuthority &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.userInfo.isEmpty &&
      uri.scheme == baseUri.scheme &&
      uri.host == baseUri.host &&
      uri.port == baseUri.port;

  bool allows(Uri uri) {
    if (!sameOrigin(uri)) return false;
    if (uri.pathSegments.any(
      (segment) => segment.contains('/') || segment.contains(r'\'),
    )) {
      return false;
    }
    final basePath = baseUri.normalizePath().path.replaceFirst(
      RegExp(r'/+$'),
      '',
    );
    final targetPath = uri.normalizePath().path;
    return basePath.isEmpty ||
        targetPath == basePath ||
        targetPath.startsWith('$basePath/');
  }
}

class EmbyServer {
  const EmbyServer({
    required this.route,
    required this.id,
    required this.name,
    required this.version,
  });

  final EmbyRoute route;
  final String id;
  final String name;
  final String version;
}

class EmbyAccount {
  const EmbyAccount({
    required this.serverId,
    required this.userId,
    required this.serverName,
    required this.userName,
    required this.token,
    required this.route,
    required this.deviceId,
    this.restored = false,
    this.authenticatedAt = 0,
  });

  final String serverId;
  final String userId;
  final String serverName;
  final String userName;
  final String token;
  final EmbyRoute route;
  final String deviceId;

  /// This token is also in use on the device that originally signed in.
  final bool restored;
  final int authenticatedAt;

  String get key => embyStorageKey([serverId, userId]);

  EmbyAccount withRoute(EmbyRoute route) => EmbyAccount(
    serverId: serverId,
    userId: userId,
    serverName: serverName,
    userName: userName,
    token: token,
    route: route,
    deviceId: deviceId,
    restored: restored,
    authenticatedAt: authenticatedAt,
  );
}

class EmbyUserData {
  const EmbyUserData({
    this.played = false,
    this.isFavorite = false,
    this.favoritedAt,
    this.positionTicks = 0,
    this.unplayedItemCount,
    this.playCount = 0,
    this.lastPlayedDate,
  });

  factory EmbyUserData.fromJson(Map<String, dynamic> json) => EmbyUserData(
    played: json['Played'] == true,
    isFavorite: json['IsFavorite'] == true,
    favoritedAt: embyDate(json['DateFavorited'] ?? json['FavoriteDate']),
    positionTicks: embyInt(json['PlaybackPositionTicks']) ?? 0,
    unplayedItemCount: embyInt(json['UnplayedItemCount']),
    playCount: embyInt(json['PlayCount']) ?? 0,
    lastPlayedDate: embyDate(json['LastPlayedDate']),
  );

  final bool played;
  final bool isFavorite;
  final DateTime? favoritedAt;
  final int positionTicks;

  /// Episodes left to watch in a series or season.
  final int? unplayedItemCount;
  final int playCount;
  final DateTime? lastPlayedDate;
}

/// A cast or crew member listed on an item.
class EmbyPerson {
  const EmbyPerson({
    required this.id,
    required this.name,
    this.role,
    this.type,
    this.primaryImageTag,
  });

  factory EmbyPerson.fromJson(Map<String, dynamic> json) => EmbyPerson(
    id: embyString(json['Id']) ?? '',
    name: embyString(json['Name']) ?? '',
    role: embyString(json['Role']),
    type: embyString(json['Type']),
    primaryImageTag: embyString(json['PrimaryImageTag']),
  );

  final String id;
  final String name;

  /// The character for actors, otherwise empty.
  final String? role;

  /// Actor, Director, Writer, Producer, GuestStar, Composer…
  final String? type;
  final String? primaryImageTag;

  /// The person as an item, for portraits and the filmography page.
  EmbyItem get asItem => EmbyItem(
    id: id,
    name: name,
    type: 'Person',
    primaryImageTag: primaryImageTag,
  );
}

/// A genre or studio reference on an item.
class EmbyReference {
  const EmbyReference({required this.id, required this.name});

  factory EmbyReference.fromJson(Map<String, dynamic> json) => EmbyReference(
    id: embyString(json['Id']) ?? '',
    name: embyString(json['Name']) ?? '',
  );

  final String id;
  final String name;
}

/// One page of a list endpoint and the size of the whole list.
class EmbyPage {
  const EmbyPage(this.items, {this.total});

  final List<EmbyItem> items;

  /// Null when the server did not count the records.
  final int? total;
}

/// An item in a playlist. Removing it needs [entryId], the ID of its place
/// in the playlist, since a playlist can hold the same item twice.
class EmbyPlaylistEntry {
  const EmbyPlaylistEntry({required this.item, required this.entryId});

  final EmbyItem item;
  final String entryId;
}

class EmbyItem {
  const EmbyItem({
    required this.id,
    required this.name,
    required this.type,
    this.overview,
    this.productionYear,
    this.runtimeTicks,
    this.seriesId,
    this.seriesName,
    this.seasonId,
    this.seasonNumber,
    this.episodeNumber,
    this.primaryImageTag,
    this.backdropImageTag,
    this.backdropImageTags = const [],
    this.screenshotImageTags = const [],
    this.seriesPrimaryImageTag,
    this.parentBackdropImageTag,
    this.parentBackdropItemId,
    this.collectionType,
    this.communityRating,
    this.userData = const EmbyUserData(),
    this.mediaSources = const [],
    this.mediaSegments = const [],
    this.parentId,
    this.isFolder = false,
    this.thumbImageTag,
    this.parentThumbItemId,
    this.parentThumbImageTag,
    this.seriesThumbImageTag,
    this.logoImageTag,
    this.parentLogoItemId,
    this.parentLogoImageTag,
    this.genres = const [],
    this.genreItems = const [],
    this.studios = const [],
    this.people = const [],
    this.officialRating,
    this.criticRating,
    this.premiereDate,
    this.endDate,
    this.dateCreated,
    this.status,
    this.tagline,
    this.childCount,
    this.recursiveItemCount,
    this.locationType,
    this.path,
    this.productionLocations = const [],
    this.providerIds = const {},
    this.originalTitle,
    this.tags = const [],
    this.externalUrls = const [],
  });

  factory EmbyItem.fromJson(Map<String, dynamic> json) {
    final type = embyString(json['Type']) ?? 'Unknown';
    final images = embyObject(json['ImageTags']);
    return EmbyItem(
      id: embyString(json['Id']) ?? '',
      name: embyString(json['Name']) ?? '未命名',
      type: type,
      overview: embyString(json['Overview']),
      productionYear: embyInt(json['ProductionYear']),
      runtimeTicks: embyInt(json['RunTimeTicks']),
      seriesId: embyString(json['SeriesId']),
      seriesName: embyString(json['SeriesName']),
      seasonId: embyString(json['SeasonId']),
      seasonNumber: embyInt(
        json[type == 'Season' ? 'IndexNumber' : 'ParentIndexNumber'],
      ),
      episodeNumber: type == 'Episode' ? embyInt(json['IndexNumber']) : null,
      primaryImageTag: embyString(images['Primary']),
      backdropImageTag: _firstString(json['BackdropImageTags']),
      backdropImageTags: embyStrings(json['BackdropImageTags']),
      screenshotImageTags: embyStrings(json['ScreenshotImageTags']),
      seriesPrimaryImageTag: embyString(json['SeriesPrimaryImageTag']),
      parentBackdropImageTag: _firstString(json['ParentBackdropImageTags']),
      parentBackdropItemId: embyString(json['ParentBackdropItemId']),
      collectionType: embyString(json['CollectionType']),
      communityRating: embyDouble(json['CommunityRating']),
      userData: EmbyUserData.fromJson(embyObject(json['UserData'])),
      mediaSources: embyObjects(json['MediaSources'])
          .map(EmbyMediaSource.fromJson)
          .toList(),
      mediaSegments: [
        for (final (index, chapter) in embyObjects(json['Chapters']).indexed)
          EmbyMediaSegment.fromJson(chapter, index: index),
      ],
      parentId: embyString(json['ParentId']),
      isFolder: json['IsFolder'] == true,
      thumbImageTag: embyString(images['Thumb']),
      parentThumbItemId: embyString(json['ParentThumbItemId']),
      parentThumbImageTag: embyString(json['ParentThumbImageTag']),
      seriesThumbImageTag: embyString(json['SeriesThumbImageTag']),
      logoImageTag: embyString(images['Logo']),
      parentLogoItemId: embyString(json['ParentLogoItemId']),
      parentLogoImageTag: embyString(json['ParentLogoImageTag']),
      genres: embyStrings(json['Genres']),
      genreItems: embyObjects(json['GenreItems'])
          .map(EmbyReference.fromJson)
          .where((genre) => genre.id.isNotEmpty && genre.name.isNotEmpty)
          .toList(),
      studios: embyObjects(json['Studios'])
          .map(EmbyReference.fromJson)
          .where((studio) => studio.name.isNotEmpty)
          .toList(),
      people: embyObjects(json['People'])
          .map(EmbyPerson.fromJson)
          .where((person) => person.id.isNotEmpty && person.name.isNotEmpty)
          .toList(),
      officialRating: embyString(json['OfficialRating']),
      criticRating: embyDouble(json['CriticRating']),
      premiereDate: embyDate(json['PremiereDate']),
      endDate: embyDate(json['EndDate']),
      dateCreated: embyDate(json['DateCreated']),
      status: embyString(json['Status']),
      tagline: embyStrings(json['Taglines']).firstOrNull,
      childCount: embyInt(json['ChildCount']),
      recursiveItemCount: embyInt(json['RecursiveItemCount']),
      locationType: embyString(json['LocationType']),
      path: embyString(json['Path']),
      productionLocations: embyStrings(json['ProductionLocations']),
      providerIds: {
        for (final entry in embyObject(json['ProviderIds']).entries)
          if (embyString(entry.value) case final String value)
            entry.key.toLowerCase(): value,
      },
      originalTitle: embyString(json['OriginalTitle']),
      tags: _tags(json),
      externalUrls: embyObjects(json['ExternalUrls'])
          .map(EmbyLink.fromJson)
          .where((link) => link.name.isNotEmpty && link.url.isNotEmpty)
          .toList(),
    );
  }

  final String id;
  final String name;
  final String type;
  final String? overview;
  final int? productionYear;
  final int? runtimeTicks;
  final String? seriesId;
  final String? seriesName;
  final String? seasonId;
  final int? seasonNumber;
  final int? episodeNumber;
  final String? primaryImageTag;
  final String? backdropImageTag;

  /// Tags of all the item's own backdrops in the server's order. The first
  /// is [backdropImageTag].
  final List<String> backdropImageTags;

  /// Tags of screenshots, which some servers still list for videos.
  final List<String> screenshotImageTags;
  final String? seriesPrimaryImageTag;
  final String? parentBackdropImageTag;
  final String? parentBackdropItemId;
  final String? collectionType;
  final double? communityRating;
  final EmbyUserData userData;
  final List<EmbyMediaSource> mediaSources;
  final List<EmbyMediaSegment> mediaSegments;
  final String? parentId;
  final bool isFolder;
  final String? thumbImageTag;
  final String? parentThumbItemId;
  final String? parentThumbImageTag;
  final String? seriesThumbImageTag;
  final String? logoImageTag;
  final String? parentLogoItemId;
  final String? parentLogoImageTag;
  final List<String> genres;

  /// Genres with IDs, for browsing a library by genre.
  final List<EmbyReference> genreItems;
  final List<EmbyReference> studios;
  final List<EmbyPerson> people;

  /// Content rating such as PG-13 or TV-MA.
  final String? officialRating;

  /// Critic score from 0 to 100.
  final double? criticRating;

  /// Release or air date. For people, the birth date.
  final DateTime? premiereDate;

  /// When a series ended. For people, the death date.
  final DateTime? endDate;

  /// When the item was added to the server.
  final DateTime? dateCreated;

  /// Continuing or Ended for series.
  final String? status;
  final String? tagline;
  final int? childCount;
  final int? recursiveItemCount;

  /// Virtual for episodes that the library knows of but has no file for.
  final String? locationType;
  final String? path;

  /// For people, the birth place.
  final List<String> productionLocations;

  /// External IDs keyed by lower-case provider, e.g. tmdb, imdb, tvdb.
  final Map<String, String> providerIds;

  /// The title in its original language, when the server has one.
  final String? originalTitle;

  /// Tags with their IDs when the server lists them, else by name only.
  final List<EmbyReference> tags;

  /// Pages about the item on metadata sites, as the server links them.
  final List<EmbyLink> externalUrls;

  bool get isPlayable =>
      type == 'Movie' || type == 'Episode' || type == 'Video';

  bool get isVirtual => locationType == 'Virtual';

  /// Whether any version carries a Chinese subtitle, embedded or external.
  bool get hasChineseSubtitles =>
      mediaSources.any((source) => source.hasChineseSubtitles);

  static String? _firstString(Object? values) =>
      values is List && values.isNotEmpty ? embyString(values.first) : null;

  /// Some servers fill only TagItems and others only Tags.
  static List<EmbyReference> _tags(Map<String, dynamic> json) {
    final items = embyObjects(json['TagItems'])
        .map(EmbyReference.fromJson)
        .where((tag) => tag.name.isNotEmpty)
        .toList();
    if (items.isNotEmpty) return items;
    return [
      for (final name in embyStrings(json['Tags']))
        EmbyReference(id: '', name: name),
    ];
  }
}

/// A named link to a page about an item, such as its IMDb page.
class EmbyLink {
  const EmbyLink({required this.name, required this.url});

  factory EmbyLink.fromJson(Map<String, dynamic> json) => EmbyLink(
    name: embyString(json['Name']) ?? '',
    url: embyString(json['Url']) ?? '',
  );

  final String name;
  final String url;
}

class EmbyMediaSegment {
  const EmbyMediaSegment({
    required this.startTicks,
    required this.name,
    this.index = 0,
    this.imageTag,
  });

  factory EmbyMediaSegment.fromJson(
    Map<String, dynamic> json, {
    int index = 0,
  }) => EmbyMediaSegment(
    startTicks: embyInt(json['StartPositionTicks']) ?? 0,
    name: embyString(json['Name']) ?? '',
    index: index,
    imageTag: embyString(json['ImageTag']),
  );

  final int startTicks;
  final String name;

  /// Position in the item's chapter list, used for chapter images.
  final int index;
  final String? imageTag;
}

const _chineseLanguages = {
  'chi',
  'zho',
  'chs',
  'cht',
  'zh',
  'cmn',
  'yue',
  'zh-cn',
  'zh-tw',
  'zh-hk',
  'zh-sg',
  'zh-hans',
  'zh-hant',
};

final _chineseLabel = RegExp(
  r'中文|中字|简|繁|簡|國語|国语|粤语|chs|cht|chinese|mandarin|cantonese|zh[-_]?(?:cn|tw|hk|hans|hant)\b|\bzh\b',
  caseSensitive: false,
);

/// Whether a subtitle stream is Chinese, judged by language code or title.
bool isChineseSubtitle(EmbyMediaStream stream) {
  if (stream.type != 'Subtitle') return false;
  final language = stream.language?.toLowerCase();
  if (language != null && _chineseLanguages.contains(language)) return true;
  return _chineseLabel.hasMatch(stream.title ?? '');
}

class EmbyMediaSource {
  const EmbyMediaSource({
    required this.id,
    this.name,
    this.container,
    this.supportsDirectPlay = false,
    this.supportsDirectStream = false,
    this.supportsTranscoding = false,
    this.directStreamUrl,
    this.transcodingUrl,
    this.transcodingSubProtocol,
    this.runTimeTicks,
    this.defaultAudioStreamIndex,
    this.defaultSubtitleStreamIndex,
    this.streams = const [],
    this.bitrate,
    this.size,
    this.path,
    this.protocol,
  });

  factory EmbyMediaSource.fromJson(Map<String, dynamic> json) =>
      EmbyMediaSource(
        id: embyString(json['Id']) ?? '',
        name: embyString(json['Name']),
        container: embyString(json['Container']),
        supportsDirectPlay: json['SupportsDirectPlay'] == true,
        supportsDirectStream: json['SupportsDirectStream'] == true,
        supportsTranscoding: json['SupportsTranscoding'] == true,
        directStreamUrl: embyString(json['DirectStreamUrl']),
        transcodingUrl: embyString(json['TranscodingUrl']),
        transcodingSubProtocol: embyString(json['TranscodingSubProtocol']),
        runTimeTicks: embyInt(json['RunTimeTicks']),
        defaultAudioStreamIndex: embyInt(json['DefaultAudioStreamIndex']),
        defaultSubtitleStreamIndex: embyInt(json['DefaultSubtitleStreamIndex']),
        streams: embyObjects(json['MediaStreams'])
            .map(EmbyMediaStream.fromJson)
            .where((stream) => stream.index >= 0)
            .toList(),
        bitrate: embyInt(json['Bitrate']),
        size: embyInt(json['Size']),
        path: embyString(json['Path']),
        protocol: embyString(json['Protocol']),
      );

  final String id;
  final String? name;
  final String? container;
  final bool supportsDirectPlay;
  final bool supportsDirectStream;
  final bool supportsTranscoding;
  final String? directStreamUrl;
  final String? transcodingUrl;
  final String? transcodingSubProtocol;
  final int? runTimeTicks;
  final int? defaultAudioStreamIndex;
  final int? defaultSubtitleStreamIndex;
  final int? bitrate;
  final List<EmbyMediaStream> streams;

  /// File size in bytes.
  final int? size;
  final String? path;

  /// File or Http. Http sources are STRM links or remote files.
  final String? protocol;

  EmbyMediaStream? get video =>
      streams.where((stream) => stream.type == 'Video').firstOrNull;

  bool get hasChineseSubtitles =>
      streams.any(isChineseSubtitle) ||
      RegExp(r'中字|中文字幕|简中|繁中').hasMatch(name ?? '');
}

class EmbyMediaStream {
  const EmbyMediaStream({
    required this.index,
    required this.type,
    this.codec,
    this.language,
    this.title,
    this.isExternal = false,
    this.deliveryUrl,
    this.deliveryMethod,
    this.isForced = false,
    this.isDefault = false,
    this.channels,
    this.width,
    this.height,
    this.bitRate,
    this.bitDepth,
    this.profile,
    this.videoRange,
    this.extendedVideoType,
    this.channelLayout,
    this.sampleRate,
    this.frameRate,
  });

  factory EmbyMediaStream.fromJson(Map<String, dynamic> json) =>
      EmbyMediaStream(
        index: embyInt(json['Index']) ?? -1,
        type: embyString(json['Type']) ?? 'Unknown',
        codec: embyString(json['Codec']),
        language: embyString(json['Language']),
        title: embyString(json['DisplayTitle']) ?? embyString(json['Title']),
        isExternal: json['IsExternal'] == true,
        deliveryUrl: embyString(json['DeliveryUrl']),
        deliveryMethod: embyString(json['DeliveryMethod']),
        isForced: json['IsForced'] == true,
        isDefault: json['IsDefault'] == true,
        channels: embyInt(json['Channels']),
        width: embyInt(json['Width']),
        height: embyInt(json['Height']),
        bitRate: embyInt(json['BitRate']),
        bitDepth: embyInt(json['BitDepth']),
        profile: embyString(json['Profile']),
        videoRange: embyString(json['VideoRange']),
        extendedVideoType: embyString(json['ExtendedVideoType']),
        channelLayout: embyString(json['ChannelLayout']),
        sampleRate: embyInt(json['SampleRate']),
        frameRate:
            embyDouble(json['RealFrameRate']) ??
            embyDouble(json['AverageFrameRate']),
      );

  final int index;
  final String type;
  final String? codec;
  final String? language;
  final String? title;
  final bool isExternal;
  final String? deliveryUrl;
  final String? deliveryMethod;
  final bool isForced;
  final bool isDefault;
  final int? channels;
  final int? width;
  final int? height;
  final int? bitRate;
  final int? bitDepth;
  final String? profile;

  /// SDR or HDR as reported by Emby.
  final String? videoRange;

  /// Emby 4.8+ detail such as DolbyVision or Hdr10Plus.
  final String? extendedVideoType;
  final String? channelLayout;
  final int? sampleRate;
  final double? frameRate;
}

class EmbyPlaybackInfo {
  const EmbyPlaybackInfo({
    required this.playSessionId,
    required this.mediaSources,
  });

  factory EmbyPlaybackInfo.fromJson(Map<String, dynamic> json) =>
      EmbyPlaybackInfo(
        playSessionId: embyString(json['PlaySessionId']),
        mediaSources: embyObjects(json['MediaSources'])
            .map(EmbyMediaSource.fromJson)
            .toList(),
      );

  final String? playSessionId;
  final List<EmbyMediaSource> mediaSources;
}

enum EmbyPlaybackEvent { started, progress, stopped }
