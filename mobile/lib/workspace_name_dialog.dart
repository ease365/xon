import 'package:flutter/material.dart';

import 'data.dart';
import 'features/chat/presentation/chat_palette.dart' show muted;

class WorkspaceNameDialog extends StatefulWidget {
  final String name, path;
  final Future<void> Function(String) onSave;
  const WorkspaceNameDialog({
    super.key,
    required this.name,
    required this.path,
    required this.onSave,
  });
  @override
  State<WorkspaceNameDialog> createState() => _WorkspaceNameDialogState();
}

class _WorkspaceNameDialogState extends State<WorkspaceNameDialog> {
  late final input = TextEditingController(text: widget.name);
  bool saving = false;
  String? error;
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (saving) return;
    final name = input.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty || name.runes.length > 80) {
      setState(() => error = '请输入 1–80 个字符的名称');
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.onSave(name);
      if (mounted) Navigator.pop(context, true);
    } catch (failure) {
      if (mounted) {
        setState(() {
          saving = false;
          error = failure is ApiFailure
              ? failure.toString()
              : '保存结果未确认，请检查连接后重试。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: AlertDialog(
      title: const Text('编辑项目'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('workspace-name-input'),
            controller: input,
            autofocus: true,
            enabled: !saving,
            maxLength: 80,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => save(),
            decoration: InputDecoration(
              labelText: '项目名称',
              errorText: error,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            '项目文件夹',
            style: TextStyle(fontSize: 12, color: muted),
          ),
          const SizedBox(height: 6),
          SelectableText(widget.path, style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 8),
          const Text(
            '仅修改显示名称，文件夹路径保持不变。',
            style: TextStyle(fontSize: 12, color: muted),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: saving ? null : save,
          child: Text(saving ? '保存中…' : '保存'),
        ),
      ],
    ),
  );
}
