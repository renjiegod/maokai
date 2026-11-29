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
  });

  final String serverId;
  final String userId;
  final String serverName;
  final String userName;
  final String token;
  final EmbyRoute route;
  final String deviceId;

  String get key => embyStorageKey([serverId, userId]);

  EmbyAccount withRoute(EmbyRoute route) => EmbyAccount(
    serverId: serverId,
    userId: userId,
    serverName: serverName,
    userName: userName,
    token: token,
    route: route,
    deviceId: deviceId,
  );
}

class EmbyUserData {
  const EmbyUserData({
    this.played = false,
    this.isFavorite = false,
    this.positionTicks = 0,
  });

  factory EmbyUserData.fromJson(Map<String, dynamic> json) => EmbyUserData(
    played: json['Played'] == true,
    isFavorite: json['IsFavorite'] == true,
    positionTicks: embyInt(json['PlaybackPositionTicks']) ?? 0,
  );

  final bool played;
  final bool isFavorite;
  final int positionTicks;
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
    this.seriesPrimaryImageTag,
    this.parentBackdropImageTag,
    this.parentBackdropItemId,
    this.collectionType,
    this.communityRating,
    this.userData = const EmbyUserData(),
    this.mediaSources = const [],
    this.mediaSegments = const [],
  });

  factory EmbyItem.fromJson(Map<String, dynamic> json) {
    final type = embyString(json['Type']) ?? 'Unknown';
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
      primaryImageTag: embyString(embyObject(json['ImageTags'])['Primary']),
      backdropImageTag: _firstString(json['BackdropImageTags']),
      seriesPrimaryImageTag: embyString(json['SeriesPrimaryImageTag']),
      parentBackdropImageTag: _firstString(json['ParentBackdropImageTags']),
      parentBackdropItemId: embyString(json['ParentBackdropItemId']),
      collectionType: embyString(json['CollectionType']),
      communityRating: double.tryParse(
        embyString(json['CommunityRating']) ?? '',
      ),
      userData: EmbyUserData.fromJson(embyObject(json['UserData'])),
      mediaSources: embyObjects(json['MediaSources'])
          .map(EmbyMediaSource.fromJson)
          .toList(),
      mediaSegments: embyObjects(json['Chapters'])
          .map(EmbyMediaSegment.fromJson)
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
  final String? seriesPrimaryImageTag;
  final String? parentBackdropImageTag;
  final String? parentBackdropItemId;
  final String? collectionType;
  final double? communityRating;
  final EmbyUserData userData;
  final List<EmbyMediaSource> mediaSources;
  final List<EmbyMediaSegment> mediaSegments;

  bool get isPlayable =>
      type == 'Movie' || type == 'Episode' || type == 'Video';

  static String? _firstString(Object? values) =>
      values is List && values.isNotEmpty ? embyString(values.first) : null;
}

class EmbyMediaSegment {
  const EmbyMediaSegment({required this.startTicks, required this.name});

  factory EmbyMediaSegment.fromJson(Map<String, dynamic> json) =>
      EmbyMediaSegment(
        startTicks: embyInt(json['StartPositionTicks']) ?? 0,
        name: embyString(json['Name']) ?? '',
      );

  final int startTicks;
  final String name;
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
