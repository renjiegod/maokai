import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'remote.dart';

enum TvRemoteCommand {
  tvKey,
  tvText,
  tvTextAction,
  tvNavigate,
  tvScreen;

  static final byName = values.asNameMap();
}

typedef TvNavigateHandler = Future<void> Function(
  String target, {
  String? query,
});

typedef TvNativeKeyDispatcher = Future<bool> Function(String key);

/// Controls the TV app UI remotely (D-pad, text input, direct navigation, and
/// live screen/focus telemetry) over the signed-in Maokai remote-control link.
class TvRemoteHost extends ChangeNotifier {
  TvRemoteHost({
    required this.navigatorKey,
    required this.isLocked,
    this.onNavigate,
    this.nativeKeyDispatcher,
    this.sectionLabelOf,
  }) {
    FocusManager.instance.addListener(_scheduleSync);
    _scheduleSync();
  }

  static const _inputChannel = MethodChannel('maokai/remote_input');

  final GlobalKey<NavigatorState> navigatorKey;
  final bool Function() isLocked;
  TvNavigateHandler? onNavigate;
  final TvNativeKeyDispatcher? nativeKeyDispatcher;
  final String Function(int section)? sectionLabelOf;

  int _section = 0;
  String? _routePage;
  String? _routeTitle;
  bool _canPop = false;
  bool _syncScheduled = false;
  bool _disposed = false;
  TvScreenState _screen = const TvScreenState();

  /// Route observer attached to [MaterialApp.navigatorObservers].
  late final NavigatorObserver routeObserver = _TvRouteObserver(this);

  TvScreenState get screen => _screen;

  void updateSection(int section) {
    if (_section == section) return;
    _section = section;
    _scheduleSync();
  }

  void updateRoute({
    required String page,
    String? title,
    required bool canPop,
  }) {
    _routePage = page;
    _routeTitle = title;
    _canPop = canPop;
    _scheduleSync();
  }

