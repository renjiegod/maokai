import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

class UpdateRelease {
  const UpdateRelease({
    required this.version,
    required this.name,
    required this.url,
    required this.size,
    required this.checksum,
    required this.notes,
  });

  final String version;
  final String name;
  final Uri url;
  final int size;
  final String checksum;
  final String notes;
}

class UpdateFailure implements Exception {
  const UpdateFailure(this.code, this.message, {this.status});

  final String code;
  final String message;
  final int? status;
}

final _version = RegExp(
  r'^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$',
);
final _digest = RegExp(r'^[0-9a-fA-F]{64}$');
final _filename = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$');
final _githubReleasePath = RegExp(
  r'^/repos/([a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+)/releases/latest$',
);
final _androidAsset = RegExp(
  r'^app-(arm64-v8a|armeabi-v7a|x86_64)-(mobile|tv)-release\.apk$',
);
const _githubAssetHosts = {
  'github.com',
  'release-assets.githubusercontent.com',
  'objects.githubusercontent.com',
};
const _maxPackageSize = 1024 * 1024 * 1024;
const _invalidRelease = UpdateFailure('invalid_release', '无法读取正式版更新信息。');
const _missingAsset = UpdateFailure(
  'missing_update_asset',
  '新版缺少适用于此设备且可校验的安装包。',
);

String? _githubRepository(Uri uri) {
  if (uri.scheme != 'https' ||
      uri.host != 'api.github.com' ||
      uri.port != 443) {
    return null;
  }
  return _githubReleasePath.firstMatch(uri.path)?[1];
}

bool _isNewer(String version, String installedVersion) {
  final candidate = _version.firstMatch(version);
  final installed = installedVersion.split('+').first;
  final current = _version.firstMatch(installed.split('-').first);
  if (candidate == null || current == null) {
    throw const UpdateFailure('invalid_version', '更新源或本机的版本号无效。');
  }
  for (var part = 1; part <= 3; part++) {
    final comparison = int.parse(candidate[part]!)
        .compareTo(int.parse(current[part]!));
    if (comparison != 0) return comparison > 0;
  }
  return installed.contains('-');
}

Map<Object?, Object?>? _namedAsset(List<Object?> assets, String name) {
  final matching = assets.whereType<Map<Object?, Object?>>().where(
    (asset) => asset['name'] == name,
  );
  return matching.length == 1 ? matching.single : null;
}

UpdateRelease _offer({
  required String version,
  required String name,
  required Uri url,
  required Object? size,
  required Object? digest,
  required Object? notes,
}) {
  if (!_filename.hasMatch(name) ||
      size is! int ||
      size <= 0 ||
      size > _maxPackageSize ||
      digest is! String ||
      !_digest.hasMatch(digest)) {
    throw _missingAsset;
  }
  return UpdateRelease(
    version: version,
    name: name,
    url: url,
    size: size,
    checksum: digest.toLowerCase(),
    notes: notes is String
        ? String.fromCharCodes(notes.trim().runes.take(3000))
        : '',
  );
}

/// Finds the asset for this build, accepting the public Android file names.
({String name, Map<Object?, Object?>? asset}) _releaseAsset(
  List<Object?> assets,
  String assetName,
) {
  var name = assetName;
  var asset = _namedAsset(assets, name);
  final android = _androidAsset.firstMatch(assetName);
  if (asset == null && android != null) {
    final platform = android[2] == 'tv' ? 'Android-TV' : 'Android';
    name = 'Maokai-$platform-${android[1]}.apk';
    asset = _namedAsset(assets, name);
  }
  return (name: name, asset: asset);
}

