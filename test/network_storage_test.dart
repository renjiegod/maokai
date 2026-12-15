import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maokai/diagnostics.dart';
import 'package:maokai/emby/emby.dart';
import 'package:maokai/playback/direct_media.dart';
import 'package:maokai/storage/network_storage.dart';
import 'package:maokai/storage/storage_client.dart';
import 'package:maokai/storage/storage_models.dart';
import 'package:maokai/storage/storage_playback.dart';
import 'package:maokai/storage/storage_repository.dart';
import 'package:maokai/storage/stream_server.dart';
import 'package:maokai/ui/app_controller.dart';
import 'package:maokai/ui/client_preferences.dart';
import 'package:maokai/ui/library_views.dart';
import 'package:maokai/ui/network_storage_view.dart';
import 'package:maokai/ui/network_storage_browser.dart';
import 'package:maokai/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

final _account = EmbyAccount(
  serverId: 'home',
  userId: 'user',
  serverName: '家庭影院',
  userName: 'viewer',
  token: 'token',
  deviceId: 'device',
  route: EmbyRoute(baseUri: Uri.parse('https://emby.example/emby/')),
);

const _alist = StorageConnection(
  id: 'alist',
  name: '家里的 AList',
  protocol: StorageProtocol.alist,
  host: 'alist.local',
  port: 5244,
  username: 'viewer',
);

const _nas = StorageConnection(
  id: 'nas',
  name: '客厅 NAS',
  protocol: StorageProtocol.webdav,
  host: '192.168.1.10',
  port: 5005,
  path: '/dav',
  username: 'viewer',
);

StorageEntry _file(String path, {int size = 1024}) => StorageEntry(
  name: path.split('/').last,
  path: path,
  isDirectory: false,
  size: size,
);

StorageEntry _folder(String path) =>
    StorageEntry(name: path.split('/').last, path: path, isDirectory: true);

class _FakeClient implements StorageClient {
  _FakeClient(this.tree);

  final Map<String, List<StorageEntry>> tree;
  final listed = <String>[];
  final streamed = <({StorageEntry file, List<StorageEntry> subtitles})>[];
  Object? failure;
  var released = 0;
  var closed = false;

  @override
  Future<List<StorageEntry>> list(String path) async {
    listed.add(path);
    if (failure case final Object error) throw error;
    return tree[path] ?? const [];
  }

  @override
  Future<PublishedStream> stream(
    StorageEntry file, {
    List<StorageEntry> subtitles = const [],
  }) async {
    streamed.add((file: file, subtitles: subtitles));
    final url = Uri.parse('http://127.0.0.1:9/token/1/media.mkv');
    return PublishedStream(url, [
      for (var i = 0; i < subtitles.length; i++)
        Uri.parse('$url/$i/subtitle.srt'),
    ]);
  }

  @override
  Future<void> releaseStreams() async => released++;

  @override
  Future<void> close() async => closed = true;
}

/// A client that keeps the prompts the page passes in.
class _PromptedClient extends _FakeClient {
  _PromptedClient(super.tree);

  StoragePrompts? prompts;
}

/// A client whose account wants the two-step code `123456`.
class _OtpClient extends _PromptedClient {
  _OtpClient(super.tree);

  @override
  Future<List<StorageEntry>> list(String path) async {
    var wrong = false;
    while (true) {
      final code = await prompts?.otpCode(wrong: wrong);
      if (code == null) {
        throw const StorageException(
          EmbyErrorKind.unauthorized,
          '这个 AList 账号开启了两步验证，需要输入验证码才能登录。',
        );
      }
      if (code == '123456') return super.list(path);
      wrong = true;
    }
  }
}

/// A client whose `/加密` folder opens with [password], asked for through the
/// prompts the page passes in.
class _LockedClient extends _PromptedClient {
  _LockedClient(super.tree, this.password);

  final String password;
  bool unlocked = false;

  @override
  Future<List<StorageEntry>> list(String path) async {
    if (path.startsWith('/加密') && !unlocked) {
      var wrong = false;
      while (!unlocked) {
        final answer = await prompts?.folderPassword('/加密', wrong: wrong);
        if (answer == null) {
          throw const StorageFolderLocked('/加密', '这个文件夹设置了访问密码，或这个账号无权访问。');
        }
        unlocked = answer == password;
        wrong = true;
      }
    }
    return super.list(path);
  }
}

/// A client that signs in with [password] on its first listing and keeps
/// the token `token-<password>` in [tokens].
class _TokenClient extends _FakeClient {
  _TokenClient(super.tree, this.password, this.tokens);

