import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'storage_prompts.dart' show DpadTextField;

class TvFieldEditor extends StatefulWidget {
  const TvFieldEditor({
    super.key,
    required this.label,
    required this.initial,
    required this.hint,
    required this.secret,
    required this.keyboard,
    required this.inputFormatters,
  });

  final String label;
  final String initial;
  final String? hint;
  final bool secret;
  final TextInputType? keyboard;
  final List<TextInputFormatter>? inputFormatters;

  @override
  State<TvFieldEditor> createState() => _TvFieldEditorState();
}

class _TvFieldEditorState extends State<TvFieldEditor> {
  late final _input = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _accept() => Navigator.of(context).pop(_input.text);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.label),
    content: SizedBox(
      width: 440,
      // Once Back hides the keyboard, down reaches 取消 and 完成.
      child: DpadTextField(
        child: TextField(
          controller: _input,
          autofocus: true,
          obscureText: widget.secret,
          enableSuggestions: !widget.secret,
          autocorrect: false,
          keyboardType: widget.keyboard,
          inputFormatters: widget.inputFormatters,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _accept(),
          decoration: InputDecoration(hintText: widget.hint),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _accept, child: const Text('完成')),
    ],
  );
}
