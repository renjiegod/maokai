import 'dart:io';

import 'package:dio/dio.dart';

import '../emby/emby.dart';
import '../network/global_proxy.dart';
import 'storage_client.dart';
import 'storage_models.dart';
import 'stream_server.dart';

/// Browses an AList server through its JSON API and streams files from its
/// signed `/d/` download route.
///
/// Without a username AList is used as a guest. Tokens last about two days
/// and are kept in the token store, so later clients of the connection go
/// on with them; a 401 code signs in again once. Accounts with two-step
/// verification sign in with a code from [prompts], which is therefore only
/// asked for when there is no token or AList rejects it; AList answers a
/// missing or wrong code with 402.
///
/// Folders can have access passwords. AList refuses a missing or wrong one
/// with code 403 and the same message it uses for folders the account may
/// not see, so a refused folder is treated as locked: the client sends the
/// password saved for the folder or the closest folder above it, asks
/// [prompts] when there is none or it is refused, and saves the one AList
/// accepts. Files in such folders come with signed download links.
class AListClient extends ProxiedStorageClient {
  AListClient(
    this.connection, {
    String? password,
    Dio? dio,
    FolderPasswordStore? folderPasswords,
    StorageTokenStore? tokens,
    this.prompts,
  }) : _password = password ?? '',
       _dio = dio ?? storageDio(),
       _folderStore = folderPasswords ?? MemoryFolderPasswordStore(),
       _tokens = tokens ?? MemoryTokenStore();

  static const pageSize = 500;
  static const _maxPages = 200;

  final StorageConnection connection;
  final String _password;
  final Dio _dio;
  final FolderPasswordStore _folderStore;
  final StorageTokenStore _tokens;

  /// Asks for folder passwords and two-step codes; without it locked
  /// folders fail with [StorageFolderLocked].
  final StoragePrompts? prompts;
  HttpClient? _http;
  String? _token;
  Future<void>? _restoring;
  Future<String>? _signingIn;
  bool _closed = false;
  Map<String, String>? _folderPasswords;

  /// Whether the account wants a two-step code. Once known, the code is
  /// asked for before signing in, since AList counts each refused sign-in
  /// towards locking the address out for a few minutes.
  bool _needsOtp = false;

  bool get guest => connection.anonymous || connection.username.isEmpty;

  /// The AList site, including the path it is served under, if any.
  Uri get base => Uri(
    scheme: connection.usesHttps ? 'https' : 'http',
    host: uriHost(connection.host),
    port: connection.port,
    pathSegments: storageSegments(connection.path),
  );

  Uri _endpoint(String path) =>
      base.replace(pathSegments: [...base.pathSegments, ...path.split('/')]);

  /// The signed address AList serves [path] from. It needs no token.
  Uri downloadUrl(String path, String? sign) => base.replace(
    pathSegments: [...base.pathSegments, 'd', ...storageSegments(path)],
    queryParameters: sign == null || sign.isEmpty ? null : {'sign': sign},
  );

  @override
  Future<List<StorageEntry>> list(String path) {
    final folder = normalizeStoragePath(path);
    return _unlocked(folder, (password) => _list(folder, password));
  }

  Future<List<StorageEntry>> _list(String folder, String password) async {
    final entries = <StorageEntry>[];
    for (var page = 1; page <= _maxPages; page++) {
      final data = await _call('api/fs/list', {
        'path': folder,
        'password': password,
        'page': page,
        'per_page': pageSize,
        'refresh': false,
      });
      final content = embyObjects(data['content']);
      for (final item in content) {
        final name = embyString(item['name']);
        if (name == null || name.contains('/')) continue;
        final isDirectory = item['is_dir'] == true;
        entries.add(
          StorageEntry(
            name: name,
            path: joinStoragePath(folder, name),
            isDirectory: isDirectory,
            size: isDirectory ? null : embyInt(item['size']),
            modified: embyDate(item['modified']),
            sign: embyString(item['sign']),
          ),
        );
      }
      final total = embyInt(data['total']) ?? entries.length;
      if (content.isEmpty || entries.length >= total) break;
    }
    return entries;
  }