  final String? password;
  final StorageTokenStore? tokens;

  @override
  Future<List<StorageEntry>> list(String path) async {
    if (await tokens?.read() == null) await tokens?.save('token-$password');
    return super.list(path);
  }
}

/// A share whose root needs a password nobody gives./// A share whose root needs a password nobody gives.
class _RootLockedClient extends _FakeClient {
  _RootLockedClient() : super(const {});

  @override
  Future<List<StorageEntry>> list(String path) async =>
      throw const StorageFolderLocked('/', 'AList 的根目录设置了访问密码，或这个账号无权访问。');
}

/// A share that never answers.
class _HangingClient extends _FakeClient {
  _HangingClient(super.tree);

  @override
  Future<List<StorageEntry>> list(String path) => Completer<Never>().future;
}

/// Answers prompts after [delay]: no folder passwords, [code] for codes.
class _Answers implements StoragePrompts {
  _Answers({this.code, this.delay = Duration.zero});

  final String? code;
  final Duration delay;

  @override
  Future<String?> folderPassword(String folder, {required bool wrong}) async =>
      null;

  @override
  Future<String?> otpCode({required bool wrong}) async {
    await Future<void>.delayed(delay);
    return code;
  }
}

class _Store extends Fake implements EmbyStore {
  final points = <String, int>{};

  @override
  Future<int?> resumePoint(EmbyAccount account, String itemId) async =>
      points[itemId];

  @override
  Future<List<EmbyRoute>> routes(EmbyAccount account) async => const [];

  @override
  Future<void> close() async {}
}

class _Api extends EmbyApi {
  _Api() : super(diagnostics: DiagnosticLog());

  Object? viewsError;

  @override
  Future<List<EmbyItem>> views(
    EmbyAccount account, {
    CancelToken? cancelToken,
  }) async {
    if (viewsError case final Object error) throw error;
    return const [EmbyItem(id: 'movies', name: '电影', type: 'CollectionFolder')];
  }
}

({
  NetworkStorage storage,
  MemoryPreferenceStore preferences,
  MemorySecretStore secrets,
})
_storage(StorageClient client) {
  final preferences = MemoryPreferenceStore();
  final secrets = MemorySecretStore();
  return (
    storage: NetworkStorage(
      repository: StorageRepository(preferences: preferences, secrets: secrets),
      clients: (_, _, options) {
        if (client is _PromptedClient) client.prompts = options.prompts;
        return client;
      },
      smbSupported: false,
    ),
    preferences: preferences,
    secrets: secrets,
  );
}

AppController _controller([_Store? store]) => AppController(
  _Api(),
  store ?? _Store(),
  preferences: ClientPreferences(MemoryPreferenceStore()),
)..loading = false;

void _phone(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1000, 1400);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _app(Widget home, {bool television = false}) => MaterialApp(
  theme: maokaiTheme(television: television),
  shortcuts: {
    ...WidgetsApp.defaultShortcuts,
    const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
  },
  home: home,
);

