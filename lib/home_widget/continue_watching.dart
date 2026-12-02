import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../emby/emby.dart';
import '../security/app_lock.dart';
import '../ui/app_controller.dart';
import '../ui/media_widgets.dart' show episodeLabel;
import '../ui/navigation.dart';

/// Titles the widget shows at most.
const continueWatchingLimit = 3;

/// Poster width requested for the widget, in pixels.
const widgetPosterWidth = 240;

/// The snapshot file the Android widget draws from.
const widgetSnapshotFile = 'snapshot.json';

/// The Android side of the home-screen widget, replaceable in tests.
abstract interface class HomeWidgetHost {
  /// The directory the widget reads its snapshot and posters from.
  Future<String> directory();

  /// Redraws the widgets placed on the home screen.
  Future<void> refresh();

  /// The widget tap that opened the app, handed out once.
  Future<Map<Object?, Object?>?> takeLaunch();

  /// Called when a widget tap arrives while the app is running.
  set onLaunch(VoidCallback? callback);
}

class MethodChannelHomeWidgetHost implements HomeWidgetHost {
  static const _channel = MethodChannel('maokai/home_widget');

  @override
  Future<String> directory() async =>
      (await _channel.invokeMethod<String>('directory'))!;

  @override
  Future<void> refresh() => _channel.invokeMethod<void>('refresh');

  @override
  Future<Map<Object?, Object?>?> takeLaunch() =>
      _channel.invokeMethod<Map<Object?, Object?>>('takeLaunch');

  @override
  set onLaunch(VoidCallback? callback) => _channel.setMethodCallHandler(
    callback == null
        ? null
        : (call) async {
            if (call.method == 'linkAvailable') callback();
          },
  );
}

/// What a 继续观看 card says is left, such as "S1E3 · 剩余 20 分钟". Matches
/// the cards on the home page.
String? resumeLabel(EmbyItem item) {
  final runtime = item.runtimeTicks ?? 0;
  final left = runtime - item.userData.positionTicks;
  final number = item.type == 'Episode' ? episodeLabel(item) : '';
  if (runtime <= 0 || left <= 0) return number.isEmpty ? null : number;
  final minutes = (left / 600000000).ceil();
  final time = minutes < 60
      ? '剩余 $minutes 分钟'
      : minutes % 60 == 0
      ? '剩余 ${minutes ~/ 60} 小时'
      : '剩余 ${minutes ~/ 60} 小时 ${minutes % 60} 分';
  return number.isEmpty ? time : '$number · $time';
}

/// How far into [item] playback got, from 0 to 1.
double resumeProgress(EmbyItem item) {
  final runtime = item.runtimeTicks ?? 0;
  if (runtime <= 0) return 0;
  final progress = (item.userData.positionTicks / runtime).clamp(0.0, 1.0);
  return (progress * 1000).round() / 1000;
}

/// The item whose poster the widget shows: the series for an episode, so
/// every tile is a portrait poster.
EmbyItem widgetPosterItem(EmbyItem item) {
  final seriesId = item.seriesId;
  final tag = item.seriesPrimaryImageTag;
  if (item.type != 'Episode' || seriesId == null || tag == null) return item;
  return EmbyItem(
    id: seriesId,
    name: item.seriesName ?? item.name,
    type: 'Series',
    primaryImageTag: tag,
  );
}

/// A file name that changes when the poster does.
String widgetPosterFile(EmbyAccount account, String imageId, String tag) {
  final digest = sha1.convert(utf8.encode('${account.key}\n$imageId\n$tag'));
  return 'poster-${digest.toString().substring(0, 20)}.jpg';
}

/// The JSON the Kotlin widget draws: the account, and up to three titles
/// with their resume label, progress and poster file.
Map<String, Object?> continueWatchingSnapshot(
  EmbyAccount account,
  List<EmbyItem> items, {
  Map<String, String> posters = const {},
}) => {
  'version': 1,
  'accountKey': account.key,
  'serverName': account.serverName,
  'items': [
    for (final item in items.take(continueWatchingLimit))
      {
        'id': item.id,
        'type': item.type,
        'title': item.type == 'Episode'
            ? item.seriesName ?? item.name
            : item.name,
        'subtitle': ?resumeLabel(item),
        'progress': resumeProgress(item),
        'poster': ?posters[item.id],
      },
  ],
};

/// The snapshot written while the app lock is on: the widget then shows that
/// the lock is on, without titles, posters or progress.
const lockedWidgetSnapshot = {'version': 1, 'locked': true};

/// Keeps the Android "继续观看" widget in step with the home page. The
/// widget draws only what is written here; it never reaches the server.
class ContinueWatchingWidget {
  ContinueWatchingWidget({HomeWidgetHost? host, bool? supported})
    : host = host ?? MethodChannelHomeWidgetHost(),
      // TV launchers do not host widgets.
      supported = supported ?? (Platform.isAndroid && appFlavor != 'tv');