  @override
  Future<PublishedStream> stream(
    StorageEntry file, {
    List<StorageEntry> subtitles = const [],
  }) async {
    final http = _http ??= globalProxy.httpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    // A fresh look-up gives the current signature and size.
    final info = await _unlocked(
      parentStoragePath(file.path),
      (password) =>
          _call('api/fs/get', {'path': file.path, 'password': password}),
    );
    if (info['is_dir'] == true) {
      throw const StorageException(EmbyErrorKind.invalidInput, '这是一个文件夹。');
    }
    final media = HttpStreamSource(
      http,
      downloadUrl(file.path, embyString(info['sign']) ?? file.sign),
      length: embyInt(info['size']) ?? file.size,
    );
    // Listed signatures are fresh; files listed without one need none.
    final sources = [
      for (final subtitle in subtitles)
        (
          source: HttpStreamSource(
            http,
            downloadUrl(subtitle.path, subtitle.sign),
            length: subtitle.size,
          ),
          name: subtitle.name,
        ),
    ];
    return publish(media, file.name, subtitles: sources);
  }

  @override
  Future<void> close() async {
    // A sign-in still running must not keep a token for edited values.
    _closed = true;
    await super.close();
    _http?.close(force: true);
    _http = null;
    _dio.close(force: true);
  }

  /// Runs [request] with the access password for [folder]: the saved one
  /// that covers it, else none. When AList refuses, a saved password for
  /// this very folder is forgotten and [prompts] is asked until AList
  /// accepts an answer, which is then saved, or the user cancels.
  Future<T> _unlocked<T>(
    String folder,
    Future<T> Function(String password) request,
  ) async {
    final passwords = _folderPasswords ??= await _readFolderPasswords();
    final saved = folderPasswordFor(passwords, folder);
    var password = saved?.password ?? '';
    var typed = false;
    while (true) {
      try {
        final result = await request(password);
        if (typed) {
          passwords[folder] = password;
          await _keep(() => _folderStore.save(folder, password));
        }
        return result;
      } on _PasswordRefused {
        final stale = !typed && saved?.folder == folder;
        if (stale) {
          passwords.remove(folder);
          await _keep(() => _folderStore.forget(folder));
        }
        final answer = await prompts?.folderPassword(
          folder,
          wrong: typed || stale,
        );
        if (answer == null) {
          throw StorageFolderLocked(
            folder,
            folder == '/'
                ? 'AList 的根目录设置了访问密码，或这个账号无权访问。'
                : '这个文件夹设置了访问密码，或这个账号无权访问。',
          );
        }
        password = answer;
        typed = true;
      }
    }
  }

  Future<Map<String, String>> _readFolderPasswords() async {
    try {
      return {...await _folderStore.read()};
    } catch (_) {
      // Unreadable secure storage only means asking again.
      return {};
    }
  }

  /// Saving or forgetting a folder password or token must not fail the
  /// request that AList already answered; at worst it is asked for again.
  static Future<void> _keep(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {}
  }

  /// Calls an API that needs the user's token and returns its `data`.
  Future<Map<String, dynamic>> _call(
    String api,
    Map<String, Object?> body,
  ) async {
    if (!guest) await _signedIn();
    final sent = _token;
    var reply = await _post(api, body, token: sent);
    if (_code(reply) == 401 && !guest) {
      // The token expired or was revoked. Calls that sent the same one share
      // the next sign-in.
      if (_token == sent) {
        _token = null;
        await _keep(_tokens.forget);
      }
      await _signedIn();
      reply = await _post(api, body, token: _token);
    }
    final code = _code(reply);
    if (code == 200) return embyObject(reply['data']);
    throw _failure(code, reply['message']);
  }

  /// Makes sure there is a token: the one kept from an earlier client of the
  /// connection, else a new sign-in.
  Future<void> _signedIn() async {
    await (_restoring ??= _restore());
    if (_token == null) await _signIn();
  }

  Future<void> _restore() async {
    try {
      _token ??= await _tokens.read();
    } catch (_) {
      // Unreadable secure storage only means signing in again.
    }
  }

