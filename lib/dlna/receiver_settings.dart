import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'renderer_service.dart';

/// Whether this device accepts DLNA casts, and under which name.
class DlnaReceiverSettings extends ChangeNotifier {
  DlnaReceiverSettings._();

  static final instance = DlnaReceiverSettings._();

  late final _prefs = SharedPreferencesAsync();
  bool _loaded = false;
  bool enabled = false;
  String name = 'Maokai';
  String _udn = '';

  DlnaRendererService get service => DlnaRendererService.instance;

  Future<void> load({required bool television}) async {
    if (_loaded) return;
    _loaded = true;
    try {
      var udn = await _prefs.getString('dlna_udn');
      if (udn == null || !udn.startsWith('uuid:')) {
        udn = 'uuid:${const Uuid().v4()}';
        await _prefs.setString('dlna_udn', udn);
      }
      _udn = udn;
      enabled = await _prefs.getBool('dlna_receiver') ?? television;
      name =
          (await _prefs.getString('dlna_name'))?.trim().nonEmpty ??
          _defaultName(television);
    } catch (error) {
      // Without stored settings, stay off the network rather than guess.
      debugPrint('DLNA settings unavailable: $error');
      _udn = 'uuid:${const Uuid().v4()}';
      enabled = false;
      name = _defaultName(television);
    }
    notifyListeners();
    if (enabled) await service.start(name: name, udn: _udn);
  }

  String _defaultName(bool television) {
    final suffix = _udn.replaceAll(RegExp('[^0-9a-fA-F]'), '');
    final tag = suffix.length >= 4
        ? suffix.substring(suffix.length - 4).toUpperCase()
        : '';
    if (Platform.isAndroid) {
      return '${television ? 'Maokai 电视' : 'Maokai 手机'} $tag'.trim();
    }
    var host = Platform.localHostname.replaceFirst(
      RegExp(r'\.local$', caseSensitive: false),
      '',
    );
    if (host.isEmpty || host == 'localhost') host = tag;
    return 'Maokai · $host';
  }

  Future<void> setEnabled(bool value) async {
    enabled = value;
    notifyListeners();
    await _prefs.setBool('dlna_receiver', value);
    if (value) {
      await service.start(name: name, udn: _udn);
    } else {
      await service.stop();
    }
    notifyListeners();
  }

  Future<void> rename(String value) async {
    final next = value.trim();
    if (next.isEmpty || next == name) return;
    name = next.length > 60 ? next.substring(0, 60) : next;
    notifyListeners();
    await _prefs.setString('dlna_name', name);
    if (enabled) {
      // Controllers cache names; a byebye plus alive makes them refresh.
      await service.stop();
      await service.start(name: name, udn: _udn);
    }
    notifyListeners();
  }
}

extension on String {
  String? get nonEmpty => isEmpty ? null : this;
}
