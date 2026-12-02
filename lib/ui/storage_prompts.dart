import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../storage/storage_client.dart';
import '../storage/storage_models.dart';
import 'theme.dart';

/// Asks in dialogs over this page for what a share needs while it is
/// browsed or played. The page must be in the navigator; a dialog shown
/// while the player is open appears over the player.
mixin StoragePromptDialogs<T extends StatefulWidget> on State<T>
    implements StoragePrompts {
  @override
  Future<String?> folderPassword(String folder, {required bool wrong}) =>
      _ask(this, (_) => FolderPasswordDialog(folder: folder, wrong: wrong));

  @override
  Future<String?> otpCode({required bool wrong}) => askOtpCode(this, wrong);
}

/// Asks over the page of [state] for a two-step verification code.
Future<String?> askOtpCode(State state, bool wrong) =>
    _ask(state, (_) => OtpCodeDialog(wrong: wrong));

Future<String?> _ask(State state, WidgetBuilder dialog) async {
  // A share can ask while the page is still building, e.g. right as a
  // connection test opens; dialogs open after that frame.
  if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
    await SchedulerBinding.instance.endOfFrame;
  }
  if (!state.mounted) return null;
  return showDialog<String>(context: state.context, builder: dialog);
}

/// Asks for the 6-digit code of an authenticator app. Pops the code, or
/// null. The code is only used for this sign-in.
class OtpCodeDialog extends StatefulWidget {
  const OtpCodeDialog({super.key, required this.wrong});

  /// Whether the last code was refused.
  final bool wrong;

  @override
  State<OtpCodeDialog> createState() => _OtpCodeDialogState();
}

class _OtpCodeDialogState extends State<OtpCodeDialog> {
  static const _length = 6;
  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  bool get _complete => _input.text.length == _length;

  void _accept() {
    if (_complete) Navigator.of(context).pop(_input.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('两步验证'),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('这个 AList 账号开启了两步验证，请输入身份验证器中的 6 位验证码。'),
          const SizedBox(height: 12),
          DpadTextField(
            child: TextField(
              controller: _input,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(_length),
              ],
              enableSuggestions: false,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _accept(),
              decoration: InputDecoration(
                labelText: '验证码',
                errorText: widget.wrong ? '验证码不正确或已过期，请重新输入' : null,
              ),
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            '验证码只用于这次登录，不会保存。',
            style: TextStyle(color: MaokaiColors.muted, fontSize: 12),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _complete ? _accept : null,
        child: const Text('确定'),
      ),
    ],
  );
}

/// Asks for the access password of [folder]. Pops the password, or null.
class FolderPasswordDialog extends StatefulWidget {
  const FolderPasswordDialog({
    super.key,
    required this.folder,
    required this.wrong,
  });

  final String folder;

  /// Whether the last password was refused.
  final bool wrong;

  @override
  State<FolderPasswordDialog> createState() => _FolderPasswordDialogState();
}

class _FolderPasswordDialogState extends State<FolderPasswordDialog> {
  final _input = TextEditingController();
  bool _reveal = false;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _accept() {
    if (_input.text.isEmpty) return;
    Navigator.of(context).pop(_input.text);
  }

  @override
  Widget build(BuildContext context) {
    final name = storageSegments(widget.folder).lastOrNull;
    return AlertDialog(
      title: const Text('访问密码'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(name == null ? '根目录设置了访问密码。' : '“$name”设置了访问密码。'),
            const SizedBox(height: 12),
            DpadTextField(
              child: TextField(
                controller: _input,
                autofocus: true,
                obscureText: !_reveal,
                enableSuggestions: false,
                autocorrect: false,
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _accept(),
                decoration: InputDecoration(
                  labelText: '密码',
                  errorText: widget.wrong ? '密码不正确，请重新输入' : null,
                  suffixIcon: IconButton(
                    tooltip: _reveal ? '隐藏密码' : '显示密码',
                    onPressed: () => setState(() => _reveal = !_reveal),
                    icon: Icon(
                      _reveal
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              '密码加密保存在本机，可在编辑网络存储时忘记。',
              style: TextStyle(color: MaokaiColors.muted, fontSize: 12),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _input.text.isEmpty ? null : _accept,
          child: const Text('确定'),
        ),
      ],
    );
  }
}

/// Lets the remote's up and down keys leave a one-line text field, so the
/// buttons below it stay reachable on TV.
class DpadTextField extends StatelessWidget {
  const DpadTextField({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Shortcuts(
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(
        TraversalDirection.up,
        ignoreTextFields: false,
      ),
      SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(
        TraversalDirection.down,
        ignoreTextFields: false,
      ),
    },
    child: child,
  );
}
