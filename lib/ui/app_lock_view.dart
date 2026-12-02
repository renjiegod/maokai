import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../security/app_lock.dart';
import '../security/lock_credential.dart';
import 'theme.dart';
import 'widgets.dart';

/// Drawing a pattern needs a touch screen, so TV and desktop use a PIN.
bool lockPatternSupported({required bool television}) =>
    !television && Platform.isAndroid;

String _methodNoun(LockMethod method) =>
    method == LockMethod.pin ? 'PIN 码' : '图案';

/// Joins a verb and the lock method with the spacing Chinese text puts
/// around Latin letters: 更改 PIN 码, 更改图案.
String _withMethod(String verb, LockMethod method) =>
    method == LockMethod.pin ? '$verb PIN 码' : '$verb图案';

String _delayLabel(Duration delay) => switch (delay.inSeconds) {
  0 => '立即',
  < 60 => '${delay.inSeconds} 秒',
  _ => '${delay.inMinutes} 分钟',
};

/// Covers everything the app shows, pushed pages and the player included,
/// while the app is locked. It sits above the root navigator through
/// [MaterialApp.builder].
class AppLockGate extends StatefulWidget {
  const AppLockGate({
    super.key,
    required this.controller,
    required this.television,
    required this.child,
  });

  final AppLockController controller;
  final bool television;
  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> {
  final _app = FocusNode(debugLabel: '应用内容', skipTraversal: true);
  late bool _covered = _isCovered;
  FocusNode? _resumeFocus;

  bool get _isCovered => widget.controller.loading || widget.controller.locked;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant AppLockGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _changed();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _app.dispose();
    super.dispose();
  }

  void _changed() {
    final covered = _isCovered;
    if (covered == _covered) {
      setState(() {});
      return;
    }
    if (covered) {
      // Remembered before the app content stops accepting focus.
      _resumeFocus = FocusManager.instance.primaryFocus;
    } else {
      final previous = _resumeFocus;
      _resumeFocus = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _restore(previous));
    }
    setState(() => _covered = covered);
  }

  void _restore(FocusNode? previous) {
    if (!mounted || _covered) return;
    if (previous != null &&
        previous.context != null &&
        previous.canRequestFocus &&
        _app.descendants.contains(previous)) {
      previous.requestFocus();
      return;
    }
    // A remote needs something focused; the first control is what the app
    // would have focused on its own.
    if (!widget.television) return;
    final first = _app.traversalDescendants
        .where((node) => node.canRequestFocus && node.context != null)
        .firstOrNull;
    first?.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final lock = widget.controller;
    return Stack(
      fit: StackFit.expand,
      children: [
        Focus(
          focusNode: _app,
          canRequestFocus: false,
          descendantsAreFocusable: !_covered,
          child: IgnorePointer(
            ignoring: _covered,
            child: ExcludeSemantics(excluding: _covered, child: widget.child),
          ),
        ),
        if (lock.loading)
          const ColoredBox(color: MaokaiColors.canvas)
        else if (lock.locked)
          // A scope of its own, so the pad's autofocus applies even though
          // the app's scope still remembers what had focus.
          FocusScope(
            child: AppLockScreen(
              controller: lock,
              television: widget.television,
            ),
          ),
      ],
    );
  }
}

/// The full-screen lock shown over the app.
class AppLockScreen extends StatelessWidget {
  const AppLockScreen({
    super.key,
    required this.controller,
    required this.television,
  });

