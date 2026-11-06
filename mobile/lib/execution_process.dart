import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import 'answer_markdown.dart';
import 'controller.dart';
import 'data.dart';
import 'execution_timeline.dart';
import 'features/chat/presentation/chat_palette.dart' show muted;

const _accent = Color(0xff147d64);

// Style a short plain-text caption before a list without rewriting the source.
// Fenced and indented code must remain untouched, including while streaming.
String reasoningMarkdown(String text) {
  final lines = text.split('\n');
  String? fence;
  var fenceLength = 0;
  for (var i = 0; i < lines.length; i++) {
    final marker = RegExp(r'^ {0,3}(`{3,}|~{3,})').firstMatch(lines[i]);
    if (marker != null) {
      final value = marker.group(1)!;
      if (fence == null) {
        fence = value[0];
        fenceLength = value.length;
      } else if (value[0] == fence &&
          value.length >= fenceLength &&
          lines[i].substring(marker.end).trim().isEmpty) {
        fence = null;
      }
      continue;
    }
    if (fence != null ||
        lines[i] != lines[i].trimLeft() ||
        RegExp(r'^(?:[-*+] |\d+[.)] )').hasMatch(lines[i]) ||
        !RegExp(r'^[^#>*`~|\[\]<>:\n]{1,40}[:：]$')
            .hasMatch(lines[i].trimRight())) {
      continue;
    }
    var next = i + 1;
    while (next < lines.length && lines[next].trim().isEmpty) {
      next++;
    }
    if (next < lines.length &&
        RegExp(r'^\s*(?:[-*+] |\d+[.)] )').hasMatch(lines[next])) {
      lines[i] = '**${lines[i].trimRight()}**';
    }
  }
  return lines.join('\n');
}

List<Json> processSteps(ChatController c, String run) {
  if (c.executionLoaded.contains(run)) {
    return executionTimeline(c.executionEvents[run] ?? []);
  }
  final events = <Json>[
    for (final b in c.reasoning.where((b) => b['runId'] == run))
      {
        'type': b['complete'] == 1 ? 'reasoning.completed' : 'reasoning.delta',
        'createdAt': b['createdAt'],
        'payload': {
          'messageId': b['messageId'] ?? b['id'],
          'blockIndex': b['blockIndex'] ?? 0,
          'text': b['text'],
        },
      },
    for (final m in c.messages.where(
      (m) => m['runId'] == run && m['role'] == 'assistant',
    ))
      {
        'type': m['complete'] == 1 ? 'message.completed' : 'message.delta',
        'createdAt': m['createdAt'],
        'payload': {'messageId': m['id'], 'text': m['text']},
      },
    ...c.tools.where((e) => e['runId'] == run),
    ...?c.executionEvents[run]?.where(
      (e) => (e['type'] as String).startsWith('model.'),
    ),
  ];
  return executionTimeline(events);
}

String _status(ChatController c, String run, List<Json> steps) {
  if (c.activeRun?['id'] == run) return c.taskStateConfirmed ? '执行中' : '等待同步';
  final state = c.runs.where((r) => r['id'] == run).firstOrNull?['status'];
  return switch (state) {
    'completed' => '已完成',
    'failed' => '执行失败',
    'cancelled' => '已停止',
    'interrupted' => '已中断',
    _ => '已接收',
  };
}