  void _scheduleSync({bool immediate = false}) {
    if (_disposed || _syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      _refreshScreen();
    });
  }

  void _refreshScreen() {
    if (_disposed) return;
    final next = _captureScreen();
    if (next == _screen) return;
    _screen = next;
    notifyListeners();
  }

  TvScreenState _captureScreen() {
    if (isLocked()) {
      return const TvScreenState(page: 'locked', title: '应用已锁定');
    }
    final focus = FocusManager.instance.primaryFocus;
    final editable = _findEditable(focus?.context);
    final secret = editable?.widget.obscureText == true;
    final hint = editable == null ? null : _findInputHint(focus?.context);
    final focusedLabel = editable != null
        ? (hint ?? '输入框')
        : _extractFocusLabel(focus);
    final sectionPage = switch (_section) {
      0 => 'home',
      1 => 'libraries',
      2 => 'search',
      3 => 'favorites',
      4 => 'settings',
      _ => 'home',
    };
    final sectionTitle =
        sectionLabelOf?.call(_section) ??
        switch (_section) {
          0 => '首页',
          1 => '媒体库',
          2 => '搜索',
          3 => '收藏',
          4 => '设置',
          _ => '首页',
        };
    final page = _canPop ? (_routePage ?? 'subpage') : sectionPage;
    final title = _canPop ? (_routeTitle ?? '当前页面') : sectionTitle;
    return TvScreenState(
      page: page,
      title: title,
      section: _section,
      focused: _truncate(focusedLabel, 48),
      textInput: editable != null,
      textHint: _truncate(hint, 40),
      textValue: editable != null && !secret
          ? _truncate(editable.textEditingValue.text, 120)
          : null,
      canPop: _canPop,
    );
  }

  Future<Map<String, Object?>?> execute(
    TvRemoteCommand command,
    Map<String, Object?> args,
  ) async {
    if (command == TvRemoteCommand.tvScreen) {
      _refreshScreen();
      return _screen.toJson();
    }
    if (isLocked()) {
      throw const RemoteFailure('请先在电视上解锁 Maokai。');
    }
    switch (command) {
      case TvRemoteCommand.tvKey:
        final key = args['key'];
        if (key is! String || key.isEmpty) {
          throw const RemoteFailure('按键指令无效。');
        }
        await _dispatchKey(key);
        _scheduleSync();
        return null;
      case TvRemoteCommand.tvText:
        final text = args['text'];
        if (text is! String) {
          throw const RemoteFailure('输入文本无效。');
        }
        final replace = args['replace'] != false;
        final submit = args['submit'] == true;
        final searchIfIdle = args['searchIfIdle'] == true;
        final result = await _applyText(
          text,
          replace: replace,
          submit: submit,
          searchIfIdle: searchIfIdle,
        );
        _scheduleSync(immediate: true);
        return result;
      case TvRemoteCommand.tvTextAction:
        final action = args['action'];
        if (action is! String || action.isEmpty) {
          throw const RemoteFailure('输入操作无效。');
        }
        await _applyTextAction(action);
        _scheduleSync(immediate: true);
        return null;
      case TvRemoteCommand.tvNavigate:
        final target = args['target'];
        if (target is! String || target.isEmpty) {
          throw const RemoteFailure('跳转目标无效。');
        }
        final query = args['query'];
        final navigate = onNavigate;
        if (navigate == null) {
          throw const RemoteFailure('电视当前不在主界面，无法直接跳转。');
        }
        await navigate(target, query: query is String ? query : null);
        _scheduleSync(immediate: true);
        return null;
      case TvRemoteCommand.tvScreen:
        return _screen.toJson();
    }
  }

  Future<void> _dispatchKey(String key) async {
    if (key == 'home') {
      final navigate = onNavigate;
      if (navigate != null) {
        await navigate('home');
        return;
      }
    }
    // On Android TV, inject genuine KeyEvents through MainActivity so every
    // widget, dialog, focus policy and native media key handler behaves
    // identically to a physical Dangbei/Android TV remote.
    final custom = nativeKeyDispatcher;
    if (custom != null) {
      if (await custom(key)) return;
    } else if (Platform.isAndroid) {
      try {
        final handled = await _inputChannel.invokeMethod<bool>('dispatchKey', {
          'key': key,
        });
        if (handled == true) return;
      } on MissingPluginException {
        // Fall through to pure-Dart focus dispatch (e.g. widget tests).
      } on PlatformException {
        // Fall through to pure-Dart focus dispatch.
      }
    }
    await _dispatchDartFallback(key);
  }

  Future<void> _dispatchDartFallback(String key) async {
    final focus = FocusManager.instance.primaryFocus;
    switch (key) {
      case 'up':
        _moveFocus(focus, TraversalDirection.up);
      case 'down':
        _moveFocus(focus, TraversalDirection.down);
      case 'left':
        _moveFocus(focus, TraversalDirection.left);
      case 'right':
        _moveFocus(focus, TraversalDirection.right);
      case 'select' || 'enter' || 'ok':
        final ctx = focus?.context;
        if (ctx != null && ctx.mounted) {
          Actions.maybeInvoke<ActivateIntent>(ctx, const ActivateIntent());
        }
      case 'back':
        final nav = navigatorKey.currentState;
        if (nav != null) {
          await nav.maybePop();
        }
      case 'menu':
        final ctx = focus?.context;
        if (ctx != null && ctx.mounted) {
          final result = focus?.onKeyEvent?.call(
            focus,
            KeyDownEvent(
              physicalKey: PhysicalKeyboardKey.contextMenu,
              logicalKey: LogicalKeyboardKey.contextMenu,
              timeStamp: Duration.zero,
            ),
          );
          if (result == KeyEventResult.handled) return;
          Actions.maybeInvoke<Intent>(ctx, const ActivateIntent());
        }
      case 'playPause':
        final active = RemotePlayback.instance.active;
        if (active != null) {
          await active.toggle();
        }
      case 'volumeUp' || 'volumeDown' || 'mute':
        final active = RemotePlayback.instance.active;
        final vol = active?.remoteState.volume;
        if (active != null && vol != null) {
          final next = switch (key) {
            'volumeUp' => (vol + 10).clamp(0, 100),
            'volumeDown' => (vol - 10).clamp(0, 100),
            _ => vol == 0 ? 50 : 0,
          };
          await active.setVolume(next);
        }
      default:
        throw const RemoteFailure('电视不支持该按键指令。');
    }
  }

  void _moveFocus(FocusNode? focus, TraversalDirection direction) {
    final target = focus ?? FocusManager.instance.rootScope;
    final ctx = target.context;
    if (ctx != null && ctx.mounted) {
      final logicalKey = switch (direction) {
        TraversalDirection.up => LogicalKeyboardKey.arrowUp,
        TraversalDirection.down => LogicalKeyboardKey.arrowDown,
        TraversalDirection.left => LogicalKeyboardKey.arrowLeft,
        TraversalDirection.right => LogicalKeyboardKey.arrowRight,
      };
      final physicalKey = switch (direction) {
        TraversalDirection.up => PhysicalKeyboardKey.arrowUp,
        TraversalDirection.down => PhysicalKeyboardKey.arrowDown,
        TraversalDirection.left => PhysicalKeyboardKey.arrowLeft,
        TraversalDirection.right => PhysicalKeyboardKey.arrowRight,
      };
      final event = KeyDownEvent(
        physicalKey: physicalKey,
        logicalKey: logicalKey,
        timeStamp: Duration.zero,
      );
      for (final node in [target, ...target.ancestors]) {
        final result = node.onKeyEvent?.call(node, event);
        if (result == KeyEventResult.handled) return;
      }
    }
    target.focusInDirection(direction);
  }

  Future<Map<String, Object?>> _applyText(
    String text, {
    required bool replace,
    required bool submit,
    required bool searchIfIdle,
  }) async {
    final editable = _findEditable(FocusManager.instance.primaryFocus?.context);
    if (editable == null) {
      if (searchIfIdle && text.trim().isNotEmpty && onNavigate != null) {
        await onNavigate!('search', query: text.trim());
        return {'applied': 'search', 'text': text.trim()};
      }
      throw const RemoteFailure('电视当前没有打开输入框，请先选中输入框或使用「在电视搜索」。');
    }
    final current = editable.textEditingValue;
    final nextText = replace
        ? text
        : '${current.text.substring(0, current.selection.start.clamp(0, current.text.length))}'
              '$text'
              '${current.text.substring(current.selection.end.clamp(0, current.text.length))}';
    final caret = replace
        ? nextText.length
        : (current.selection.start.clamp(0, current.text.length) + text.length);
    editable.userUpdateTextEditingValue(
      TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: caret),
      ),
      SelectionChangedCause.keyboard,
    );
    if (submit) {
      editable.widget.onSubmitted?.call(nextText);
    }
    return {'applied': 'input', 'text': editable.widget.obscureText ? '' : nextText};
  }

  Future<void> _applyTextAction(String action) async {
    final editable = _findEditable(FocusManager.instance.primaryFocus?.context);
    if (editable == null) {
      if (action == 'submit') {
        await _dispatchKey('select');
        return;
      }
      throw const RemoteFailure('电视当前没有打开输入框。');
    }
    final current = editable.textEditingValue;
    switch (action) {
      case 'clear':
        editable.userUpdateTextEditingValue(
          TextEditingValue.empty,
          SelectionChangedCause.keyboard,
        );
      case 'backspace':
        final text = current.text;
        if (text.isEmpty) return;
        final start = current.selection.start.clamp(0, text.length);
        final end = current.selection.end.clamp(0, text.length);
        final String next;
        final int caret;
        if (start != end) {
          next = text.replaceRange(start, end, '');
          caret = start;
        } else if (start > 0) {
          final before = text.substring(0, start);
          final trimmed = before.characters.skipLast(1).toString();
          next = '$trimmed${text.substring(end)}';
          caret = trimmed.length;
        } else {
          return;
        }
        editable.userUpdateTextEditingValue(
          TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: caret),
          ),
          SelectionChangedCause.keyboard,
        );
      case 'submit':
        editable.widget.onSubmitted?.call(current.text);
      default:
        throw const RemoteFailure('不支持的输入操作。');
    }
  }

  static EditableTextState? _findEditable(BuildContext? context) {
    if (context == null || !context.mounted) return null;
    if (context is StatefulElement && context.state is EditableTextState) {
      return context.state as EditableTextState;
    }
    EditableTextState? found;
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is EditableTextState) {
        found = element.state as EditableTextState;
        return false;
      }
      return true;
    });
    if (found != null) return found;
    void searchChild(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is EditableTextState) {
        found = element.state as EditableTextState;
        return;
      }
      element.visitChildElements(searchChild);
    }

    context.visitChildElements(searchChild);
    return found;
  }

  static String? _findInputHint(BuildContext? context) {
    if (context == null || !context.mounted) return null;
    String? hint;
    context.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is TextField) {
        hint = widget.decoration?.labelText ?? widget.decoration?.hintText;
        return false;
      }
      if (widget is InputDecorator) {
        hint = widget.decoration.labelText ?? widget.decoration.hintText;
        return false;
      }
      return true;
    });
    return hint;
  }

  static String? _extractFocusLabel(FocusNode? node) {
    if (node == null) return null;
    final ctx = node.context;
    if (ctx != null && ctx.mounted) {
      String? label;
      ctx.visitAncestorElements((element) {
        final w = element.widget;
        if (w is Semantics && w.properties.label?.isNotEmpty == true) {
          label = w.properties.label;
          return false;
        }
        if (w is Tooltip && w.message?.isNotEmpty == true) {
          label = w.message;
          return false;
        }
        return true;
      });
      if (label != null && label!.trim().isNotEmpty) return label!.trim();
      void findText(Element element) {
        if (label != null) return;
        final w = element.widget;
        if (w is Text && w.data?.trim().isNotEmpty == true) {
          label = w.data!.trim();
          return;
        }
        if (w is Semantics && w.properties.label?.trim().isNotEmpty == true) {
          label = w.properties.label!.trim();
          return;
        }
        element.visitChildElements(findText);
      }

      ctx.visitChildElements(findText);
      if (label != null && label!.isNotEmpty) return label;
    }
    final debug = node.debugLabel?.trim();
    return debug != null && debug.isNotEmpty ? debug : null;
  }

  static String? _truncate(String? value, int maxChars) {
    if (value == null) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final chars = trimmed.characters;
    return chars.length <= maxChars ? trimmed : '${chars.take(maxChars)}…';
  }

  @override
  void dispose() {
    _disposed = true;
    FocusManager.instance.removeListener(_scheduleSync);
    super.dispose();
  }
}

class _TvRouteObserver extends NavigatorObserver {
  _TvRouteObserver(this.host);

  final TvRemoteHost host;
  final _stack = <Route<dynamic>>[];

  void _sync() {
    final top = _stack.lastOrNull;
    final canPop = _stack.length > 1;
    final name = top?.settings.name;
    final (page, title) = _describe(top, name);
    host.updateRoute(page: page, title: title, canPop: canPop);
  }

  static (String, String?) _describe(Route<dynamic>? route, String? name) {
    if (route is PopupRoute) return ('dialog', '弹窗菜单');
    if (name != null && name.isNotEmpty && name != '/') {
      final parts = name.split(':');
      return (parts.first, parts.length > 1 ? parts.sublist(1).join(':') : null);
    }
    return ('subpage', null);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.add(route);
    _sync();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    _sync();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    _sync();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (index >= 0) {
      if (newRoute != null) {
        _stack[index] = newRoute;
      } else {
        _stack.removeAt(index);
      }
    } else if (newRoute != null) {
      _stack.add(newRoute);
    }
    _sync();
  }
}