bool _isGitHubAsset(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    _githubAssetHosts.contains(uri.host);

UpdateRelease? selectUpdate(
  Object? value, {
  required Uri manifestUri,
  required String installedVersion,
  required String assetName,
}) {
  if (value case {
    'schema': 1,
    'version': final String version,
    'build': final int build,
    'assets': final List<Object?> assets,
  }) {
    if (build < 1) {
      throw const UpdateFailure('invalid_version', '更新源或本机的版本号无效。');
    }
    if (!_isNewer(version, installedVersion)) return null;
    final asset = _namedAsset(assets, assetName);
    return _offer(
      version: version,
      name: assetName,
      url: manifestUri.resolve('releases/$version+$build/$assetName'),
      size: asset?['size'],
      digest: asset?['sha256'],
      notes: value['notes'],
    );
  }
  // maokai-server: the manifest names each package's absolute URL.
  if (value case {
    'schema': 2,
    'version': final String version,
    'assets': final List<Object?> assets,
  }) {
    if (!_isNewer(version, installedVersion)) return null;
    final (:name, :asset) = _releaseAsset(assets, assetName);
    final url = Uri.tryParse('${asset?['url']}');
    if (asset == null ||
        url == null ||
        url.hasFragment ||
        !(_isGitHubAsset(url) ||
            (url.scheme == manifestUri.scheme &&
                url.host == manifestUri.host &&
                url.port == manifestUri.port))) {
      throw _missingAsset;
    }
    return _offer(
      version: version,
      name: name,
      url: url,
      size: asset['size'],
      digest: asset['sha256'],
      notes: value['notes'],
    );
  }
  throw _invalidRelease;
}

UpdateRelease? _selectGitHubUpdate(
  Object? value, {
  required String repository,
  required String installedVersion,
  required String assetName,
}) {
  if (value
      case {
        'draft': false,
        'prerelease': false,
        'tag_name': final String tag,
        'assets': final List<Object?> assets,
      }
      when tag.startsWith('v')) {
    final version = tag.substring(1);
    if (!_isNewer(version, installedVersion)) return null;
    final (:name, :asset) = _releaseAsset(assets, assetName);
    if (asset?['state'] != 'uploaded') throw _missingAsset;
    final digest = asset?['digest'];
    return _offer(
      version: version,
      name: name,
      url: Uri.https('github.com', '/$repository/releases/download/$tag/$name'),
      size: asset?['size'],
      digest: digest is String && digest.startsWith('sha256:')
          ? digest.substring(7)
          : null,
      notes: value['body'],
    );
  }
  throw _invalidRelease;
}

class UpdateClient {
  UpdateClient(this.source, {Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 30),
            ),
          );

  UpdateClient.github(String repository, {Dio? dio})
    : this(
        repository.isEmpty
            ? ''
            : Uri.https(
                'api.github.com',
                '/repos/$repository/releases/latest',
              ).toString(),
        dio: dio,
      );

  static const _badDownload = UpdateFailure(
    'update_checksum',
    '安装包大小或 SHA-256 校验失败，请重新下载。',
  );

  final String source;
  final Dio _dio;
  bool get configured => source.trim().isNotEmpty;

  Uri _manifestUri() {
    final uri = Uri.tryParse(source.trim());
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.pathSegments.lastOrNull != 'latest.json' &&
            _githubRepository(uri) == null) ||
        uri.port < 1 ||
        uri.port > 65535 ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' &&
                (uri.host == 'localhost' ||
                    InternetAddress.tryParse(uri.host)?.isLoopback == true)))) {
      throw const UpdateFailure('invalid_update_source', '更新源地址无效，请检查更新配置。');
    }
    return uri;
  }

  Future<UpdateRelease?> check({
    required String version,
    required String asset,
  }) async {
    final uri = _manifestUri();
    final bytes = <int>[];
    await for (final chunk in _read(uri, uri)) {
      if (bytes.length + chunk.length > 512 * 1024) {
        throw const UpdateFailure('invalid_release', '更新信息超出大小限制。');
      }
      bytes.addAll(chunk);
    }
    try {
      final value = jsonDecode(utf8.decode(bytes));
      final repository = _githubRepository(uri);
      if (repository != null) {
        return _selectGitHubUpdate(
          value,
          repository: repository,
          installedVersion: version,
          assetName: asset,
        );
      }
      return selectUpdate(
        value,
        manifestUri: uri,
        installedVersion: version,
        assetName: asset,
      );
    } on FormatException {
      throw _invalidRelease;
    }
  }

  Future<File> download(
    UpdateRelease release,
    Directory cache, {
    required void Function(int bytes) onProgress,
    required void Function() onVerify,
  }) async {
    final manifestUri = _manifestUri();
    if (!_filename.hasMatch(release.name)) {
      throw const UpdateFailure('invalid_update_url', '安装包文件名无效。');
    }
    await cache.create(recursive: true);
    final stage = await cache.createTemp('download-');
    final partial = File(p.join(stage.path, 'package.part'));
    var complete = false;
    try {
      var count = 0;
      final output = await partial.open(mode: FileMode.writeOnly);
      try {
        await for (final chunk in _read(
          release.url,
          manifestUri,
          download: true,
        )) {
          count += chunk.length;
          if (count > release.size) throw _badDownload;
          await output.writeFrom(chunk);
          onProgress(count);
        }
      } finally {
        await output.close();
      }
      onVerify();
      await verify(release, partial);
      final file = await partial.rename(p.join(stage.path, release.name));
      complete = true;
      return file;
    } finally {
      if (!complete) await removeDownload(stage);
    }
  }

  Future<void> verify(UpdateRelease release, File file) async {
    if (await file.length() != release.size ||
        (await sha256.bind(file.openRead()).first).toString() !=
            release.checksum) {
      throw _badDownload;
    }
  }

  Stream<List<int>> _read(
    Uri uri,
    Uri manifestUri, {
    bool download = false,
  }) async* {
    final github = _githubRepository(manifestUri) != null;
    for (var redirects = 0; redirects <= 5; redirects++) {
      // Packages may live on GitHub whichever source listed them; every
      // download is checked against the manifest's size and SHA-256.
      final trusted = download && _isGitHubAsset(uri)
          ? true
          : github
          ? uri == manifestUri && !download
          : uri.scheme == manifestUri.scheme &&
                uri.host == manifestUri.host &&
                uri.port == manifestUri.port;
      if (!trusted || uri.userInfo.isNotEmpty || uri.hasFragment) {
        throw const UpdateFailure('invalid_update_url', '更新下载地址无效。');
      }
      final cancel = CancelToken();
      try {
        final response = await _dio.getUri<ResponseBody>(
          uri,
          cancelToken: cancel,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: false,
            validateStatus: (_) => true,
            headers: {
              'accept-encoding': 'identity',
              if (!download) ...{
                'accept': github
                    ? 'application/vnd.github+json'
                    : 'application/json',
                'cache-control': 'no-cache',
              },
            },
          ),
        );
        if (response.statusCode == 200) {
          yield* response.data!.stream;
          return;
        }
        final location = response.headers.value('location');
        if (redirects < 5 &&
            location != null &&
            const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
          uri = uri.resolve(location);
          continue;
        }
        final message = !download && response.statusCode == 404
            ? '更新源暂无可公开访问的正式版本。'
            : '更新服务器暂时无法提供${download ? '安装包' : '版本信息'}。';
        throw UpdateFailure(
          'update_http',
          message,
          status: response.statusCode,
        );
      } finally {
        cancel.cancel();
      }
    }
  }

  void close() => _dio.close(force: true);
}

Future<void> removeDownload(Directory directory) async {
  try {
    await directory.delete(recursive: true);
  } on FileSystemException {
    // A system installer can still have the package open.
  }
}
