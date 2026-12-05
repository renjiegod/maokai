import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../diagnostics.dart';
import '../emby/emby.dart';
import '../network/global_proxy.dart';
import '../playback/subtitle_cues.dart' show isTextSubtitleCodec;
import 'download_models.dart';
import 'download_repository.dart';
import 'keep_alive.dart';

/// Why a download stopped, in words for the user.
class DownloadFailure implements Exception {
  const DownloadFailure(this.message, {this.network = false});

  static const offline = DownloadFailure('网络连接中断，稍后自动重试。', network: true);
  static const forbidden = DownloadFailure('服务器不允许这个账号下载。');

  final String message;

  /// Lost connections pause the download, which is retried later.
  final bool network;

  @override
  String toString() => message;
}

/// Downloads original files from Emby for offline playback.
///
/// Files download as `media.<ext>.part` next to their poster and text
/// subtitles, continue with HTTP range requests after a pause or a lost
/// connection, and are renamed when complete. At most [concurrency] titles
/// download at once.
///
/// When the app starts again, downloads that were running, queued or waiting
/// for the network when it closed continue by themselves; downloads the user
/// paused stay paused. A lost connection pauses a download and retries it
/// after a growing delay, and again whenever the app returns to the
/// foreground.
///
/// Progress watched offline is kept until [syncProgress] sends it to Emby.
class DownloadManager extends ChangeNotifier {
  DownloadManager({
    required this.api,
    required this._repository,
    required this._accountFor,
    Future<Directory> Function()? directory,
    DownloadKeepAlive? keepAlive,
    HttpClient Function(EmbyRoute route)? httpClient,
    Duration Function(int attempt)? retryDelay,
    DateTime Function()? clock,
    this._observeLifecycle = true,
  }) : _directory = directory ?? defaultDirectory,
       _keepAlive =
           keepAlive ??
           (Platform.isAndroid ? AndroidDownloadKeepAlive() : null),
       _httpClient = httpClient ?? createDesktopHttpClient,
       _retryDelay = retryDelay ?? _growingDelay,
       _now = clock ?? DateTime.now;

  static const defaultConcurrency = 2;
  static const maxConcurrency = 3;
  static const _concurrencyKey = 'download_concurrency';

  /// A download that receives nothing for this long counts as disconnected.
  static const _stallTimeout = Duration(seconds: 60);
  static const _flushBytes = 512 * 1024;

  final EmbyApi api;
  final DownloadRepository _repository;
  final EmbyAccount? Function(String accountKey) _accountFor;
  final Future<Directory> Function() _directory;
  final DownloadKeepAlive? _keepAlive;
  final HttpClient Function(EmbyRoute route) _httpClient;
  final Duration Function(int attempt) _retryDelay;
  final DateTime Function() _now;
  final bool _observeLifecycle;

  final _tasks = <String, DownloadTask>{};
  final _pending = <String, PendingProgress>{};
  final _runs = <String, _Run>{};
  final _clients = <String, ({String? password, Dio dio})>{};
  Future<void>? _loading;
  Future<void>? _syncing;
  Directory? _root;
  AppLifecycleListener? _lifecycle;
  Timer? _retryTimer;
  Timer? _progressRetry;
  int _retryAttempt = 0;
  int _concurrency = defaultConcurrency;
  bool _loaded = false;
  bool _disposed = false;
  DateTime? _notified;
  (int, int) _kept = (0, 0);

  /// Why the saved downloads could not be read, if they could not.
  AppDiagnostic? loadError;