  final AppLockController controller;
  final bool television;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final header = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.lock_outline_rounded,
          size: 42,
          color: MaokaiColors.accent,
        ),
        const SizedBox(height: 14),
        Text('Maokai 已锁定', style: theme.textTheme.headlineSmall),
      ],
    );
    final failure = controller.loadFailure;
    final body = failure != null
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(failure.message, style: theme.textTheme.bodyLarge),
              const SizedBox(height: 6),
              Text(
                '仍然无法读取时，只能清除 Maokai 的应用数据来移除应用锁。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: MaokaiColors.muted,
                ),
              ),
              const SizedBox(height: 18),
              FilledButton(
                autofocus: true,
                onPressed: controller.load,
                child: const Text('重试'),
              ),
            ],
          )
        : CredentialPrompt(
            controller: controller,
            television: television,
            unlock: true,
          );
    return Material(
      color: MaokaiColors.canvas,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final landscape =
                constraints.maxWidth > constraints.maxHeight &&
                constraints.maxHeight < 620;
            final content = landscape
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [header, const SizedBox(width: 64), body],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [header, const SizedBox(height: 30), body],
                  );
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Center(
                child: FittedBox(fit: BoxFit.scaleDown, child: content),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Asks for the current PIN or pattern, counting wrong attempts and showing
/// the cooldown. With [unlock] a match removes the lock screen; otherwise it
/// calls [onAccepted].
class CredentialPrompt extends StatefulWidget {
  const CredentialPrompt({
    super.key,
    required this.controller,
    required this.television,
    this.unlock = false,
    this.onAccepted,
  });

  final AppLockController controller;
  final bool television;
  final bool unlock;
  final VoidCallback? onAccepted;

  @override
  State<CredentialPrompt> createState() => _CredentialPromptState();
}

class _CredentialPromptState extends State<CredentialPrompt> {
  Timer? _ticker;
  String? _message;

  AppLockController get _lock => widget.controller;

  @override
  void initState() {
    super.initState();
    _watchCooldown();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _watchCooldown() {
    if (_ticker != null || _lock.cooldownRemaining <= Duration.zero) return;
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_lock.cooldownRemaining <= Duration.zero) {
        _ticker?.cancel();
        _ticker = null;
        _message = null;
      }
      setState(() {});
    });
  }

  Future<bool> _submit(String secret) async {
    final UnlockOutcome outcome;
    try {
      outcome = widget.unlock
          ? await _lock.unlock(secret)
          : await _lock.check(secret);
    } catch (error, stack) {
      recordFailure(error, stack, operation: '验证应用锁');
      if (mounted) setState(() => _message = '暂时无法验证，请重试');
      return false;
    }
    if (outcome == UnlockOutcome.accepted) {
      widget.onAccepted?.call();
      return true;
    }
    if (!mounted) return false;
    setState(() {
      _message = outcome == UnlockOutcome.rejected
          ? '${_methodNoun(_lock.method)}不正确，'
                '还可以尝试 ${_lock.attemptsLeft} 次'
          : null;
    });
    _watchCooldown();
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final method = _lock.method;
    final cooling = _lock.cooldownRemaining > Duration.zero;
    final message = cooling
        ? '尝试次数过多，请在 ${_lock.cooldownSeconds} 秒后重试'
        : _message ?? (method == LockMethod.pin ? '输入 PIN 码' : '绘制解锁图案');
    return LockPad(
      method: method,
      length: method == LockMethod.pin && _lock.settings.autoUnlock
          ? _lock.pinLength
          : null,
      enabled: !cooling,
      television: widget.television,
      message: message,
      error: cooling || _message != null,
      onSubmit: _submit,
    );
  }
}

/// Enters a PIN with the on-screen keys, a keyboard or a TV remote, or draws
/// a pattern on a touch screen.
class LockPad extends StatefulWidget {
  const LockPad({
    super.key,
    required this.method,
    required this.onSubmit,
    this.length,
    this.enabled = true,
    this.television = false,
    this.message,
    this.error = false,
  });

  final LockMethod method;

  /// Submits a PIN as soon as it has this many digits. Without it the PIN
  /// is confirmed with the check key or Enter.
  final int? length;
  final bool enabled;
  final bool television;
  final String? message;
  final bool error;

  /// Returns whether the PIN or pattern was accepted; a rejected one shakes
  /// the pad.
  final Future<bool> Function(String secret) onSubmit;

  @override
  State<LockPad> createState() => _LockPadState();
}