void main() {
  group('repository', () {
    test('keeps usernames and passwords out of the preferences', () async {
      final preferences = MemoryPreferenceStore();
      final secrets = MemorySecretStore();
      final repository = StorageRepository(
        preferences: preferences,
        secrets: secrets,
      );
      final connection = _nas.copyWith(username: 'private-viewer');
      await repository.save(connection, password: 'hunter2');
      final stored = preferences.values[StorageRepository.preferenceKey]!;
      expect(stored, isNot(contains('hunter2')));
      expect(stored, isNot(contains('private-viewer')));
      expect(jsonDecode(stored), [connection.toJson()]);
      expect(
        (await repository.connections()).single.username,
        'private-viewer',
      );
      expect(await repository.password('nas'), 'hunter2');

      await repository.save(_nas.copyWith(name: '书房 NAS'));
      expect(await repository.password('nas'), 'hunter2', reason: 'kept');
      expect((await repository.connections()).single.name, '书房 NAS');

      await repository.save(_nas, password: '');
      expect(await repository.password('nas'), isNull);

      await repository.save(_nas, password: 'again');
      await repository.delete('nas');
      expect(await repository.connections(), isEmpty);
      expect(secrets.values, isEmpty);
    });

    test(
      'moves legacy usernames to secure storage without losing passwords',
      () async {
        final preferences = MemoryPreferenceStore()
          ..values[StorageRepository.preferenceKey] = jsonEncode([
            {..._nas.toJson(), 'username': 'legacy-viewer'},
          ]);
        final secrets = MemorySecretStore()
          ..values[StorageRepository.passwordKey(_nas.id)] = 'legacy-password';
        final repository = StorageRepository(
          preferences: preferences,
          secrets: secrets,
        );

        await repository.setPinned(_nas.id, true);
        final connection = (await repository.connections()).single;
        expect(
          connection,
          isA<StorageConnection>()
              .having((value) => value.username, 'username', 'legacy-viewer')
              .having((value) => value.pinned, 'pinned', true),
        );
        expect(await repository.password(_nas.id), 'legacy-password');
        expect(
          preferences.values[StorageRepository.preferenceKey],
          isNot(contains('legacy-viewer')),
        );
        expect(
          secrets.values.containsKey(StorageRepository.passwordKey(_nas.id)),
          isFalse,
        );
      },
    );

    test('keeps folder passwords per connection in secure storage', () async {
      final preferences = MemoryPreferenceStore();
      final secrets = MemorySecretStore();
      final repository = StorageRepository(
        preferences: preferences,
        secrets: secrets,
      );
      await repository.save(_alist, password: 'pw');
      final folders = repository.folderPasswords(_alist.id);
      await folders.save('/电影/', 'movie-pw');
      await folders.save('动画', 'anime-pw');
      expect(await folders.read(), {'/电影': 'movie-pw', '/动画': 'anime-pw'});
      expect(preferences.values.values.join(), isNot(contains('movie-pw')));
      expect(await repository.folderPasswords('other').read(), isEmpty);
      await folders.forget('/动画');
      expect(await folders.read(), {'/电影': 'movie-pw'});

      await repository.save(_alist.copyWith(name: '书房'));
      expect(await folders.read(), hasLength(1), reason: 'same server');
      await repository.save(_alist.copyWith(host: 'elsewhere.local'));
      expect(
        await folders.read(),
        isEmpty,
        reason: 'another address must not receive them',
      );

      await folders.save('/电影', 'movie-pw');
      await repository.forgetFolderPasswords(_alist.id);
      expect(await folders.read(), isEmpty);
      expect(await repository.password(_alist.id), 'pw');

      await folders.save('/电影', 'movie-pw');
      await repository.delete(_alist.id);
      expect(secrets.values, isEmpty);
    });

    test(
      'keeps a sign-in token per connection until its account changes',
      () async {
        final preferences = MemoryPreferenceStore();
        final secrets = MemorySecretStore();
        final repository = StorageRepository(
          preferences: preferences,
          secrets: secrets,
        );
        final tokens = repository.tokens(_alist.id);
        await tokens.save('ghost');
        expect(await tokens.read(), isNull, reason: 'not saved yet');

        await repository.save(_alist, password: 'pw');
        await tokens.save('token-1');
        expect(await tokens.read(), 'token-1');
        expect(await repository.tokens('other').read(), isNull);
        expect(preferences.values.values.join(), isNot(contains('token-1')));

        await repository.save(_alist.copyWith(name: '书房', pinned: true));
        await repository.save(_alist, password: 'pw');
        expect(await tokens.read(), 'token-1', reason: 'same account');

        for (final (connection, password) in [
          (_alist, 'new-pw'),
          (_alist.copyWith(username: 'someone'), null),
          (_alist.copyWith(host: 'elsewhere.local'), null),
          (_alist.copyWith(port: 5245), null),
          (_alist.copyWith(https: true), null),
          (_alist.copyWith(path: '/alist'), null),
          (_alist.copyWith(anonymous: true), null),
        ]) {
          await repository.save(_alist, password: 'pw');
          await tokens.save('token-1');
          await repository.save(connection, password: password);
          expect(
            await tokens.read(),
            isNull,
            reason: '${connection.summary} ${connection.username} $password',
          );
        }

        await repository.save(_alist, password: 'pw');
        await tokens.save('token-2');
        expect(await tokens.read(), 'token-2');
        await tokens.forget();
        expect(await tokens.read(), isNull);

        await tokens.save('token-3');
        await repository.delete(_alist.id);
        expect(secrets.values, isEmpty);
        await tokens.save('late');
        expect(
          secrets.values,
          isEmpty,
          reason: 'a deleted connection keeps none',
        );
      },
    );

    test('every open of a connection shares its token store', () async {
      final options = <StorageClientOptions>[];
      final storage = NetworkStorage(
        repository: StorageRepository(
          preferences: MemoryPreferenceStore(),
          secrets: MemorySecretStore(),
        ),
        clients: (_, _, option) {
          options.add(option);
          return _FakeClient(const {});
        },
        smbSupported: false,
      );
      await storage.repository.save(_alist, password: 'pw');
      await storage.open(_alist);
      await options.single.tokens!.save('token-1');
      await storage.open(_alist);
      expect(await options.last.tokens!.read(), 'token-1');

      final tested = MemoryTokenStore();
      storage.connect(_alist, 'pw', tokens: tested);
      expect(options.last.tokens, same(tested));
    });

    test('pins and orders connections', () async {
      final repository = StorageRepository(
        preferences: MemoryPreferenceStore(),
        secrets: MemorySecretStore(),
      );
      for (final id in ['a', 'b', 'c']) {
        await repository.save(_nas.copyWith(id: id, name: id));
      }
      Future<List<String>> order() async => [
        for (final connection in await repository.connections()) connection.id,
      ];
      await repository.setPinned('c', true);
      expect(await order(), ['c', 'a', 'b']);
      await repository.move('b', -1);
      expect(await order(), ['c', 'b', 'a']);
      await repository.move('b', -1);
      expect(await order(), ['c', 'b', 'a'], reason: 'pinned stay on top');
      await repository.move('c', 1);
      expect(await order(), ['c', 'b', 'a']);
      await repository.setPinned('c', false);
      await repository.move('a', -2);
      expect(await order(), ['a', 'c', 'b']);
    });

    test('ignores damaged preferences', () async {
      final preferences = MemoryPreferenceStore()
        ..values[StorageRepository.preferenceKey] = '{not json';
      final repository = StorageRepository(
        preferences: preferences,
        secrets: MemorySecretStore(),
      );
      expect(await repository.connections(), isEmpty);
    });
  });

  group('connection test', () {
    test('reports a locked root as a working connection', () async {
      final root = _RootLockedClient();
      expect(
        await testStorageConnection(_storage(root).storage, _alist, 'pw'),
        '连接成功。根目录设置了访问密码，打开时输入。',
      );
    });

    test('time spent typing a code does not count towards the limit', () async {
      final setup = _storage(
        _OtpClient({
          '/': [_folder('/影视')],
        }),
      );
      final result = await testStorageConnection(
        setup.storage,
        _alist,
        'pw',
        prompts: _Answers(
          code: '123456',
          delay: const Duration(milliseconds: 600),
        ),
        limit: const Duration(milliseconds: 300),
      );
      expect(result, '连接成功。根目录有 1 个文件夹、0 个视频。');

      final hanging = _storage(_HangingClient({}));
      await expectLater(
        testStorageConnection(
          hanging.storage,
          _alist,
          'pw',
          limit: const Duration(milliseconds: 300),
        ),
        throwsA(
          isA<StorageException>().having(
            (error) => error.kind,
            'kind',
            EmbyErrorKind.timeout,
          ),
        ),
      );
    });
  });

  group('playback', () {
    final entries = [
      _folder('/剧集/花絮'),
      _file('/剧集/第1集.mkv'),
      _file('/剧集/第1集.chs.srt'),
      _file('/剧集/第1集.eng.ass'),
      _file('/剧集/第2集.mkv'),
      _file('/剧集/第2集.srt'),
      _file('/剧集/第10集.mkv'),
      _file('/剧集/封面.jpg'),
    ];

    test('ids stay the same for the same file', () {
      final id = storageItemId(_nas, '/剧集/第1集.mkv');
      expect(id, storageItemId(_nas, '剧集//第1集.mkv/'));
      expect(id, startsWith('net:nas:'));
      expect(id, isNot(contains('剧集')));
      expect(id, isNot(storageItemId(_nas, '/剧集/第2集.mkv')));
      expect(
        id,
        isNot(storageItemId(_nas.copyWith(id: 'other'), '/剧集/第1集.mkv')),
      );
    });

    test('matches same-name subtitles with their languages', () {
      final subtitles = sideSubtitles(entries[1], entries);
      expect(subtitles.map((subtitle) => subtitle.entry.name), [
        '第1集.chs.srt',
        '第1集.eng.ass',
      ]);
      expect(subtitles.map((subtitle) => subtitle.label), ['简体中文', 'English']);
      expect(subtitles.map((subtitle) => subtitle.language), ['zh', 'en']);
      final plain = sideSubtitles(entries[4], entries).single;
      expect(plain.label, 'SRT');
      expect(sideSubtitles(entries[6], entries), isEmpty);

      final single = [_file('/m/movie.mkv'), _file('/m/字幕.简体&英文.ass')];
      final any = sideSubtitles(single.first, single).single;
      expect(any.label, '简体中文 / English');
      expect(any.language, 'zh');
    });

    test('a folder plays as a queue without asking Emby', () async {
      final client = _FakeClient(const {});
      final playback = StorageDirectPlayback(
        connection: _nas,
        client: client,
        entries: entries,
      );
      final first = storageItemId(_nas, '/剧集/第1集.mkv');
      final queue = playback.queue({first: 600000000});
      expect(queue.map((item) => item.name), [
        '第1集.mkv',
        '第2集.mkv',
        '第10集.mkv',
      ]);
      expect(queue.first.userData.positionTicks, 600000000);
      expect(queue.first.type, 'Video');

      final media = (await playback.mediaFor(queue.first))!;
      expect(media.url.toString(), 'http://127.0.0.1:9/token/1/media.mkv');
      expect(media.headers, isEmpty);
      expect(media.label, '客厅 NAS');
      expect(media.subtitles.map((subtitle) => subtitle.label), [
        '简体中文',
        'English',
      ]);
      expect(media.subtitles.map((subtitle) => subtitle.mimeType), [
        'application/x-subrip',
        'text/x-ssa',
      ]);
      expect(
        media.subtitles.first.url.path,
        startsWith(media.url.path),
        reason: 'players trust subtitles under the video path',
      );
      expect(client.streamed.single.file.path, '/剧集/第1集.mkv');

      await expectLater(
        playback.mediaFor(
          const EmbyItem(id: 'net:nas:unknown', name: 'x', type: 'Video'),
        ),
        throwsA(isA<StorageException>()),
      );
      await playback.close();
      expect(client.released, 1);
    });
  });

  group('pages', () {
    testWidgets('adding a connection validates the form and saves it', (
      tester,
    ) async {
      _phone(tester);
      final client = _FakeClient(const {});
      final setup = _storage(client);
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('还没有网络存储'), findsOneWidget);
      expect(find.textContaining('电脑版暂不支持 SMB'), findsOneWidget);

      await tester.tap(find.text('添加网络存储').last);
      await tester.pumpAndSettle();
      expect(find.text('SMB'), findsNothing);
      await tester.tap(find.text('FTP'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('请输入地址'), findsOneWidget);
      expect(find.textContaining('请输入用户名'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, '地址'),
        'ftp://media.local:2121/share',
      );
      await tester.enterText(find.widgetWithText(TextField, '名称'), '书房');
      await tester.enterText(find.widgetWithText(TextField, '用户名'), 'viewer');
      await tester.enterText(find.widgetWithText(TextField, '密码'), 's3cret');
      await tester.tap(find.text('测试连接'));
      await tester.pumpAndSettle();
      expect(find.textContaining('连接成功'), findsOneWidget);
      expect(client.listed, ['/']);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('书房'), findsOneWidget);
      expect(find.text('FTP · media.local:2121/share'), findsOneWidget);
      final saved = (await setup.storage.repository.connections()).single;
      expect(saved.protocol, StorageProtocol.ftp);
      expect(saved.port, 2121);
      expect(saved.path, '/share');
      expect(await setup.storage.repository.password(saved.id), 's3cret');
      expect(setup.preferences.values.values.join(), isNot(contains('s3cret')));
    });

    testWidgets('leaving an edited connection asks whether to keep the draft', (
      tester,
    ) async {
      _phone(tester);
      final setup = _storage(_FakeClient(const {}));
      final repository = setup.storage.repository;
      await repository.save(_nas, password: 'pw');
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> edit() async {
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
      }

      final name = find.widgetWithText(TextField, '名称');
      final confirm = find.text('放弃未保存的修改？');
      await edit();
      await tester.enterText(name, '草稿');
      await tester.pump();
      await tester.enterText(name, _nas.name);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(confirm, findsNothing);
      expect(name, findsNothing);

      await edit();
      await tester.enterText(name, '草稿');
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(confirm, findsOneWidget);
      await tester.tap(find.text('继续编辑'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(name).controller?.text, '草稿');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(confirm, findsOneWidget);
      await tester.tap(find.text('放弃修改'));
      await tester.pumpAndSettle();
      expect(confirm, findsNothing);
      expect(name, findsNothing);
      expect((await repository.connections()).single.name, _nas.name);
      expect(await repository.password(_nas.id), 'pw');
    });

    testWidgets('the TV remote edits a field and confirms before discarding', (
      tester,
    ) async {
      _phone(tester);
      final setup = _storage(_FakeClient(const {}));
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: true,
          ),
          television: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加网络存储').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('地址').first);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      bool focused(String label) =>
          Focus.of(tester.element(find.text(label))).hasPrimaryFocus;
      // With the keyboard hidden, down reaches 取消 and up the field again.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(focused('取消'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(focused('完成'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );

      await tester.enterText(find.byType(EditableText), 'draft.local');
      for (final key in [
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.select,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
      expect(find.text('draft.local'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(focused('继续编辑'), isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('draft.local'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(focused('放弃修改'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('还没有网络存储'), findsOneWidget);
      expect(await setup.storage.repository.connections(), isEmpty);
    });

    testWidgets('a connection can be deleted after confirming', (tester) async {
      _phone(tester);
      final setup = _storage(_FakeClient(const {}));
      await setup.storage.repository.save(_nas, password: 'pw');
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('WebDAV · 192.168.1.10:5005/dav'), findsOneWidget);
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.textContaining('保存的密码也会一并删除'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pumpAndSettle();
      expect(find.text('还没有网络存储'), findsOneWidget);
      expect(setup.secrets.values, isEmpty);
    });

    testWidgets('browsing shows folders first and plays a folder of videos', (
      tester,
    ) async {
      _phone(tester);
      final client = _FakeClient({
        '/': [_file('/readme.txt'), _folder('/剧集'), _folder('/.cache')],
        '/剧集': [
          _file('/剧集/第10集.mkv', size: 1536 * 1024 * 1024),
          _file('/剧集/第2集.mkv'),
          _file('/剧集/第2集.srt'),
          _folder('/剧集/花絮'),
        ],
      });
      final setup = _storage(client);
      final store = _Store()
        ..points[storageItemId(_nas, '/剧集/第10集.mkv')] = 900000000;
      final controller = _controller(store);
      addTearDown(controller.dispose);
      final plays = <({EmbyItem item, List<EmbyItem> queue})>[];
      DirectMedia? played;
      await setup.storage.repository.save(_nas);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: false,
            play: (context, item, queue, playback) async {
              plays.add((item: item, queue: queue));
              played = await playback.mediaFor(item);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('客厅 NAS'));
      await tester.pumpAndSettle();

      expect(find.text('剧集'), findsOneWidget);
      expect(find.text('readme.txt'), findsNothing);
      expect(find.text('.cache'), findsNothing);
      await tester.tap(find.byTooltip('显示所有文件'));
      await tester.pumpAndSettle();
      expect(find.text('readme.txt'), findsOneWidget);
      expect(find.text('.cache'), findsOneWidget);
      await tester.tap(find.byTooltip('只显示视频'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('剧集'));
      await tester.pumpAndSettle();
      final names = tester
          .widgetList<Text>(find.byType(Text))
          .map((text) => text.data)
          .whereType<String>()
          .where((name) => name.endsWith('.mkv') || name == '花絮')
          .toList();
      expect(names, ['花絮', '第2集.mkv', '第10集.mkv']);
      expect(find.text('第2集.srt'), findsNothing);
      expect(find.textContaining('1.5 GB'), findsOneWidget);

      await tester.tap(find.text('第10集.mkv'));
      await tester.pumpAndSettle();
      expect(plays.single.item.name, '第10集.mkv');
      expect(plays.single.item.userData.positionTicks, 900000000);
      expect(plays.single.queue.map((item) => item.name), [
        '第2集.mkv',
        '第10集.mkv',
      ]);
      expect(played!.subtitles, isEmpty);
      expect(client.released, 1, reason: 'streams stop when the player closes');

      // Back goes up a folder before it leaves the share.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('剧集'), findsWidgets);
      expect(find.text('第2集.mkv'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('客厅 NAS'), findsOneWidget);
      expect(client.closed, isTrue);
    });

    testWidgets('history reopens the exact file from a fresh folder listing', (
      tester,
    ) async {
      _phone(tester);
      final video = _file('/剧集/第2集.mkv');
      final client = _FakeClient({
        '/剧集': [_file('/剧集/第1集.mkv'), video],
      });
      final setup = _storage(client);
      final controller = _controller();
      addTearDown(controller.dispose);
      await setup.storage.repository.save(_nas);
      final played = <String>[];
      await tester.pumpWidget(
        _app(
          StorageBrowserPage(
            storage: setup.storage,
            connection: _nas,
            account: _account,
            controller: controller,
            television: false,
            initialVideo: storageVideoItem(_nas, video),
            play: (_, item, queue, playback) async {
              played.add(item.name);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(client.listed, ['/剧集']);
      expect(played, ['第2集.mkv']);
    });

    testWidgets('a failed listing explains itself and retries', (tester) async {
      _phone(tester);
      final client =
          _FakeClient({
              '/': [_file('/a.mp4')],
            })
            ..failure = const StorageException(
              EmbyErrorKind.unauthorized,
              '用户名或密码错误。',
            );
      final setup = _storage(client);
      await setup.storage.repository.save(_nas);
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('客厅 NAS'));
      await tester.pumpAndSettle();
      expect(find.text('用户名或密码错误。'), findsOneWidget);
      client.failure = null;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('a.mp4'), findsOneWidget);
    });

    testWidgets('the remote can browse into a folder and back', (tester) async {
      _phone(tester);
      final client = _FakeClient({
        '/': [_folder('/动画'), _folder('/电影'), _file('/预告.mp4')],
        '/电影': [_file('/电影/星际穿越.mkv')],
      });
      final setup = _storage(client);
      await setup.storage.repository.save(_nas);
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: true,
          ),
          television: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('动画'), findsOneWidget);
      expect(_focusedLabel(tester), '动画');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(_focusedLabel(tester), '电影');
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('星际穿越.mkv'), findsOneWidget);
      expect(_focusedLabel(tester), '星际穿越.mkv');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        _focusedLabel(tester),
        '电影',
        reason: 'focus returns to the folder',
      );
    });

    testWidgets('a locked folder asks for its password until it opens', (
      tester,
    ) async {
      _phone(tester);
      final client = _LockedClient({
        '/': [_folder('/加密')],
        '/加密': [_file('/加密/第1集.mkv')],
      }, 'open-sesame');
      final setup = _storage(client);
      await setup.storage.repository.save(_alist);
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('家里的 AList'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加密'));
      // The folder keeps loading behind the dialog, so the page never settles.
      await _pumpDialog(tester);

      expect(find.text('访问密码'), findsOneWidget);
      expect(find.text('“加密”设置了访问密码。'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, '密码'), 'typo');
      await tester.pump();
      await tester.tap(find.text('确定'));
      await _pumpDialog(tester);
      expect(find.text('密码不正确，请重新输入'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, '密码'),
        'open-sesame',
      );
      await tester.pump();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('访问密码'), findsNothing);
      expect(find.text('第1集.mkv'), findsOneWidget);
    });

    testWidgets(
      'on TV Back closes the password dialog first and the remote reaches '
      'its buttons',
      (tester) async {
        _phone(tester);
        final client = _LockedClient({
          '/': [_folder('/加密')],
          '/加密': [_file('/加密/第1集.mkv')],
        }, 'open-sesame');
        final setup = _storage(client);
        await setup.storage.repository.save(_alist);
        final controller = _controller();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _app(
            NetworkStoragePage(
              storage: setup.storage,
              controller: controller,
              account: _account,
              television: true,
            ),
            television: true,
          ),
        );
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(_focusedLabel(tester), '加密');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await _pumpDialog(tester);
        expect(find.text('访问密码'), findsOneWidget);
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<TextField>(),
          isNotNull,
          reason: 'the password field takes the focus',
        );

        // Back closes the dialog, then leaves the folder.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('访问密码'), findsNothing);
        expect(find.text('这个文件夹设置了访问密码，或这个账号无权访问。'), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(_focusedLabel(tester), '加密');

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await _pumpDialog(tester);
        await tester.enterText(
          find.widgetWithText(TextField, '密码'),
          'open-sesame',
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await _pumpDialog(tester);
        expect(_focusedButton(), anyOf('取消', '确定'));
        if (_focusedButton() == '取消') {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await _pumpDialog(tester);
        }
        expect(_focusedButton(), '确定');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.text('第1集.mkv'), findsOneWidget);
        expect(_focusedLabel(tester), '第1集.mkv');
      },
    );

    testWidgets('testing an AList connection asks for the two-step code', (
      tester,
    ) async {
      _phone(tester);
      final client = _OtpClient({
        '/': [_folder('/影视')],
      });
      final setup = _storage(client);
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加网络存储').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('AList'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, '地址'),
        'alist.local',
      );
      await tester.enterText(find.widgetWithText(TextField, '用户名'), 'viewer');
      await tester.enterText(find.widgetWithText(TextField, '密码'), 'pw');
      await tester.tap(find.text('测试连接'));
      await _pumpDialog(tester);

      expect(find.text('两步验证'), findsOneWidget);
      expect(find.text('验证码只用于这次登录，不会保存。'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, '验证码'), '12a3');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确定'))
            .onPressed,
        isNull,
        reason: 'six digits are needed',
      );
      await tester.enterText(find.widgetWithText(TextField, '验证码'), '000000');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '确定'));
      await _pumpDialog(tester);
      expect(find.text('验证码不正确或已过期，请重新输入'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, '验证码'), '123456');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('两步验证'), findsNothing);
      expect(find.text('连接成功。根目录有 1 个文件夹、0 个视频。'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(
        setup.secrets.values.values.join(),
        isNot(contains('123456')),
        reason: 'the code is never saved',
      );
    });

    testWidgets(
      'a connection saved with the values it was tested with keeps the '
      'test sign-in',
      (tester) async {
        _phone(tester);
        final repository = StorageRepository(
          preferences: MemoryPreferenceStore(),
          secrets: MemorySecretStore(),
        );
        final storage = NetworkStorage(
          repository: repository,
          clients: (_, password, options) => _TokenClient(
            {
              '/': [_folder('/影视')],
            },
            password,
            options.tokens,
          ),
          smbSupported: false,
        );
        final controller = _controller();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _app(
            NetworkStoragePage(
              storage: storage,
              controller: controller,
              account: _account,
              television: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('添加网络存储').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('AList'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, '地址'),
          'alist.local',
        );
        await tester.enterText(find.widgetWithText(TextField, '用户名'), 'viewer');
        await tester.enterText(find.widgetWithText(TextField, '密码'), 'pw');
        Future<void> test() async {
          await tester.tap(find.text('测试连接'));
          await tester.pumpAndSettle();
          expect(find.textContaining('连接成功'), findsOneWidget);
          await tester.tap(find.text('关闭'));
          await tester.pumpAndSettle();
        }

        await test();
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        final saved = (await repository.connections()).single;
        expect(await repository.tokens(saved.id).read(), 'token-pw');

        // A password changed after the test signs in again.
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        await tester.enterText(find.widgetWithText(TextField, '密码'), 'pw2');
        await test();
        await tester.enterText(find.widgetWithText(TextField, '密码'), 'pw3');
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(await repository.password(saved.id), 'pw3');
        expect(await repository.tokens(saved.id).read(), isNull);
      },
    );

    testWidgets('the edit page forgets saved folder passwords', (tester) async {
      _phone(tester);
      final setup = _storage(_FakeClient(const {}));
      await setup.storage.repository.save(_alist, password: 'pw');
      await setup.storage.repository
          .folderPasswords(_alist.id)
          .save('/加密', 'open-sesame');
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          NetworkStoragePage(
            storage: setup.storage,
            controller: controller,
            account: _account,
            television: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(find.text('已保存 1 个文件夹的访问密码'), findsOneWidget);
      await tester.tap(find.text('忘记文件夹密码'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '忘记'));
      await tester.pumpAndSettle();
      expect(find.text('已忘记文件夹密码'), findsOneWidget);
      expect(find.text('忘记文件夹密码'), findsNothing);
      expect(
        await setup.storage.repository.folderPasswords(_alist.id).read(),
        isEmpty,
      );
      expect(await setup.storage.repository.password(_alist.id), 'pw');
    });

    testWidgets('the media library keeps network storage when Emby fails', (
      tester,
    ) async {
      _phone(tester);
      final api = _Api()
        ..viewsError = const EmbyException(EmbyErrorKind.timeout, '响应超时');
      final setup = _storage(_FakeClient(const {}));
      final controller = _controller();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appControllerProvider.overrideWithValue(controller),
            networkStorageProvider.overrideWithValue(setup.storage),
          ],
          child: _app(
            Scaffold(
              body: LibrariesView(
                api: api,
                account: _account,
                television: false,
                onLibrary: (_) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('响应超时'), findsOneWidget);
      await tester.tap(find.text('网络存储'));
      await tester.pumpAndSettle();
      expect(find.text('还没有网络存储'), findsOneWidget);
    });
  });
}

String? _focusedLabel(WidgetTester tester) {
  final focus = FocusManager.instance.primaryFocus?.context;
  if (focus == null) return null;
  String? label;
  focus.visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is Semantics && widget.properties.label != null) {
      label = widget.properties.label;
      return false;
    }
    return true;
  });
  return label;
}

String? _focusedButton() {
  final focus = FocusManager.instance.primaryFocus?.context;
  String? label;
  focus?.visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is ButtonStyleButton) {
      final child = widget.child;
      label = child is Text ? child.data : null;
      return false;
    }
    return true;
  });
  return label;
}

/// Lets a dialog that opens over a loading page finish its transition; the
/// first frame of a new route is built offstage.
Future<void> _pumpDialog(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}
