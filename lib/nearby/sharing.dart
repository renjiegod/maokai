import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../dlna/network.dart';
import '../storage/storage_models.dart';
import 'discovery.dart';
import 'local_video_files.dart';
import 'pairing_store.dart';
import 'share_entries.dart';
import 'share_server.dart';

final nearbySharingProvider = Provider<NearbySharing>((ref) {
  final sharing = NearbySharing(ref.watch(nearbyPairingStoreProvider));
  ref.onDispose(sharing.dispose);
  return sharing;
});

typedef ActiveNearbyShare = ({
  NearbyShareServer server,
  LocalVideoFiles files,
  NearbyAnnouncement? announcement,
  String name,
  List<String> selectedVideos,
});

/// Owns the current share for the lifetime of the app, including while its
/// player or a remote device's folder is open on this device.
class NearbySharing extends ChangeNotifier {
  NearbySharing(this._pairings) {
    if (Platform.isAndroid) {
      _lifecycle = AppLifecycleListener(onPause: () => unawaited(stop()));
    }
  }

  final NearbyPairingStore _pairings;
  AppLifecycleListener? _lifecycle;
  ActiveNearbyShare? _active;
  bool _busy = false;
  bool _disposed = false;
  String? _error;

  ActiveNearbyShare? get active => _active;
  bool get busy => _busy;
  String? get error => _error;

  NearbyDeviceKind get _kind => switch (Platform.operatingSystem) {
    'macos' => NearbyDeviceKind.mac,
    'windows' => NearbyDeviceKind.windows,
    _ => appFlavor == 'tv' ? NearbyDeviceKind.tv : NearbyDeviceKind.phone,
  };

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start({ChooseMediaFolder? chooseFolder}) async {
    if (_busy || _active != null || _disposed) return;
    _busy = true;
    _error = null;
    _changed();
    final files = LocalVideoFiles();
    NearbyShareServer? server;
    NearbyAnnouncement? announcement;
    try {
      final selected = chooseFolder == null
          ? await files.pickFiles()
          : await files.pickFolder(chooseFolder);
      if (selected == null || _disposed) return;
      // Surface a revoked grant on the source device before advertising.
      final entries = await selected.list();
      server = await NearbyShareServer.start(
        selected,
        await LanNetwork.addresses(),
        identity: await _shareIdentity(),
      );
      await files.keepAwake();
      announcement = await NearbyAnnouncement.start(
        port: server.port,
        kind: _kind,
        id: server.deviceId,
      );
      if (_disposed) return;
      _active = (
        server: server,
        files: files,
        announcement: announcement,
        name: selected.name,
        selectedVideos: chooseFolder == null
            ? sharedChildren(entries).keys.toList()
            : const [],
      );
    } on StorageException catch (error) {
      _error = error.message;
    } on PlatformException catch (error) {
      _error = error.message ?? '无法读取所选文件。';
    } on FileSystemException {
      _error = '无法读取所选文件夹。请重新选择。';
    } on MissingPluginException {
      _error = '无法打开系统选择器。';
    } finally {
      try {
        if (_active == null) await _close(server, announcement, files);
      } finally {
        _busy = false;
        _changed();
      }
    }
  }

  Future<NearbyShareIdentity?> _shareIdentity() async {
    try {
      return await _pairings.shareIdentity(_kind);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> stop() async {
    final share = _active;
    if (share == null) return;
    _active = null;
    _busy = true;
    _changed();
    try {
      await _close(share.server, share.announcement, share.files);
    } finally {
      _busy = false;
      _changed();
    }
  }

  static Future<void> _close(
    NearbyShareServer? server,
    NearbyAnnouncement? announcement,
    LocalVideoFiles files,
  ) async {
    try {
      await Future.wait([
        if (server != null) server.close(),
        if (announcement != null) announcement.close(),
      ]);
    } finally {
      await files.close().catchError((Object _) {});
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _lifecycle?.dispose();
    unawaited(stop());
    super.dispose();
  }
}