  Future<String> _signIn() => _signingIn ??= () async {
    try {
      var wrong = false;
      while (true) {
        final otp = _needsOtp ? await _askOtp(wrong: wrong) : '';
        final reply = await _post('api/auth/login', {
          'username': connection.username,
          'password': _password,
          'otp_code': otp,
        });
        final code = _code(reply);
        if (code == 402) {
          // The code is missing or wrong; AList says the same for both.
          wrong = _needsOtp;
          _needsOtp = true;
          continue;
        }
        if (code != 200) {
          throw switch (code) {
            400 || 401 || 403 => const StorageException(
              EmbyErrorKind.unauthorized,
              'AList 用户名或密码错误。',
            ),
            429 => const StorageException(
              EmbyErrorKind.unauthorized,
              'AList 登录失败次数太多，请过几分钟再试。',
              statusCode: 429,
            ),
            _ => _failure(code, reply['message']),
          };
        }
        final token = embyString(embyObject(reply['data'])['token']);
        if (token == null) {
          throw const StorageException(
            EmbyErrorKind.invalidResponse,
            'AList 没有返回登录令牌。',
          );
        }
        _token = token;
        if (!_closed) await _keep(() => _tokens.save(token));
        return token;
      }
    } finally {
      _signingIn = null;
    }
  }();

  Future<String> _askOtp({required bool wrong}) async {
    final code = (await prompts?.otpCode(wrong: wrong))?.trim();
    if (code == null || code.isEmpty) {
      throw const StorageException(
        EmbyErrorKind.unauthorized,
        '这个 AList 账号开启了两步验证，需要输入验证码才能登录。',
      );
    }
    return code;
  }

  Future<Map<String, dynamic>> _post(
    String api,
    Map<String, Object?> body, {
    String? token,
  }) async {
    final Response<Object?> response;
    try {
      response = await _dio.postUri<Object?>(
        _endpoint(api),
        data: body,
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.json,
          headers: {HttpHeaders.authorizationHeader: ?token},
        ),
      );
    } catch (error) {
      throw storageNetworkFailure(error, connection.host);
    }
    final redirect = storageRedirectFailure(
      response.statusCode ?? 0,
      response.headers.value(HttpHeaders.locationHeader),
      _endpoint(api),
    );
    if (redirect != null) throw redirect;
    final data = response.data;
    if (data is Map && data['code'] != null) {
      return Map<String, dynamic>.from(data);
    }
    final status = response.statusCode ?? 0;
    if (status >= 400) throw httpStorageFailure(status);
    throw const StorageException(
      EmbyErrorKind.invalidResponse,
      '这个地址不是 AList 服务，请检查端口和路径。',
    );
  }

  static int _code(Map<String, dynamic> reply) => embyInt(reply['code']) ?? 0;

  StorageException _failure(int code, Object? message) {
    final detail = embyString(message);
    return switch (code) {
      401 => StorageException(
        EmbyErrorKind.unauthorized,
        guest ? 'AList 不允许游客访问，请填写用户名和密码。' : 'AList 登录已失效，请重试。',
        statusCode: 401,
      ),
      403 when detail != null && detail.toLowerCase().contains('password') =>
        const _PasswordRefused(),
      403 => const StorageException(
        EmbyErrorKind.forbidden,
        '没有权限访问这个位置。',
        statusCode: 403,
      ),
      404 => const StorageException(
        EmbyErrorKind.notFound,
        '找不到这个文件或文件夹。',
        statusCode: 404,
      ),
      _ =>
        detail != null &&
                (detail.contains('not found') || detail.contains('not exist'))
            ? const StorageException(EmbyErrorKind.notFound, '找不到这个文件或文件夹。')
            : StorageException(
                EmbyErrorKind.server,
                'AList 返回错误（$code）。',
                statusCode: code,
              ),
    };
  }
}

/// AList refused a folder: its access password is missing or wrong, or the
/// account may not see it.
class _PasswordRefused extends StorageException {
  const _PasswordRefused()
    : super(EmbyErrorKind.forbidden, '这个文件夹设置了访问密码。', statusCode: 403);
}