class ExecutionProcessButton extends StatelessWidget {
  final ChatController controller;
  final String conversationId, runId;
  const ExecutionProcessButton({
    super.key,
    required this.controller,
    required this.conversationId,
    required this.runId,
  });
  @override
  Widget build(BuildContext context) {
    final steps = processSteps(controller, runId);
    final cached = controller.executionLoaded.contains(runId) ? null : controller.executionSummaries[runId];
    final models = cached?['models'] as int? ?? steps.where((s) => s['kind'] == 'model').length;
    final tools = cached?['tools'] as int? ?? steps.where((s) => s['kind'] == 'tool').length;
    final count = cached?['steps'] as int? ?? steps.length;
    final summary = [
      if (models > 0) '$models 次模型调用',
      if (tools > 0) '$tools 次工具调用',
      if (models == 0 && tools == 0)
        count == 0 ? '查看详情' : '$count 个片段',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: ValueKey('execution-process:$runId'),
          borderRadius: BorderRadius.circular(10),
          onTap: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            showDragHandle: true,
            backgroundColor: Colors.white,
            clipBehavior: Clip.antiAlias,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            ),
            builder: (_) => ExecutionProcessSheet(
              controller: controller,
              conversationId: conversationId,
              runId: runId,
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
              child: Row(
                children: [
                  const Icon(
                    Icons.account_tree_outlined,
                    size: 17,
                    color: muted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 3,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text(
                          '执行过程',
                          style: TextStyle(fontSize: 13, color: muted),
                        ),
                        Text(
                          summary,
                          style: const TextStyle(fontSize: 11, color: muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  const Icon(
                    Icons.expand_more_rounded,
                    size: 18,
                    color: muted,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ExecutionProcessSheet extends StatefulWidget {
  final ChatController controller;
  final String conversationId, runId;
  const ExecutionProcessSheet({
    super.key,
    required this.controller,
    required this.conversationId,
    required this.runId,
  });
  @override
  State<ExecutionProcessSheet> createState() => _ExecutionProcessSheetState();
}

class _ExecutionProcessSheetState extends State<ExecutionProcessSheet> {
  bool _closing = false;
  @override
  void initState() {
    super.initState();
    // Loading notifies the chat too, so defer it beyond this build frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.controller.loadExecution(widget.runId));
    });
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      if (c.conversationId != widget.conversationId) {
        if (!_closing) {
          _closing = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context);
            }
          });
        }
        return const SizedBox.shrink();
      }
      final steps = processSteps(c, widget.runId);
      final loading = c.executionLoading.contains(widget.runId);
      final notice =
          c.executionErrors[widget.runId] ??
          (!c.executionLoaded.contains(widget.runId) && !loading
              ? '当前显示缓存片段，顺序或内容可能不完整。'
              : !steps.any((s) => s['kind'] == 'model')
              ? '本轮暂无模型请求与返回记录，显示已保存的执行片段。'
              : null);
      return DraggableScrollableSheet(
        expand: false,
        initialChildSize: .78,
        minChildSize: .45,
        maxChildSize: .95,
        snap: true,
        snapSizes: const [.78, .95],
        builder: (context, scroll) => SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 8, 12),
                child: Row(
                  children: [
                    const Icon(
                      Icons.account_tree_outlined,
                      size: 23,
                      color: _accent,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '执行过程',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            '${_status(c, widget.runId, steps)} · ${steps.length} 步 · 按发生顺序',
                            style: const TextStyle(fontSize: 11, color: muted),
                          ),
                        ],
                      ),
                    ),
                    if (loading)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    else if (c.online && c.tracing)
                      IconButton(
                        tooltip: '刷新执行过程',
                        onPressed: () => c.loadExecution(widget.runId),
                        icon: const Icon(Icons.refresh, size: 20),
                      ),
                    IconButton(
                      tooltip: '关闭执行过程',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: Scrollbar(
                  controller: scroll,
                  child: ListView.builder(
                    key: PageStorageKey(
                      'execution-sheet-scroll:${widget.conversationId}:${widget.runId}',
                    ),
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                    itemCount: steps.length + 1,
                    itemBuilder: (context, index) => index == 0
                        ? notice == null
                              ? const SizedBox.shrink()
                              : Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    4,
                                    0,
                                    4,
                                    12,
                                  ),
                                  child: Text(
                                    notice,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: muted,
                                    ),
                                  ),
                                )
                        : _ProcessStep(
                            step: steps[index - 1],
                            index: index,
                            runActive: c.activeRun?['id'] == widget.runId,
                            storage: '${widget.conversationId}:${widget.runId}',
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _ProcessStep extends StatelessWidget {
  final Json step;
  final int index;
  final bool runActive;
  final String storage;
  const _ProcessStep({
    required this.step,
    required this.index,
    required this.runActive,
    required this.storage,
  });
  @override
  Widget build(BuildContext context) {
    final kind = step['kind'];
    final request = step['request'] as Map?;
    final response = step['response'] as Map?;
    final completed = step['complete'] == true;
    final title = switch (kind) {
      'model' => '模型调用',
      'modelError' => '模型请求失败',
      'thinking' => '思考文本',
      'reply' => '回复片段',
      'tool' => '工具调用 · ${step['name'] ?? '工具'}',
      'approval' => '权限审批',
      'question' => '询问用户',
      _ => switch (step['type']) {
        'run.started' => '任务开始',
        'run.completed' => '任务完成',
        'run.failed' => '任务失败',
        'run.cancelled' => '任务已停止',
        'run.interrupted' => '任务已中断',
        _ => '任务状态',
      },
    };
    final status = step['failed'] == true
        ? '执行失败'
        : completed
        ? '已接收'
        : runActive
        ? '进行中'
        : '记录不完整';
    final at = DateTime.tryParse(step['at'] as String? ?? '')?.toLocal();
    final time = at == null
        ? ''
        : ' · ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}:${at.second.toString().padLeft(2, '0')}';
    final preview = kind == 'model'
        ? step['name'] as String? ?? '模型名称未记录'
        : step['text'] as String? ?? '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: const Color(0xffe9e9ec)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: PageStorageKey('execution-step:$storage:${step['id']}'),
            tilePadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 2,
            ),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            title: Text(
              '${index.toString().padLeft(2, '0')} · $title',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '$status$time${preview.isEmpty ? '' : '\n$preview'}',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: muted),
            ),
            children: [
              if (kind == 'thinking' || kind == 'reply')
                MarkdownBody(
                  key: PageStorageKey('execution-text:$storage:${step['id']}'),
                  data: reasoningMarkdown(step['text'] as String? ?? ''),
                  selectable: true,
                  fitContent: false,
                  builders: {
                    'pre': AnswerCodeBuilder(
                      'execution-text:$storage:${step['id']}',
                    ),
                  },
                  imageBuilder: (_, title, alt) => Text(
                    alt ?? title ?? '图片',
                    style: const TextStyle(color: muted),
                  ),
                  styleSheet: MarkdownStyleSheet(
                    p: const TextStyle(fontSize: 14, height: 1.7),
                    code: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                    blockSpacing: 12,
                  ),
                ),
              if (kind == 'model') ...[
                _detail(
                  '请求输入',
                  request?['body'] ?? '请求内容未记录',
                  truncated: request?['bodyTruncated'] == true,
                ),
                _detail(
                  '模型返回',
                  response?['body'] ?? (runActive ? '等待返回记录…' : '返回内容未记录'),
                  truncated: response?['bodyTruncated'] == true,
                ),
                if (response?['usage'] != null)
                  _detail('用量', response!['usage']),
                if (response?['stopReason'] != null)
                  _detail('结束原因', response!['stopReason']),
              ],
              if (kind == 'tool') ...[
                _detail('调用参数', step['input']),
                _detail(
                  '返回结果',
                  step.containsKey('result')
                      ? step['result']
                      : runActive
                      ? '等待结果…'
                      : '结果未记录',
                ),
              ],
              if (kind == 'approval' || kind == 'question') ...[
                _detail('请求', step['input']),
                _detail(
                  '处理结果',
                  step['result'] ?? (runActive ? '等待处理…' : '处理结果未记录'),
                ),
              ],
              if (kind == 'status' || kind == 'modelError')
                _detail('详情', step['input']),
            ],
          ),
        ),
      ),
    );
  }

  Widget _detail(String label, dynamic value, {bool truncated = false}) =>
      SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$label${truncated ? ' · 内容已截断' : ''}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: _accent,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xfff6f6f7),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: AnswerCodeBlock(
                  key: ValueKey(
                    'execution-detail:$storage:${step['id']}:$label',
                  ),
                  storageId: 'execution-detail:$storage:${step['id']}:$label',
                  code: value is String
                      ? value
                      : const JsonEncoder.withIndent('  ').convert(value),
                  language: value is String ? '文本' : 'json',
                ),
              ),
            ],
          ),
        ),
      );
}