  /// App-specific storage: Android's external files folder when there is
  /// one, else the application support folder.
  static Future<Directory> defaultDirectory() async {
    Directory? base;
    if (Platform.isAndroid) {
      try {
        base = await getExternalStorageDirectory();
      } on Exception {
        base = null;
      }
    }
    base ??= await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'downloads'));
  }

  static Duration _growingDelay(int attempt) =>
      Duration(seconds: math.min(300, 15 << math.min(attempt, 5)));

  bool get loaded => _loaded;
  int get concurrency => _concurrency;

  /// Every download, in queue order.
  List<DownloadTask> get tasks =>
      _tasks.values.toList()
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  DownloadTask? task(String accountKey, String itemId) =>
      _tasks[downloadKey(accountKey, itemId)];

  /// The finished downloads of one account.
  List<DownloadTask> completed(String accountKey) => [
    for (final task in tasks)
      if (task.completed && task.accountKey == accountKey) task,
  ];

  /// Space the downloads take on disk, about.
  int get usedBytes =>
      _tasks.values.fold(0, (sum, task) => sum + task.storedBytes);

  PendingProgress? pendingProgress(String accountKey, String itemId) =>
      _pending[downloadKey(accountKey, itemId)];

  /// Reads the saved downloads once and continues unfinished ones.
  Future<void> load() => _loading ??= _load();

  /// Reads the saved downloads again after [loadError].
  Future<void> reload() {
    if (_loaded) return Future.value();
    _loading = null;
    return load();
  }

  Future<void> _load() async {
    try {
      final saved = await _repository.downloads();
      final progress = await _repository.pendingProgress();
      final concurrency = int.tryParse(
        await _repository.setting(_concurrencyKey) ?? '',
      );
      if (_disposed) return;
      for (final task in saved) {
        // Downloads interrupted by the app closing continue by themselves.
        if (task.state == DownloadState.downloading || task.waitingForNetwork) {
          task
            ..state = DownloadState.queued
            ..error = null;
        }
        _tasks[task.key] = task;
      }
      for (final entry in progress) {
        _pending[entry.key] = entry;
      }
      if (concurrency != null) {
        _concurrency = concurrency.clamp(1, maxConcurrency);
      }
      _loaded = true;
      loadError = null;
    } catch (error, stack) {
      loadError = recordFailure(
        error,
        stack,
        operation: '读取下载列表',
        message: '无法读取下载列表。',
      );
    }
    _changed(force: true);
    _schedule();
  }

  /// Loads the downloads and sends progress watched offline to Emby, now and
  /// whenever the app returns to the foreground or has pending progress.
  Future<void> start() async {
    if (_disposed) return;
    if (_observeLifecycle && _lifecycle == null) {
      _lifecycle = AppLifecycleListener(onResume: _resumed);
    }
    await load();
    await syncProgress();
  }

  void _resumed() {
    retryWaiting();
    unawaited(syncProgress());
  }

  /// Queues [item], or continues it when it is paused or failed.
  Future<DownloadTask> enqueue(
    EmbyAccount account,
    EmbyItem item, {
    String? mediaSourceId,
  }) async {
    final task = await _add(account, item, mediaSourceId: mediaSourceId);
    _changed(force: true);
    _schedule();
    return task;
  }

  /// Queues the titles of [items] that are not downloaded yet and returns
  /// how many were added.
  Future<int> enqueueAll(EmbyAccount account, Iterable<EmbyItem> items) async {
    await _ready();
    var added = 0;
    for (final item in items) {
      if (!item.isPlayable || item.isVirtual) continue;
      if (task(account.key, item.id) != null) continue;
      await _add(account, item);
      added++;
    }
    _changed(force: true);
    _schedule();
    return added;
  }

  Future<void> _ready() async {
    await load();
    if (!_loaded) throw loadError ?? StateError('downloads unavailable');
  }

  Future<DownloadTask> _add(
    EmbyAccount account,
    EmbyItem item, {
    String? mediaSourceId,
  }) async {
    await _ready();
    final existing = task(account.key, item.id);
    if (existing != null) {
      if (existing.state == DownloadState.paused ||
          existing.state == DownloadState.failed) {
        existing
          ..state = DownloadState.queued
          ..error = null;
        await _save(existing);
      }
      return existing;
    }
    final sources = item.mediaSources.where((source) => source.id.isNotEmpty);
    final source =
        sources.where((entry) => entry.id == mediaSourceId).firstOrNull ??
        sources.firstOrNull;
    final now = _now();
    final added = DownloadTask(
      accountKey: account.key,
      itemId: item.id,
      itemJson: offlineItemJson(item),
      state: DownloadState.queued,
      sortOrder: _tasks.values.fold(
        0,
        (last, task) => math.max(last, task.sortOrder + 1),
      ),
      createdAt: now,
      updatedAt: now,
      mediaSourceId: mediaSourceId,
      totalBytes: source?.size,
    );
    if (source != null) added.updateSource(source);
    _tasks[added.key] = added;
    await _save(added);
    return added;
  }

  Future<void> pause(DownloadTask task) => _pause([task]);

  Future<void> pauseAll() => _pause(tasks);

  Future<void> _pause(Iterable<DownloadTask> targets) async {
    final paused = [
      for (final task in targets)
        if (task.active) task,
    ];
    if (paused.isEmpty) return;
    final stopping = <Future<void>>[];
    // Mark everything first so the queue does not start them meanwhile.
    for (final task in paused) {
      task
        ..state = DownloadState.paused
        ..error = null
        ..speed = 0
        ..updatedAt = _now();
      final run = _runs[task.key];
      if (run != null) {
        run.stop = _Stop.pause;
        run.cancel.cancel();
        stopping.add(run.done);
      }
    }
    _changed(force: true);
    await Future.wait(stopping);
    for (final task in paused) {
      if (task.completed || !_tasks.containsKey(task.key)) continue;
      task
        ..state = DownloadState.paused
        ..error = null;
      await _save(task);
    }
    _changed(force: true);
    _schedule();
  }

  /// Continues a paused download or retries a failed one.
  Future<void> resume(DownloadTask task) async {
    if (task.state != DownloadState.paused &&
        task.state != DownloadState.failed) {
      return;
    }
    task
      ..state = DownloadState.queued
      ..error = null
      ..updatedAt = _now();
    await _save(task);
    _changed(force: true);
    _schedule();
  }

  Future<void> resumeAll() async {
    for (final task in tasks) {
      if (task.state == DownloadState.paused ||
          task.state == DownloadState.failed) {
        task
          ..state = DownloadState.queued
          ..error = null
          ..updatedAt = _now();
        await _save(task);
      }
    }
    _changed(force: true);
    _schedule();
  }

  /// Retries the downloads that a lost connection paused.
  void retryWaiting() {
    var retried = false;
    for (final task in _tasks.values) {
      if (!task.waitingForNetwork) continue;
      task
        ..state = DownloadState.queued
        ..error = null;
      unawaited(_save(task));
      retried = true;
    }
    if (!retried) return;
    _changed(force: true);
    _schedule();
  }

  /// Starts [task] before the other waiting downloads.
  Future<void> moveToFront(DownloadTask task) async {
    final first = _tasks.values
        .map((entry) => entry.sortOrder)
        .reduce(math.min);
    task.sortOrder = first - 1;
    await _save(task);
    _changed(force: true);
    _schedule();
  }

  /// Stops [task] and deletes its files.
  Future<void> remove(DownloadTask task) async {
    _tasks.remove(task.key);
    final run = _runs[task.key];
    if (run != null) {
      run.stop = _Stop.remove;
      run.cancel.cancel();
    }
    _changed(force: true);
    await run?.done;
    try {
      await _repository.deleteDownload(task);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '删除下载记录');
    }
    await _delete(await _folder(task, create: false));
    _schedule();
  }

  /// Hides finished downloads from the download list. They stay in 已下载.
  Future<void> clearCompleted() async {
    for (final task in tasks) {
      if (!task.completed || !task.listed) continue;
      task.listed = false;
      await _save(task);
    }
    _changed(force: true);
  }

  /// Stops all downloads and deletes every downloaded file.
  Future<void> clearAll() async {
    final runs = _runs.values.toList();
    _tasks.clear();
    for (final run in runs) {
      run
        ..stop = _Stop.remove
        ..cancel.cancel();
    }
    _changed(force: true);
    await Future.wait([for (final run in runs) run.done]);
    try {
      await _repository.deleteAllDownloads();
    } catch (error, stack) {
      recordFailure(error, stack, operation: '清除下载记录');
    }
    await _delete(await _rootDirectory());
    _changed(force: true);
  }

  Future<void> setConcurrency(int value) async {
    _concurrency = value.clamp(1, maxConcurrency);
    _changed(force: true);
    _schedule();
    await _repository.saveSetting(_concurrencyKey, '$_concurrency');
  }

  /// Remembers how far [itemId] was watched offline until Emby has it.
  Future<void> recordProgress(
    EmbyAccount account,
    String itemId,
    Duration position, {
    required bool finished,
  }) async {
    await load();
    final key = downloadKey(account.key, itemId);
    final progress = PendingProgress(
      accountKey: account.key,
      itemId: itemId,
      positionTicks: finished ? 0 : position.inMicroseconds * 10,
      played: finished || (_pending[key]?.played ?? false),
      updatedAt: _now(),
    );
    _pending[key] = progress;
    _changed(force: true);
    await _repository.savePendingProgress(progress);
    _scheduleProgressSync();
  }

  /// Where offline playback of [task] starts: the newer of the progress
  /// watched offline and the server's progress saved with the download.
  ({int positionTicks, bool played}) resumeState(DownloadTask task) {
    final local = _pending[task.key];
    final server = task.item.userData;
    final serverTime = server.lastPlayedDate;
    if (local != null &&
        (serverTime == null || !serverTime.isAfter(local.updatedAt))) {
      return (positionTicks: local.positionTicks, played: local.played);
    }
    return (positionTicks: server.positionTicks, played: server.played);
  }

  /// Keeps the server's watch progress of a downloaded title current, so
  /// that offline playback can tell which progress is newer.
  Future<void> rememberServerState(EmbyAccount account, EmbyItem item) async {
    final task = this.task(account.key, item.id);
    if (task == null) return;
    final saved = task.item.userData;
    final fresh = item.userData;
    if (saved.positionTicks == fresh.positionTicks &&
        saved.played == fresh.played &&
        saved.playCount == fresh.playCount &&
        saved.lastPlayedDate == fresh.lastPlayedDate) {
      return;
    }
    task.updateItem({...task.itemJson, 'UserData': offlineUserDataJson(fresh)});
    await _save(task);
    _changed(force: true);
  }

  /// Sends progress watched offline to Emby. Newer progress on the server
  /// wins. Pending progress is retried periodically in the foreground.
  Future<void> syncProgress() => _syncing ??= _sync().whenComplete(() {
    _syncing = null;
    _scheduleProgressSync();
  });

  void _scheduleProgressSync() {
    if (_disposed ||
        _lifecycle == null ||
        _pending.isEmpty ||
        _progressRetry != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _progressRetry = Timer(const Duration(seconds: 30), () {
      _progressRetry = null;
      if (_pending.isNotEmpty &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(syncProgress());
      }
    });
  }

  Future<void> _sync() async {
    await load();
    final unreachable = <String>{};
    for (final progress in _pending.values.toList()) {
      if (_disposed) return;
      if (unreachable.contains(progress.accountKey)) continue;
      final account = _accountFor(progress.accountKey);
      if (account == null) continue;
      try {
        final current = await api.detail(account, progress.itemId);
        final server = current.userData;
        final serverTime = server.lastPlayedDate;
        if (serverTime != null && !serverTime.isBefore(progress.updatedAt)) {
          // Already sent, or watched elsewhere since.
          await rememberServerState(account, current);
        } else {
          final played = progress.played || server.played;
          final playCount = server.playCount + (progress.played ? 1 : 0);
          await api.updateUserData(
            account,
            progress.itemId,
            positionTicks: progress.positionTicks,
            played: played,
            playCount: playCount,
            isFavorite: server.isFavorite,
            lastPlayedDate: progress.updatedAt,
          );
          await rememberServerState(
            account,
            EmbyItem(
              id: current.id,
              name: current.name,
              type: current.type,
              userData: EmbyUserData(
                played: played,
                isFavorite: server.isFavorite,
                positionTicks: progress.positionTicks,
                playCount: playCount,
                lastPlayedDate: progress.updatedAt,
              ),
            ),
          );
        }
        await _forget(progress);
      } on EmbyException catch (error) {
        if (error.kind == EmbyErrorKind.notFound) {
          await _forget(progress);
        } else {
          unreachable.add(progress.accountKey);
        }
      } catch (error, stack) {
        recordFailure(error, stack, operation: '同步离线观看进度');
        unreachable.add(progress.accountKey);
      }
    }
    _changed(force: true);
  }

  Future<void> _forget(PendingProgress progress) async {
    await _repository.deletePendingProgress(progress);
    if (_pending[progress.key]?.updatedAt == progress.updatedAt) {
      _pending.remove(progress.key);
    }
  }

  void _schedule() {
    if (_disposed || !_loaded) return;
    var free = _concurrency - _runs.length;
    for (final task in tasks) {
      if (free <= 0) break;
      if (task.state != DownloadState.queued || _runs.containsKey(task.key)) {
        continue;
      }
      free--;
      final run = _Run();
      _runs[task.key] = run;
      run.done = _run(task, run).whenComplete(() {
        if (identical(_runs[task.key], run)) _runs.remove(task.key);
        _schedule();
      });
    }
    _keepAliveUpdate();
  }

  Future<void> _run(DownloadTask task, _Run run) async {
    task
      ..state = DownloadState.downloading
      ..error = null
      ..speed = 0
      ..updatedAt = _now();
    _changed(force: true);
    try {
      await _save(task);
      final account = _accountFor(task.accountKey);
      if (account == null) {
        throw const DownloadFailure('这个账号已退出登录，无法继续下载。');
      }
      if (await _refresh(task, account, run.cancel)) {
        // The server has another file now; what was downloaded is useless.
        await _delete(await _folder(task, create: false));
      }
      run.check();
      final folder = await _folder(task);
      run.check();
      await _saveArtwork(task, account, folder, run.cancel);
      run.check();
      await _saveSubtitles(task, account, folder, run.cancel);
      run.check();
      await _saveMedia(task, account, folder, run);
      task
        ..state = DownloadState.completed
        ..error = null;
      _retryAttempt = 0;
    } catch (error, stack) {
      if (_disposed || run.stop == _Stop.remove) return;
      if (run.stop == _Stop.pause) {
        task
          ..state = DownloadState.paused
          ..error = null;
      } else {
        final failure = _failureOf(error, stack);
        task
          ..state = failure.network
              ? DownloadState.paused
              : DownloadState.failed
          ..error = failure.message;
        if (failure.network) _scheduleRetry();
      }
    } finally {
      task.speed = 0;
    }
    if (_disposed || run.stop == _Stop.remove) return;
    task.updatedAt = _now();
    await _save(task);
    _changed(force: true);
    if (task.completed) unawaited(syncProgress());
  }

  /// Reads the title again and returns whether its file was replaced on the
  /// server since the download started.
  Future<bool> _refresh(
    DownloadTask task,
    EmbyAccount account,
    CancelToken cancel,
  ) async {
    final detail = await api.detail(account, task.itemId, cancelToken: cancel);
    final sources = detail.mediaSources
        .where((source) => source.id.isNotEmpty)
        .toList();
    final source =
        sources.where((entry) => entry.id == task.mediaSourceId).firstOrNull ??
        sources.firstOrNull;
    if (source == null) {
      throw const DownloadFailure('这个条目没有可以下载的文件。');
    }
    final previous = task.source;
    final replaced =
        previous != null &&
        (previous.id != source.id ||
            (previous.size != null &&
                source.size != null &&
                previous.size != source.size));
    task
      ..updateItem(offlineItemJson(detail))
      ..updateSource(source);
    if (replaced) {
      task
        ..receivedBytes = 0
        ..totalBytes = source.size
        ..subtitles = const []
        ..posterPath = null
        ..thumbPath = null;
    } else {
      task.totalBytes ??= source.size;
    }
    return replaced;
  }

  Future<void> _saveArtwork(
    DownloadTask task,
    EmbyAccount account,
    Directory folder,
    CancelToken cancel,
  ) async {
    final item = task.item;
    if (!await _exists(task.posterPath)) {
      final seriesPoster =
          task.isEpisode &&
          item.seriesId != null &&
          item.seriesPrimaryImageTag != null;
      task.posterPath = await _saveImage(
        account,
        seriesPoster
            ? EmbyItem(
                id: item.seriesId!,
                name: item.seriesName ?? item.name,
                type: 'Series',
                primaryImageTag: item.seriesPrimaryImageTag,
              )
            : item,
        p.join(folder.path, 'poster.jpg'),
        cancel,
        width: 360,
      );
    }
    if (task.isEpisode && !await _exists(task.thumbPath)) {
      task.thumbPath = await _saveImage(
        account,
        item,
        p.join(folder.path, 'thumb.jpg'),
        cancel,
        width: 480,
      );
    }
  }

  Future<String?> _saveImage(
    EmbyAccount account,
    EmbyItem item,
    String path,
    CancelToken cancel, {
    required int width,
  }) async {
    final Uint8List? bytes;
    try {
      bytes = await api.image(account, item, width: width, cancelToken: cancel);
    } on EmbyException catch (error) {
      if (error.kind == EmbyErrorKind.cancelled) rethrow;
      // Artwork is optional; the title plays without it.
      return null;
    }
    if (bytes == null || bytes.isEmpty) return null;
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  /// Saves every text subtitle, external or embedded, as converted by Emby.
  Future<void> _saveSubtitles(
    DownloadTask task,
    EmbyAccount account,
    Directory folder,
    CancelToken cancel,
  ) async {
    final source = task.source;
    if (source == null) return;
    final saved = <DownloadedSubtitle>[];
    for (final stream in source.streams) {
      if (stream.type != 'Subtitle' || !isTextSubtitleCodec(stream.codec)) {
        continue;
      }
      final existing = task.subtitles
          .where((entry) => entry.index == stream.index)
          .firstOrNull;
      if (existing != null && await _exists(existing.path)) {
        saved.add(existing);
        continue;
      }
      final preferred = switch (stream.codec?.toLowerCase()) {
        'ass' || 'ssa' => 'ass',
        'vtt' || 'webvtt' => 'vtt',
        _ => 'srt',
      };
      for (final format in {preferred, 'srt'}) {
        final String text;
        try {
          text = await api.subtitleText(
            account,
            itemId: task.itemId,
            mediaSourceId: source.id,
            streamIndex: stream.index,
            format: format,
            cancelToken: cancel,
          );
        } on EmbyException catch (error) {
          if (error.kind == EmbyErrorKind.cancelled || _lostConnection(error)) {
            rethrow;
          }
          // Emby cannot serve this format or stream; try SRT, else skip it.
          continue;
        }
        if (text.trim().isEmpty) break;
        final path = p.join(folder.path, 'subtitle-${stream.index}.$format');
        await File(path).writeAsString(text, flush: true);
        saved.add(
          DownloadedSubtitle(
            index: stream.index,
            path: path,
            format: format,
            label: stream.title ?? stream.language ?? '字幕 ${stream.index}',
            language: stream.language,
            external: stream.isExternal,
            forced: stream.isForced,
          ),
        );
        break;
      }
    }
    task.subtitles = saved;
  }

  Future<void> _saveMedia(
    DownloadTask task,
    EmbyAccount account,
    Directory folder,
    _Run run,
  ) async {
    final target = File(p.join(folder.path, 'media.${task.extension}'));
    final part = File('${target.path}.part');
    if (!await part.exists() && await target.exists()) {
      // Finished just before the app closed last time.
      final length = await target.length();
      if (task.totalBytes == null || task.totalBytes == length) {
        task
          ..filePath = target.path
          ..receivedBytes = length
          ..totalBytes = length;
        return;
      }
      await target.delete();
    }
    final uri = api.downloadUri(
      account,
      task.itemId,
      mediaSourceId: task.mediaSourceId,
    );
    final headers = api.mediaHeaders(account, uri);
    for (var attempt = 0; ; attempt++) {
      var offset = await part.exists() ? await part.length() : 0;
      final expected = task.totalBytes;
      if (expected != null && offset > expected) {
        await part.delete();
        offset = 0;
      }
      final response = await _get(account, uri, headers, offset, run.cancel);
      final status = response.statusCode ?? 0;
      final range = _contentRange(response.headers.value('content-range'));
      if (status == 416 && offset > 0) {
        _discard(response);
        final size = range?.total ?? task.totalBytes;
        if (size != null && offset == size) break;
        await part.delete();
        if (attempt > 0) throw const DownloadFailure('服务器无法从断点继续下载。');
        continue;
      }
      if (status == 206 && range?.start != offset) {
        _discard(response);
        await part.delete();
        if (attempt > 0) throw const DownloadFailure('服务器无法从断点继续下载。');
        continue;
      }
      if (status != 200 && status != 206) {
        _discard(response);
        throw _statusFailure(status);
      }
      final length = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      // 200 means the server ignored the range and sends the whole file.
      final start = status == 206 ? offset : 0;
      final size = status == 206
          ? range?.total
          : (length != null && length >= 0 ? length : null);
      // Without a length the metadata size may be stale; do not enforce it.
      task.totalBytes = size ?? (status == 200 ? null : task.totalBytes);
      await _write(task, part, response.data!.stream, start, run);
      break;
    }
    final length = await part.length();
    final expected = task.totalBytes;
    if (expected != null && length < expected) throw DownloadFailure.offline;
    if (expected != null && length > expected) {
      await part.delete();
      throw const DownloadFailure('下载的文件大小不对，请重试。');
    }
    await part.rename(target.path);
    task
      ..filePath = target.path
      ..receivedBytes = length
      ..totalBytes = length;
  }

  Future<void> _write(
    DownloadTask task,
    File part,
    Stream<Uint8List> body,
    int offset,
    _Run run,
  ) async {
    final output = await part.open(
      mode: offset == 0 ? FileMode.write : FileMode.append,
    );
    final buffer = BytesBuilder(copy: false);
    final meter = _SpeedMeter(_now);
    var received = offset;
    var saved = _now();
    task.receivedBytes = offset;
    try {
      await for (final chunk in body.timeout(_stallTimeout)) {
        buffer.add(chunk);
        received += chunk.length;
        if (buffer.length >= _flushBytes) {
          await output.writeFrom(buffer.takeBytes());
        }
        task
          ..receivedBytes = received
          ..speed = meter.add(chunk.length);
        _retryAttempt = 0;
        final now = _now();
        if (now.difference(saved) >= const Duration(seconds: 3)) {
          saved = now;
          unawaited(_save(task));
        }
        _changed();
        if (run.cancel.isCancelled) break;
      }
    } finally {
      try {
        if (buffer.isNotEmpty) await output.writeFrom(buffer.takeBytes());
      } finally {
        await output.close();
      }
    }
    run.check();
  }

  Future<Response<ResponseBody>> _get(
    EmbyAccount account,
    Uri uri,
    Map<String, String> headers,
    int offset,
    CancelToken cancel,
  ) async {
    final dio = _client(globalProxy.routeFor(account.route));
    var target = uri;
    var trusted = true;
    for (var hop = 0; hop <= 5; hop++) {
      final response = await dio.getUri<ResponseBody>(
        target,
        cancelToken: cancel,
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: false,
          validateStatus: (_) => true,
          headers: {
            if (trusted) ...headers,
            'Accept-Encoding': 'identity',
            if (offset > 0) 'Range': 'bytes=$offset-',
          },
        ),
      );
      final status = response.statusCode ?? 0;
      if (!const {301, 302, 303, 307, 308}.contains(status)) return response;
      _discard(response);
      final location = Uri.tryParse(response.headers.value('location') ?? '');
      final next = location == null || location.path.isEmpty
          ? null
          : target.resolveUri(location);
      if (next == null || !(next.isScheme('http') || next.isScheme('https'))) {
        throw const DownloadFailure('服务器返回了无效的下载地址。');
      }
      // Emby credentials only go to the Emby server itself.
      trusted = trusted && account.route.allows(next);
      target = next;
    }
    throw const DownloadFailure('下载地址跳转次数过多。');
  }

  Dio _client(EmbyRoute route) {
    final key = route.proxy == null ? 'direct' : route.key;
    final existing = _clients[key];
    if (existing != null && existing.password == route.proxy?.password) {
      return existing.dio;
    }
    existing?.dio.close();
    final dio =
        Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 30),
            ),
          )
          ..httpClientAdapter = IOHttpClientAdapter(
            createHttpClient: () => _httpClient(route),
          );
    _clients[key] = (password: route.proxy?.password, dio: dio);
    return dio;
  }

  static void _discard(Response<ResponseBody> response) => unawaited(
    response.data?.stream.listen(null, onError: (Object _) {}).cancel(),
  );

  static ({int start, int? total})? _contentRange(String? header) {
    final match = RegExp(r'^bytes\s+(?:(\d+)-\d+|\*)/(\d+|\*)$')
        .firstMatch(header?.trim() ?? '');
    if (match == null) return null;
    return (
      start: int.tryParse(match.group(1) ?? '') ?? -1,
      total: int.tryParse(match.group(2)!),
    );
  }

  static DownloadFailure _statusFailure(int status) => switch (status) {
    401 => const DownloadFailure('Emby 登录已失效，请重新登录后重试。'),
    403 => DownloadFailure.forbidden,
    404 || 410 => const DownloadFailure('服务器上找不到这个文件。'),
    407 => const DownloadFailure('代理认证失败，请检查代理用户名和密码。'),
    408 ||
    429 ||
    502 ||
    503 ||
    504 => const DownloadFailure('服务器暂时无法响应，稍后自动重试。', network: true),
    _ => DownloadFailure('服务器返回了错误（HTTP $status）。'),
  };

  static bool _lostConnection(EmbyException error) =>
      error.kind == EmbyErrorKind.network ||
      error.kind == EmbyErrorKind.timeout ||
      error.kind == EmbyErrorKind.proxyUnreachable;

  static DownloadFailure _failureOf(Object error, StackTrace stack) {
    switch (error) {
      case DownloadFailure():
        return error;
      case EmbyException():
        if (_lostConnection(error)) return DownloadFailure.offline;
        return switch (error.kind) {
          EmbyErrorKind.unauthorized => _statusFailure(401),
          EmbyErrorKind.forbidden => DownloadFailure.forbidden,
          EmbyErrorKind.notFound => const DownloadFailure('服务器上找不到这个条目。'),
          _ => DownloadFailure(error.message),
        };
      case DioException(:final type, error: final cause):
        if (type == DioExceptionType.badCertificate || cause is TlsException) {
          return const DownloadFailure('无法验证服务器的 TLS 证书。');
        }
        return DownloadFailure.offline;
      case TlsException():
        return const DownloadFailure('无法验证服务器的 TLS 证书。');
      case SocketException() || HttpException() || TimeoutException():
        return DownloadFailure.offline;
      case FileSystemException(:final osError):
        recordFailure(error, stack, operation: '写入下载文件');
        // ENOSPC on Android, Linux and macOS; disk full on Windows.
        return const {28, 39, 112}.contains(osError?.errorCode)
            ? const DownloadFailure('存储空间不足，请清理空间后重试。')
            : const DownloadFailure('无法写入下载文件，请检查存储空间后重试。');
      default:
        recordFailure(error, stack, operation: '下载影片');
        return const DownloadFailure('下载失败，请重试。');
    }
  }

  void _scheduleRetry() {
    if (_disposed || _retryTimer != null) return;
    _retryTimer = Timer(_retryDelay(_retryAttempt++), () {
      _retryTimer = null;
      retryWaiting();
    });
  }

  Future<Directory> _rootDirectory() async => _root ??= await _directory();

  Future<Directory> _folder(DownloadTask task, {bool create = true}) async {
    final folder = Directory(
      p.join(
        (await _rootDirectory()).path,
        _segment(task.accountKey),
        _segment(task.itemId),
      ),
    );
    if (create) await folder.create(recursive: true);
    return folder;
  }

  static String _segment(String value) =>
      RegExp(r'^[A-Za-z0-9_-]{1,40}$').hasMatch(value)
      ? value
      : embyStorageKey([value]).substring(0, 32);

  static Future<bool> _exists(String? path) async =>
      path != null && await File(path).exists();

  static Future<void> _delete(Directory folder) async {
    try {
      if (await folder.exists()) await folder.delete(recursive: true);
    } on FileSystemException catch (error, stack) {
      recordFailure(error, stack, operation: '删除下载文件');
    }
  }

  Future<void> _save(DownloadTask task) async {
    try {
      await _repository.saveDownload(task);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '保存下载记录');
    }
  }

  void _changed({bool force = false}) {
    if (_disposed) return;
    final now = _now();
    final last = _notified;
    if (!force &&
        last != null &&
        now.difference(last) < const Duration(milliseconds: 250)) {
      return;
    }
    _notified = now;
    notifyListeners();
    _keepAliveUpdate();
  }

  void _keepAliveUpdate() {
    final keepAlive = _keepAlive;
    if (keepAlive == null || _disposed) return;
    var count = 0;
    var total = 0;
    var received = 0;
    for (final task in _tasks.values) {
      if (!task.active) continue;
      count++;
      final size = task.totalBytes;
      if (size != null && size > 0) {
        total += size;
        received += math.min(task.receivedBytes, size);
      }
    }
    final state = (count, total == 0 ? 0 : received * 100 ~/ total);
    if (state == _kept) return;
    _kept = state;
    unawaited(keepAlive.update(count: state.$1, percent: state.$2));
  }

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _progressRetry?.cancel();
    _lifecycle?.dispose();
    for (final run in _runs.values) {
      run.cancel.cancel();
    }
    for (final client in _clients.values) {
      client.dio.close(force: true);
    }
    _clients.clear();
    if (_kept.$1 > 0) {
      unawaited(_keepAlive?.update(count: 0, percent: 0));
    }
    super.dispose();
  }
}

enum _Stop { pause, remove }

class _Run {
  final cancel = CancelToken();
  _Stop? stop;
  late final Future<void> done;

  /// Ends the run once it was paused, removed or the manager closed.
  void check() {
    if (cancel.isCancelled) throw const DownloadFailure('已停止。');
  }
}

class _SpeedMeter {
  _SpeedMeter(this._now) : _since = _now();

  final DateTime Function() _now;
  DateTime _since;
  int _bytes = 0;
  double _speed = 0;

  double add(int bytes) {
    _bytes += bytes;
    final now = _now();
    final elapsed = now.difference(_since);
    if (elapsed >= const Duration(seconds: 1)) {
      _speed = _bytes * Duration.microsecondsPerSecond / elapsed.inMicroseconds;
      _bytes = 0;
      _since = now;
    }
    return _speed;
  }
}
