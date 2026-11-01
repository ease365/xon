import 'dart:async';

import 'package:flutter/material.dart';

import '../../../data.dart';
import 'chat_palette.dart';
import '../../../speech.dart';

String toolLabel(String name) => switch (name) {
  'Bash' => '执行命令',
  'Write' => '写入文件',
  'Edit' => '修改文件',
  'Read' => '读取文件',
  'List' => '列出目录',
  'Glob' || 'Grep' => '搜索项目',
  'AskUserQuestion' => '等待你的回答',
  _ => name,
};
String toolDetail(Json input) =>
    (input['command'] ?? input['file_path'] ?? input['pattern'] ?? '')
        .toString();

class InteractionCard extends StatefulWidget {
  final Json interaction;
  final bool enabled;
  final Future<void> Function(Json, bool, [Map<String, String>?]) onRespond;
  final Future<void> Function(Json, String)? onRemember;
  final SpeechController? voice;
  final ServerIdentity? identity;
  final Map<String, String> spokenAnswers;
  const InteractionCard({
    super.key,
    required this.interaction,
    required this.onRespond,
    this.onRemember,
    this.enabled = true,
    this.voice,
    this.identity,
    this.spokenAnswers = const {},
  });
  @override
  State<InteractionCard> createState() => _InteractionCardState();
}

class _InteractionCardState extends State<InteractionCard> {
  final answers = <String, String>{};
  bool submitting = false;
  String? dictatingQuestion;
  final fields = <String, TextEditingController>{};
  @override
  void initState() {
    super.initState();
    answers.addAll(widget.spokenAnswers);
  }

  @override
  void didUpdateWidget(covariant InteractionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    for (final entry in widget.spokenAnswers.entries) {
      if (oldWidget.spokenAnswers[entry.key] != entry.value) {
        answers[entry.key] = entry.value;
        fields[entry.key]?.text = entry.value;
      }
    }
  }