class _LockPadState extends State<LockPad> with SingleTickerProviderStateMixin {
  static final _digits = <LogicalKeyboardKey, String>{
    for (var digit = 0; digit <= 9; digit++) ...{
      LogicalKeyboardKey(LogicalKeyboardKey.digit0.keyId + digit): '$digit',
      LogicalKeyboardKey(LogicalKeyboardKey.numpad0.keyId + digit): '$digit',
    },
  };

  late final _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  final _keyboard = FocusNode(debugLabel: '应用锁键盘');
  String _pin = '';
  String? _hint;
  bool _submitting = false;

  bool get _ready => widget.enabled && !_submitting;

  @override
  void dispose() {
    _shake.dispose();
    _keyboard.dispose();
    super.dispose();
  }

  void _digit(String digit) {
    if (!_ready || _pin.length >= maxPinLength) return;
    setState(() {
      _pin += digit;
      _hint = null;
    });
    final length = widget.length;
    if (length != null && _pin.length >= length) unawaited(_submit(_pin));
  }

  void _delete() {
    if (!_ready || _pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  void _confirm() {
    if (!_ready) return;
    if (_pin.length < minPinLength) {
      _reject('PIN 码需要 $minPinLength 到 $maxPinLength 位数字');
      return;
    }
    unawaited(_submit(_pin));
  }

  void _pattern(List<int> dots) {
    if (!_ready) return;
    if (dots.length < minPatternDots) {
      _reject('至少连接 $minPatternDots 个点');
      return;
    }
    unawaited(_submit(patternSecret(dots)));
  }

  void _reject(String hint) {
    setState(() {
      _pin = '';
      _hint = hint;
    });
    unawaited(_shake.forward(from: 0));
  }

  Future<void> _submit(String secret) async {
    setState(() {
      _submitting = true;
      _hint = null;
    });
    var accepted = false;
    try {
      accepted = await widget.onSubmit(secret);
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
          _pin = '';
        });
        if (!accepted) {
          HapticFeedback.heavyImpact().ignore();
          unawaited(_shake.forward(from: 0));
        }
      }
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (widget.method != LockMethod.pin) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final digit = _digits[key];
    if (digit != null) {
      if (event is KeyDownEvent) _digit(digit);
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.delete) {
      _delete();
      return KeyEventResult.handled;
    }
    // A focused key handles Enter itself, like a remote's OK button.
    if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        node.hasPrimaryFocus) {
      _confirm();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = _hint ?? widget.message;
    final error = _hint != null || widget.error;
    final pad = widget.method == LockMethod.pin
        ? _pinPad()
        : _PatternPad(enabled: _ready, onComplete: _pattern);
    return Focus(
      focusNode: _keyboard,
      autofocus: !widget.television,
      onKeyEvent: _key,
      child: AnimatedBuilder(
        animation: _shake,
        builder: (context, child) {
          final t = _shake.value;
          final dx = math.sin(t * math.pi * 6) * 12 * (1 - t);
          return Transform.translate(offset: Offset(dx, 0), child: child);
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.method == LockMethod.pin) _dots(),
            const SizedBox(height: 12),
            SizedBox(
              height: 24,
              child: hint == null
                  ? null
                  : Text(
                      hint,
                      key: const ValueKey('lock-message'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: error
                            ? theme.colorScheme.error
                            : MaokaiColors.muted,
                      ),
                    ),
            ),
            const SizedBox(height: 14),
            AnimatedOpacity(
              opacity: widget.enabled ? 1 : 0.4,
              duration: const Duration(milliseconds: 150),
              child: pad,
            ),
            SizedBox(
              height: 22,
              child: _submitting
                  ? const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _dots() {
    final slots = widget.length ?? math.max(minPinLength, _pin.length);
    return Semantics(
      label: '已输入 ${_pin.length} 位',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var index = 0; index < slots; index++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 14,
              height: 14,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: index < _pin.length
                    ? MaokaiColors.accent
                    : Colors.transparent,
                border: Border.all(
                  color: index < _pin.length
                      ? MaokaiColors.accent
                      : MaokaiColors.muted,
                  width: 1.5,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _pinPad() {
    Widget key(
      String id, {
      required VoidCallback onPressed,
      Widget? child,
      String? label,
    }) => Padding(
      padding: const EdgeInsets.all(7),
      child: SizedBox.square(
        dimension: 68,
        child: Semantics(
          label: label,
          button: true,
          excludeSemantics: label != null,
          child: OutlinedButton(
            key: ValueKey('lock-key-$id'),
            autofocus: widget.television && id == '1',
            style: OutlinedButton.styleFrom(
              shape: const CircleBorder(),
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(68),
            ),
            onPressed: onPressed,
            child:
                child ??
                Text(
                  id,
                  style: const TextStyle(
                    fontSize: 25,
                    fontWeight: FontWeight.w500,
                  ),
                ),
          ),
        ),
      ),
    );
    Widget digit(String value) => key(value, onPressed: () => _digit(value));
    final confirm = widget.length == null
        ? key(
            'confirm',
            label: '确定',
            onPressed: _confirm,
            child: const Icon(Icons.check_rounded),
          )
        : const SizedBox.square(dimension: 82);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
        ])
          Row(
            mainAxisSize: MainAxisSize.min,
            children: row.map(digit).toList(),
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            key(
              'delete',
              label: '删除',
              onPressed: _delete,
              child: const Icon(Icons.backspace_outlined),
            ),
            digit('0'),
            confirm,
          ],
        ),
      ],
    );
  }
}

/// A 3×3 grid of dots joined by dragging. Passing over a dot between two
/// joined ones joins it too.
class _PatternPad extends StatefulWidget {
  const _PatternPad({required this.enabled, required this.onComplete});

  final bool enabled;
  final ValueChanged<List<int>> onComplete;

  @override
  State<_PatternPad> createState() => _PatternPadState();
}

class _PatternPadState extends State<_PatternPad> {
  static const _size = 264.0;
  final _dots = <int>[];
  Offset? _finger;

  int? _dotAt(Offset position) {
    const cell = _size / 3;
    final column = (position.dx / cell).floor();
    final row = (position.dy / cell).floor();
    if (column < 0 || column > 2 || row < 0 || row > 2) return null;
    final center = Offset((column + 0.5) * cell, (row + 0.5) * cell);
    return (position - center).distance <= cell * 0.34
        ? row * 3 + column
        : null;
  }

  void _track(Offset position) {
    final dot = _dotAt(position);
    setState(() {
      _finger = position;
      if (dot == null || _dots.contains(dot)) return;
      if (_dots.isNotEmpty) {
        final last = _dots.last;
        final row = last ~/ 3 + dot ~/ 3;
        final column = last % 3 + dot % 3;
        final middle = row.isEven && column.isEven
            ? row ~/ 2 * 3 + column ~/ 2
            : null;
        if (middle != null && !_dots.contains(middle)) _dots.add(middle);
      }
      _dots.add(dot);
    });
  }

  void _finish() {
    final dots = List.of(_dots);
    setState(() {
      _dots.clear();
      _finger = null;
    });
    if (dots.isNotEmpty) widget.onComplete(dots);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    key: const ValueKey('lock-pattern'),
    behavior: HitTestBehavior.opaque,
    // The first dot is where the finger lands, not where the drag is noticed.
    dragStartBehavior: DragStartBehavior.down,
    onPanStart: widget.enabled
        ? (details) => _track(details.localPosition)
        : null,
    onPanUpdate: widget.enabled
        ? (details) => _track(details.localPosition)
        : null,
    onPanEnd: widget.enabled ? (_) => _finish() : null,
    onPanCancel: widget.enabled ? _finish : null,
    child: CustomPaint(
      size: const Size.square(_size),
      painter: _PatternPainter(List.of(_dots), _finger),
    ),
  );
}

class _PatternPainter extends CustomPainter {
  const _PatternPainter(this.dots, this.finger);

  final List<int> dots;
  final Offset? finger;

  Offset _center(int dot, Size size) {
    final cell = size.width / 3;
    return Offset((dot % 3 + 0.5) * cell, (dot ~/ 3 + 0.5) * cell);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = MaokaiColors.accent.withValues(alpha: 0.7)
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    if (dots.isNotEmpty) {
      final path = Path()
        ..moveTo(_center(dots.first, size).dx, _center(dots.first, size).dy);
      for (final dot in dots.skip(1)) {
        final point = _center(dot, size);
        path.lineTo(point.dx, point.dy);
      }
      final end = finger;
      if (end != null) path.lineTo(end.dx, end.dy);
      canvas.drawPath(path, line);
    }
    for (var dot = 0; dot < 9; dot++) {
      final selected = dots.contains(dot);
      canvas.drawCircle(
        _center(dot, size),
        selected ? 11 : 7,
        Paint()..color = selected ? MaokaiColors.accent : MaokaiColors.muted,
      );
    }
  }

  @override
  bool shouldRepaint(_PatternPainter oldDelegate) =>
      !listEquals(oldDelegate.dots, dots) || oldDelegate.finger != finger;
}

/// The 应用锁 entries of the 隐私 settings group.
class AppLockSettingsSection extends ConsumerWidget {
  const AppLockSettingsSection({
    super.key,
    required this.television,
    this.allowPattern,
  });

  final bool television;

  /// Whether a pattern can be chosen; defaults to Android phones.
  final bool? allowPattern;

  Future<bool> _verify(
    BuildContext context,
    AppLockController lock,
    String title,
  ) async =>
      await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => AppLockVerifyPage(
            controller: lock,
            title: title,
            television: television,
          ),
        ),
      ) ??
      false;