  static final instance = ContinueWatchingWidget();

  final HomeWidgetHost host;
  final bool supported;
  Future<void> _work = Future.value();
  bool _following = false;
  AppLockController? _lock;

  /// Whether the app lock is on; null until its settings are read.
  bool? _locked = false;

  /// The row last shared, shown again when the app lock is turned off.
  ({EmbyApi api, EmbyAccount account, List<EmbyItem> items})? _latest;

  /// Hands the home page's 继续观看 row to the widget and returns [items]
  /// unchanged. A row that failed to load never gets here, so the widget
  /// keeps its last titles. While the app lock is on, the widget only
  /// remembers the row.
  List<EmbyItem> share(EmbyApi api, EmbyAccount account, List<EmbyItem> items) {
    if (supported) {
      _latest = (api: api, account: account, items: items);
      if (_locked == false) {
        _enqueue('更新桌面小组件', () => publish(api, account, items));
      }
    }
    return items;
  }

  /// Waits for the snapshot writes queued so far.
  Future<void> get idle => _work;

  void _enqueue(String operation, Future<void> Function() task) {
    _work = _work.then((_) => task()).catchError((
      Object error,
      StackTrace stack,
    ) {
      recordFailure(error, stack, operation: operation);
    });
  }

  /// Writes the posters and snapshot for [items], then redraws the widget.
  /// Does nothing while the app lock is on.
  Future<void> publish(
    EmbyApi api,
    EmbyAccount account,
    List<EmbyItem> items,
  ) async {
    if (_locked != false) return;
    final directory = Directory(await host.directory());
    await directory.create(recursive: true);
    final shown = items.take(continueWatchingLimit).toList();
    final posters = <String, String>{};
    for (final item in shown) {
      final source = widgetPosterItem(item);
      final (imageId, tag) = EmbyApi.imageSource(source, 'Primary');
      if (tag == null) continue;
      final name = widgetPosterFile(account, imageId, tag);
      final file = File(p.join(directory.path, name));
      if (!await file.exists()) {
        final List<int>? bytes;
        try {
          bytes = await api.image(account, source, width: widgetPosterWidth);
        } on EmbyException {
          // The title still shows, with a placeholder poster.
          continue;
        }
        if (bytes == null || bytes.isEmpty) continue;
        await _replace(file, bytes);
      }
      posters[item.id] = name;
    }
    // The lock may have come on while the posters loaded.
    if (_locked != false) return;
    final json = jsonEncode(
      continueWatchingSnapshot(account, shown, posters: posters),
    );
    final snapshot = File(p.join(directory.path, widgetSnapshotFile));
    if (await snapshot.exists() && await snapshot.readAsString() == json) {
      return;
    }
    await _replace(snapshot, utf8.encode(json));
    await _removePosters(directory, keep: posters.values.toSet());
    await host.refresh();
  }

  /// Empties the widget, for when no account is signed in. A widget showing
  /// the app lock stays as it is.
  Future<void> clear() async {
    if (_locked != false) return;
    final directory = Directory(await host.directory());
    if (!await directory.exists()) return;
    final snapshot = File(p.join(directory.path, widgetSnapshotFile));
    if (await snapshot.exists()) await snapshot.delete();
    await _removePosters(directory, keep: const {});
    await host.refresh();
  }

  /// Empties the widget once every account has signed out.
  void follow(AppController controller) {
    if (!supported || _following) return;
    _following = true;
    var signedIn = true;
    controller.addListener(() {
      if (controller.loading) return;
      final now = controller.account != null;
      if (signedIn && !now) {
        _latest = null;
        _enqueue('清空桌面小组件', clear);
      }
      signedIn = now;
    });
  }

  /// Keeps titles, posters and progress off the home screen while the app
  /// lock is on. Tapping the widget then opens the app, which asks for the
  /// PIN as usual. Titles shared before the lock settings are read wait for
  /// them.
  void followLock(AppLockController lock) {
    if (!supported || _lock != null) return;
    _lock = lock;
    _locked = null;
    lock.addListener(_lockChanged);
    _lockChanged();
  }

  void _lockChanged() {
    final lock = _lock;
    if (lock == null || lock.loading) return;
    // A lock whose PIN cannot be read stays locked, and so does the widget.
    final locked = lock.settings.enabled || lock.locked;
    if (locked == _locked) return;
    _locked = locked;
    if (locked) {
      _enqueue('隐藏桌面小组件内容', _showLocked);
      return;
    }
    final latest = _latest;
    _enqueue(
      '更新桌面小组件',
      latest == null
          ? _hideLocked
          : () => publish(latest.api, latest.account, latest.items),
    );
  }

