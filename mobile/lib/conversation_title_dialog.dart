import 'dart:math';

import 'package:flutter/material.dart';

import 'data.dart';
import 'features/chat/presentation/chat_palette.dart' show muted;

class ConversationTitleDialog extends StatefulWidget {
  final String title;
  final Future<void> Function(String title) onSave;
  final Future<String> Function(String requestId)? onGenerate;
  final bool generationEnabled;
  const ConversationTitleDialog({
    super.key,
    required this.title,
    required this.onSave,
    this.onGenerate,
    this.generationEnabled = true,
  });

  @override
  State<ConversationTitleDialog> createState() =>
      _ConversationTitleDialogState();
}

class _ConversationTitleDialogState extends State<ConversationTitleDialog> {
  late final input = TextEditingController(text: widget.title);
  bool saving = false;
  bool generating = false;
  int editVersion = 0;
  String? error, note, requestId;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (saving) return;
    final title = input.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (title.isEmpty || title.runes.length > 80) {
      setState(() => error = '请输入 1–80 个字符的名称');
      return;
    }
    editVersion++;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.onSave(title);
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

  Future<void> generate() async {
    if (generating ||
        saving ||
        widget.onGenerate == null ||
        !widget.generationEnabled) {
      return;
    }
    final random = Random.secure();
    requestId ??= List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final version = editVersion;
    setState(() {
      generating = true;
      error = null;
      note = null;
    });
    try {
      final title = await widget.onGenerate!(requestId!);
      if (!mounted) return;
      requestId = null;
      setState(() {
        if (version == editVersion) {
          input.value = TextEditingValue(
            text: title,
            selection: TextSelection.collapsed(offset: title.length),
          );
          note = '已生成，可继续修改，保存后生效。';
        } else {
          note = '已保留你刚输入的名称，可再次生成。';
        }
      });
    } catch (failure) {
      if (!mounted) return;
      // A transport timeout may hide a successful result: reuse the same ID.
      if (failure is ApiFailure) requestId = null;
      setState(
        () => error = failure is ApiFailure
            ? failure.toString()
            : '生成结果未确认，请重试，或手动修改名称。',
      );
    } finally {
      if (mounted) setState(() => generating = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      scrollable: true,
      title: const Text('重命名对话'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('conversation-title-input'),
            controller: input,
            autofocus: true,
            enabled: !saving,
            minLines: 1,
            maxLines: 3,
            maxLength: 80,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => save(),
            onChanged: (_) => editVersion++,
            decoration: InputDecoration(
              hintText: '输入对话名称',
              errorText: error,
              errorMaxLines: 3,
            ),
          ),
          if (widget.onGenerate != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('generate-conversation-title'),
                onPressed: !saving && !generating && widget.generationEnabled
                    ? generate
                    : null,
                icon: generating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome_outlined, size: 18),
                label: Text(
                  generating
                      ? '生成中…'
                      : requestId != null
                      ? '重试生成'
                      : 'AI 生成',
                ),
              ),
            ),
            Text(
              note ?? '参考最初提问和最近几轮对话，生成后由你保存。',
              style: const TextStyle(
                fontSize: 12,
                height: 1.5,
                color: muted,
              ),
            ),
          ],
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