  @override
  void dispose() {
    if (dictatingQuestion != null) unawaited(widget.voice?.cancel());
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> answer(bool allow, [String? remember]) async {
    setState(() => submitting = true);
    if (remember != null) {
      await widget.onRemember!(widget.interaction, remember);
    } else {
      await widget.onRespond(
        widget.interaction,
        allow,
        allow && widget.interaction['kind'] == 'question' ? answers : null,
      );
    }
    if (mounted) setState(() => submitting = false);
  }

  @override
  Widget build(BuildContext context) {
    final question = widget.interaction['kind'] == 'question',
        enabled = widget.enabled && !submitting;
    final input = widget.interaction['input'] as Json;
    final questions = question ? input['questions'] as List : [];
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xfff4f9f7),
        border: Border.all(color: const Color(0xffdceae3)),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                question ? Icons.chat_outlined : Icons.shield_outlined,
                size: 18,
                color: accent,
              ),
              const SizedBox(width: 8),
              Text(
                question ? '需要你的回答' : '需要你的允许',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (question && widget.voice != null)
            TextButton.icon(
              icon: const Icon(Icons.volume_up_outlined, size: 18),
              label: const Text('播报问题'),
              onPressed:
                  enabled && !widget.voice!.busy && widget.identity != null
                  ? () => widget.voice!.speak(
                      widget.identity!,
                      questions.map((q) => q['question'] as String).join('。'),
                    )
                  : null,
            ),
          if (!question) ...[
            Text(
              toolLabel(widget.interaction['toolName'] as String),
              style: const TextStyle(fontSize: 13, color: muted),
            ),
            const SizedBox(height: 7),
            SelectableText(
              toolDetail(input),
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 13,
                height: 1.5,
              ),
            ),
            if (input['content'] is String || input['new_string'] is String)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('查看修改内容', style: TextStyle(fontSize: 13)),
                children: [
                  SelectableText(
                    input['content'] as String? ??
                        '修改前：\n${input['old_string'] ?? ''}\n\n修改后：\n${input['new_string'] ?? ''}',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
          ],
          for (final raw in questions)
            ...questionWidgets(Map<String, dynamic>.from(raw as Map)),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: enabled ? () => answer(false) : null,
                child: const Text('拒绝'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed:
                    enabled &&
                        (!question ||
                            (dictatingQuestion == null &&
                                questions.every(
                                  (q) =>
                                      answers[q['question']]
                                          ?.trim()
                                          .isNotEmpty ==
                                      true,
                                )))
                    ? () => answer(true)
                    : null,
                style: FilledButton.styleFrom(backgroundColor: accent),
                child: Text(question ? '提交回答' : '允许本次'),
              ),
            ],
          ),
          if (!question && widget.onRemember != null)
            for (final option
                in (widget.interaction['permissionOptions'] as List? ??
                    [])) ...[
              const SizedBox(height: 12),
              const Text(
                '在当前对话内允许以下规则：',
                style: TextStyle(fontSize: 12, color: muted),
              ),
              const SizedBox(height: 6),
              SelectableText(
                option['label'] as String,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
              TextButton(
                onPressed: enabled
                    ? () => answer(true, option['id'] as String)
                    : null,
                child: const Text('允许并在当前对话记住'),
              ),
            ],
        ],
      ),
    );
  }

  List<Widget> questionWidgets(Json question) {
    final text = question['question'] as String,
        multiple = question['multiSelect'] == true;
    return [
      Text(text, style: const TextStyle(height: 1.5)),
      const SizedBox(height: 8),
      Wrap(
        spacing: 7,
        runSpacing: 4,
        children: (question['options'] as List).map((option) {
          final label = option['label'] as String,
              selected = (answers[text] ?? '')
                  .split(', ')
                  .contains(option['label']);
          return ChoiceChip(
            label: Text(label),
            selected: selected,
            onSelected: widget.enabled && !submitting
                ? (value) => setState(() {
                    if (!multiple) {
                      answers[text] = value ? label : '';
                      return;
                    }
                    final items = (answers[text] ?? '')
                        .split(', ')
                        .where((e) => e.isNotEmpty)
                        .toSet();
                    if (value) {
                      items.add(label);
                    } else {
                      items.remove(label);
                    }
                    answers[text] = items.join(', ');
                  })
                : null,
          );
        }).toList(),
      ),
      TextField(
        controller: fields.putIfAbsent(
          text,
          () => TextEditingController(text: answers[text]),
        ),
        enabled: widget.enabled && !submitting,
        readOnly: dictatingQuestion == text,
        onChanged: (value) => setState(() => answers[text] = value),
        decoration: InputDecoration(
          hintText: '或输入自己的回答',
          hintStyle: const TextStyle(fontSize: 13, color: muted),
          suffixIcon: widget.voice == null
              ? null
              : IconButton(
                  tooltip: dictatingQuestion == text && widget.voice!.recording
                      ? '结束回答录音'
                      : '语音回答',
                  icon: Icon(
                    dictatingQuestion == text
                        ? Icons.stop_circle_outlined
                        : Icons.mic_none,
                    size: 21,
                  ),
                  onPressed:
                      widget.enabled &&
                          !submitting &&
                          widget.identity != null &&
                          (!widget.voice!.busy ||
                              (dictatingQuestion == text &&
                                  widget.voice!.recording))
                      ? () async {
                          if (dictatingQuestion == text) {
                            await widget.voice!.finishRecording();
                            return;
                          }
                          setState(() => dictatingQuestion = text);
                          final result = await widget.voice!.dictate(
                            widget.identity!,
                          );
                          if (!mounted) return;
                          setState(() {
                            dictatingQuestion = null;
                            if (result != null) {
                              answers[text] = result;
                              fields[text]!.text = result;
                            }
                          });
                        }
                      : null,
                ),
        ),
      ),
      const SizedBox(height: 12),
    ];
  }
}