  Future<void> _setUp(
    BuildContext context,
    AppLockController lock, {
    required bool changing,
  }) async {
    final done = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AppLockSetupPage(
          controller: lock,
          television: television,
          allowPattern:
              allowPattern ?? lockPatternSupported(television: television),
          changing: changing,
        ),
      ),
    );
    if (done == true && context.mounted) {
      showMessage(context, changing ? '应用锁已更新' : '应用锁已开启');
    }
  }

  Future<void> _change(BuildContext context, AppLockController lock) async {
    if (!await _verify(context, lock, _withMethod('验证当前', lock.method))) {
      return;
    }
    if (context.mounted) await _setUp(context, lock, changing: true);
  }

  Future<void> _turnOff(BuildContext context, AppLockController lock) async {
    if (!await _verify(context, lock, '关闭应用锁') || !context.mounted) return;
    await _save(context, '关闭应用锁', lock.disable);
    if (context.mounted && !lock.enabled) showMessage(context, '应用锁已关闭');
  }

  Future<void> _save(
    BuildContext context,
    String operation,
    Future<void> Function() task,
  ) async {
    try {
      await task();
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: operation);
      if (context.mounted) showFailure(context, failure);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lock = ref.watch(appLockProvider);
    return ListenableBuilder(
      listenable: lock,
      builder: (context, _) {
        final enabled = lock.enabled;
        final settings = lock.settings;
        final muted = Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: MaokaiColors.muted);
        return Column(
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('应用锁'),
              subtitle: Text(
                enabled
                    ? (lock.method == LockMethod.pin
                          ? '打开 Maokai 时需要输入 PIN 码'
                          : '打开 Maokai 时需要绘制图案')
                    : '用 PIN 码${allowPattern ?? lockPatternSupported(television: television) ? '或图案' : ''}锁住 Maokai',
              ),
              value: enabled,
              // Stays enabled while the lock is busy, so that a TV remote
              // keeps its place on it; presses meanwhile are ignored.
              onChanged: lock.loading
                  ? null
                  : (value) {
                      if (lock.busy) return;
                      unawaited(
                        value
                            ? _setUp(context, lock, changing: false)
                            : _turnOff(context, lock),
                      );
                    },
            ),
            if (enabled) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(_withMethod('更改', lock.method)),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _change(context, lock),
              ),
              ControlRow(
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('锁定延时'),
                  subtitle: const Text('离开 Maokai 超过这段时间后重新锁定'),
                  trailing: DropdownButton<Duration>(
                    key: const ValueKey('app-lock-delay'),
                    value: settings.delay,
                    onChanged: (value) {
                      if (value == null) return;
                      _save(context, '更新锁定延时', () => lock.setDelay(value));
                    },
                    items: [
                      for (final delay in AppLockSettings.delays)
                        DropdownMenuItem(
                          value: delay,
                          child: Text(_delayLabel(delay)),
                        ),
                    ],
                  ),
                ),
              ),
              if (lock.method == LockMethod.pin)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('输完 PIN 码自动解锁'),
                  subtitle: const Text('关闭后需要按确定'),
                  value: settings.autoUnlock,
                  onChanged: (value) =>
                      _save(context, '更新自动解锁', () => lock.setAutoUnlock(value)),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 4),
                  child: Text(
                    '忘记后无法找回，只能清除 Maokai 的应用数据，'
                    '这会同时退出所有账号。',
                    style: muted,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Confirms the current PIN or pattern before the lock changes.
class AppLockVerifyPage extends StatelessWidget {
  const AppLockVerifyPage({
    super.key,
    required this.controller,
    required this.title,
    required this.television,
  });

  final AppLockController controller;
  final String title;
  final bool television;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => CredentialPrompt(
              controller: controller,
              television: television,
              onAccepted: () => Navigator.of(context).pop(true),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Sets a new PIN or pattern, entered twice.
class AppLockSetupPage extends StatefulWidget {
  const AppLockSetupPage({
    super.key,
    required this.controller,
    required this.television,
    required this.allowPattern,
    this.changing = false,
  });

  final AppLockController controller;
  final bool television;
  final bool allowPattern;
  final bool changing;

  @override
  State<AppLockSetupPage> createState() => _AppLockSetupPageState();
}

class _AppLockSetupPageState extends State<AppLockSetupPage> {
  late LockMethod _method = widget.allowPattern
      ? widget.controller.method
      : LockMethod.pin;
  String? _first;
  String? _message;
  bool _error = false;
  bool _saving = false;

  Future<bool> _submit(String secret) async {
    final first = _first;
    if (first == null) {
      setState(() {
        _first = secret;
        _message = null;
        _error = false;
      });
      return true;
    }
    if (secret != first) {
      setState(() {
        _first = null;
        _message = '两次输入不一致，请重新设置';
        _error = true;
      });
      return false;
    }
    setState(() => _saving = true);
    try {
      await widget.controller.enable(_method, secret);
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '保存应用锁');
      if (mounted) {
        showFailure(context, failure);
        setState(() {
          _saving = false;
          _first = null;
        });
      }
      return false;
    }
    if (mounted) Navigator.of(context).pop(true);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final confirming = _first != null;
    final prompt = switch ((_method, confirming)) {
      (LockMethod.pin, false) => '输入 $minPinLength 到 $maxPinLength 位数字',
      (LockMethod.pin, true) => '再输入一次 PIN 码',
      (LockMethod.pattern, false) => '连接至少 $minPatternDots 个点',
      (LockMethod.pattern, true) => '再绘制一次图案',
    };
    return Scaffold(
      appBar: AppBar(title: Text(widget.changing ? '更改应用锁' : '设置应用锁')),
      body: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.allowPattern && !confirming) ...[
                  SegmentedButton<LockMethod>(
                    segments: const [
                      ButtonSegment(
                        value: LockMethod.pin,
                        label: Text('PIN 码'),
                      ),
                      ButtonSegment(
                        value: LockMethod.pattern,
                        label: Text('图案'),
                      ),
                    ],
                    selected: {_method},
                    onSelectionChanged: (selected) => setState(() {
                      _method = selected.first;
                      _message = null;
                    }),
                  ),
                  const SizedBox(height: 22),
                ],
                Text(prompt, style: theme.textTheme.titleMedium),
                const SizedBox(height: 18),
                LockPad(
                  key: ValueKey('${_method.name}-$confirming'),
                  method: _method,
                  length: _method == LockMethod.pin ? _first?.length : null,
                  enabled: !_saving,
                  television: widget.television,
                  message: _message,
                  error: _error,
                  onSubmit: _submit,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
