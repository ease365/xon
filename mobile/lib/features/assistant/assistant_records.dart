import 'dart:math';

import 'package:flutter/material.dart';

import '../../controller.dart';
import '../../data.dart';

String assistantCallLabel(Json call) => switch (call['kind']) {
  'question' => '任务需要你回答',
  'approval' => '任务需要你确认操作',
  _ => '有任务结果需要告诉你',
};

String _requestId() {
  final random = Random.secure();
  String part(int size) =>
      List.generate(size, (_) => random.nextInt(16).toRadixString(16)).join();
  return '${part(8)}-${part(4)}-4${part(3)}-8${part(3)}-${part(12)}';
}

String _callDetail(Json call, BuildContext context) {
  final deadline = DateTime.tryParse(
    call['interactionExpiresAt'] as String? ?? '',
  );
  final ringUntil = DateTime.tryParse(call['ringUntil'] as String? ?? '');
  final now = DateTime.now();
  return [
    if (call['status'] == 'declined') '已拒接',
    if (call['status'] == 'offered' &&
        ringUntil != null &&
        !ringUntil.isAfter(now))
      '未接来电',
    if (call['status'] != 'handled' && deadline != null)
      deadline.isAfter(now)
          ? '等待至 ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(deadline.toLocal()))}'
          : '原交互已过期',
    if (call['text'] case final String text) text,
  ].join('\n');
}

class AssistantRecords extends StatefulWidget {
  final ChatController controller;
  const AssistantRecords({super.key, required this.controller});

  @override
  State<AssistantRecords> createState() => _AssistantRecordsState();
}

class _AssistantRecordsState extends State<AssistantRecords> {
  ChatController get c => widget.controller;
  late final identity = c.identity;
  late final conversation = c.conversationId;
  late Future<Json> snapshot = c.assistantSnapshot(conversation: conversation);
  final _requests = <String, String>{};
  bool working = false;
  String? failure;

  Future<void> _apply(
    Future<void> Function() operation, {
    bool close = false,
  }) async {
    if (working || identity != c.identity) return;
    setState(() {
      working = true;
      failure = null;
    });
    try {
      await operation();
      if (!mounted) return;
      if (close) {
        Navigator.of(context).pop();
        return;
      }
      setState(
        () => snapshot = c.assistantSnapshot(conversation: conversation),
      );
    } catch (_) {
      if (mounted) setState(() => failure = '操作未确认，请检查电脑连接和任务状态。');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('助手记录'),
      actions: [
        IconButton(
          tooltip: '刷新助手记录',
          onPressed: working
              ? null
              : () => setState(() {
                  snapshot = c.assistantSnapshot(conversation: conversation);
                }),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: SafeArea(
      child: FutureBuilder<Json>(
        future: snapshot,
        builder: (context, value) {
          if (value.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (identity != c.identity) {
            return const Center(child: Text('电脑连接已切换，请重新打开助手记录。'));
          }
          if (!value.hasData) {
            return const Center(child: Text('暂时无法读取记录，请连接电脑后刷新。'));
          }
          final data = value.data!;
          final tasks = (data['tasks'] as List).cast<Json>();
          final calls = (data['calls'] as List).cast<Json>();
          final turns = (data['turns'] as List).cast<Json>();
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (failure != null) Text(failure!),
              const ListTile(title: Text('来电事项 · 所有对话')),
              if (calls.isEmpty) const ListTile(subtitle: Text('暂未来电')),
              for (final call in calls)
                ListTile(
                  title: Text(assistantCallLabel(call)),
                  subtitle: Text(_callDetail(call, context)),
                  trailing: call['status'] == 'handled'
                      ? const Text('已处理')
                      : TextButton(
                          onPressed: working
                              ? null
                              : () => _apply(
                                  () => c.assistantCallAction(
                                    call['id'] as String,
                                    accept: true,
                                  ),
                                  close: true,
                                ),
                          child: const Text('接听'),
                        ),
                ),
              const Divider(),
              const ListTile(title: Text('交代事项')),
              if (conversation != null &&
                  c.conversationId == conversation &&
                  c.activeRun != null &&
                  !tasks.any(
                    (task) =>
                        (task['runIds'] as List).contains(c.activeRun!['id']),
                  ))
                ListTile(
                  title: const Text('当前对话有一项执行'),
                  trailing: TextButton(
                    onPressed: working
                        ? null
                        : () =>
                              _apply(() => c.adoptAssistantRun(conversation!)),
                    child: const Text('交给小助手跟进'),
                  ),
                ),
              if (tasks.isEmpty) const ListTile(subtitle: Text('暂未交代任务')),
              for (final task in tasks)
                ExpansionTile(
                  title: Text(task['instruction'] as String),
                  subtitle: Text(switch (task['status']) {
                    'queued' => '已接单，正在排队',
                    'running' => '执行中',
                    'waiting' => '等待回答或审批',
                    'reviewing' => '正在核对结果',
                    'completed' => '已完成',
                    'failed' => '需要查看结果',
                    'cancelled' => '已停止',
                    _ => '已中断',
                  }),
                  children: [
                    if (task['summary'] case final String summary)
                      ListTile(subtitle: SelectableText(summary)),
                    for (final id in (task['runIds'] as List))
                      ListTile(
                        title: const Text('关联执行'),
                        subtitle: SelectableText(id as String),
                      ),
                    for (final item in (task['answers'] as List).cast<Json>())
                      ListTile(
                        title: Text(
                          item['source'] == 'assistant' ? '小助手代答' : '你的语音回答',
                        ),
                        subtitle: SelectableText(
                          '${(item['answers'] as Map).entries.map((entry) => '${entry.key}\n${entry.value}').join('\n')}\n依据：${item['evidence']}',
                        ),
                      ),
                    if (task['canResume'] == true)
                      TextButton(
                        onPressed: working
                            ? null
                            : () {
                                final id = task['id'] as String;
                                final request = _requests.putIfAbsent(
                                  id,
                                  _requestId,
                                );
                                unawaitedAction(id, request);
                              },
                        child: const Text('核对状态并续办'),
                      ),
                    if (![
                      'failed',
                      'completed',
                      'cancelled',
                    ].contains(task['status']))
                      TextButton(
                        onPressed: working
                            ? null
                            : () => _apply(
                                () => c.assistantTaskAction(
                                  task['id'] as String,
                                  'cancel',
                                ),
                              ),
                        child: const Text('停止事项'),
                      ),
                  ],
                ),
              const Divider(),
              const ListTile(title: Text('助手对话')),
              for (final turn in turns)
                ListTile(
                  title: SelectableText(turn['text'] as String),
                  subtitle: Text(
                    turn['reply'] as String? ??
                        switch (turn['status']) {
                          'received' => '已收到，正在处理',
                          'interrupted' => '处理已中断',
                          _ => '处理失败',
                        },
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );

  void unawaitedAction(String id, String request) {
    _apply(() async {
      await c.assistantTaskAction(id, 'resume', requestId: request);
      _requests.remove(id);
    });
  }
}