  /// Replaces the titles with the locked state and deletes the posters.
  Future<void> _showLocked() async {
    final directory = Directory(await host.directory());
    await directory.create(recursive: true);
    await _replace(
      File(p.join(directory.path, widgetSnapshotFile)),
      utf8.encode(jsonEncode(lockedWidgetSnapshot)),
    );
    await _removePosters(directory, keep: const {});
    await host.refresh();
  }

  /// Removes the locked state when there are no titles to show yet; the
  /// home page shares them once it loads.
  Future<void> _hideLocked() async {
    final snapshot = File(p.join(await host.directory(), widgetSnapshotFile));
    if (!await snapshot.exists() ||
        await snapshot.readAsString() != jsonEncode(lockedWidgetSnapshot)) {
      return;
    }
    await snapshot.delete();
    await host.refresh();
  }

  /// Writes beside [file] and renames, so the widget never reads half a file.
  static Future<void> _replace(File file, List<int> bytes) async {
    final partial = File('${file.path}.part');
    await partial.writeAsBytes(bytes, flush: true);
    await partial.rename(file.path);
  }

  static Future<void> _removePosters(
    Directory directory, {
    required Set<String> keep,
  }) async {
    await for (final entry in directory.list()) {
      final name = p.basename(entry.path);
      if (entry is File && name.startsWith('poster-') && !keep.contains(name)) {
        await entry.delete();
      }
    }
  }
}

/// A title tapped on the home-screen widget.
class WidgetLink {
  const WidgetLink({
    required this.accountKey,
    required this.itemId,
    this.type,
    this.title,
  });

  static WidgetLink? fromMap(Map<Object?, Object?>? map) {
    final accountKey = map?['accountKey'];
    final itemId = map?['itemId'];
    if (accountKey is! String ||
        accountKey.isEmpty ||
        itemId is! String ||
        itemId.isEmpty) {
      return null;
    }
    final type = map?['type'];
    final title = map?['title'];
    return WidgetLink(
      accountKey: accountKey,
      itemId: itemId,
      type: type is String ? type : null,
      title: title is String ? title : null,
    );
  }

  final String accountKey;
  final String itemId;
  final String? type;
  final String? title;

  /// Enough to open the detail page, which loads the rest.
  EmbyItem get item =>
      EmbyItem(id: itemId, name: title ?? '', type: type ?? 'Video');
}

/// Taps on the home-screen widget waiting to be opened by the library
/// shell.
class HomeWidgetLinks extends ChangeNotifier {
  static final instance = HomeWidgetLinks();

  WidgetLink? _pending;
  HomeWidgetHost? _host;

  WidgetLink? get pending => _pending;

  /// Picks up the tap that opened the app and the ones that arrive later.
  void listen(HomeWidgetHost host) {
    if (_host != null) return;
    _host = host;
    host.onLaunch = _fetch;
    unawaited(_fetch());
  }

  Future<void> _fetch() async {
    final host = _host;
    if (host == null) return;
    try {
      final link = WidgetLink.fromMap(await host.takeLaunch());
      if (link != null) deliver(link);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '打开桌面小组件中的影片');
    }
  }

  void deliver(WidgetLink link) {
    _pending = link;
    notifyListeners();
  }

  /// Hands out the pending tap, leaving none.
  WidgetLink? take() {
    final link = _pending;
    _pending = null;
    return link;
  }

  /// Opens the pending title from the library shell of [scope]'s account.
  ///
  /// A title from another signed-in account switches to that account first,
  /// and its shell opens the title. Titles of removed accounts are dropped.
  void open(BuildContext context, BrowseScope scope) {
    final link = _pending;
    if (link == null) return;
    if (link.accountKey == scope.account.key) {
      take();
      Navigator.of(context).popUntil((route) => route.isFirst);
      unawaited(openItem(context, scope, link.item));
      return;
    }
    final account = scope.controller.accounts
        .where((entry) => entry.key == link.accountKey)
        .firstOrNull;
    if (account == null) {
      _pending = null;
      return;
    }
    unawaited(
      scope.controller.select(account).catchError((
        Object error,
        StackTrace stack,
      ) {
        if (identical(_pending, link)) _pending = null;
        recordFailure(error, stack, operation: '切换到桌面小组件中的账号');
      }),
    );
  }
}

/// Connects the Android home-screen widget on phones: taps open their
/// title, signing out of every account empties it, and the app lock hides
/// its titles.
void startHomeWidget(AppController controller, AppLockController lock) {
  final widget = ContinueWatchingWidget.instance;
  if (!widget.supported) return;
  HomeWidgetLinks.instance.listen(widget.host);
  widget.follow(controller);
  widget.followLock(lock);
}
