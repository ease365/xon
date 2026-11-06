import 'dart:async';

import 'package:flutter/material.dart';

import 'history_sync_controller.dart';
import '../chat/presentation/chat_palette.dart' show muted;

class HistorySyncSheet extends StatefulWidget {
  final HistorySyncController controller;
  final String workspaceId, workspaceName;
  const HistorySyncSheet({
    super.key,
    required this.controller,
    required this.workspaceId,
    required this.workspaceName,
  });
  @override
  State<HistorySyncSheet> createState() => _HistorySyncSheetState();
}

class _HistorySyncSheetState extends State<HistorySyncSheet> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.controller.start(widget.workspaceId));
  }

  @override
  void dispose() {
    widget.controller.stopWatching();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller, job = c.job;
      final status = job?['status'];
      final label = c.error != null
          ? '同步状态待确认'
          : c.loading
          ? '正在准备同步'
          : switch (status) {
              'completed' => '同步完成',
              'cancelled' => '同步已取消',
              'interrupted' => '同步已中断',
              'failed' => '同步失败',
              _ => '正在同步历史',
            };
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '同步历史对话',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭历史同步',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Text(
                widget.workspaceName,
                style: const TextStyle(color: muted),
              ),
              const SizedBox(height: 20),
              if ((c.active || c.loading) && c.error == null)
                const Padding(
                  padding: EdgeInsets.only(bottom: 16),
                  child: LinearProgressIndicator(),
                ),
              Text(
                label,
                key: const ValueKey('history-sync-status'),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (job != null) ...[
                const SizedBox(height: 12),
                Text('已处理 ${job['processed'] ?? 0} / ${job['found'] ?? 0} 个会话'),
                const SizedBox(height: 8),
                Text(
                  '新增 ${job['added'] ?? 0} · 更新 ${job['updated'] ?? 0} · 跳过 ${job['skipped'] ?? 0} · 失败 ${job['failed'] ?? 0}',
                ),
                if ((job['issues'] as List? ?? []).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      (job['issues'] as List)
                          .map(
                            (issue) =>
                                historyIssue(issue['reason'] as String? ?? ''),
                          )
                          .toSet()
                          .join('\n'),
                      style: const TextStyle(color: muted),
                    ),
                  ),
              ],
              if (c.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    c.error!,
                    style: const TextStyle(color: Color(0xffa34232)),
                  ),
                ),
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  if (c.active)
                    TextButton(onPressed: c.cancel, child: const Text('取消同步')),
                  if (c.error != null ||
                      const [
                        'failed',
                        'interrupted',
                        'cancelled',
                      ].contains(status))
                    FilledButton(
                      onPressed: c.loading
                          ? null
                          : () => c.start(widget.workspaceId),
                      child: const Text('重试'),
                    ),
                  if (!c.active && !c.loading)
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('关闭'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

String historyIssue(String reason) => switch (reason) {
  'history_conflict' || 'history_changed' => '部分会话的原生历史发生变化，已保留现有内容。',
  'history_link_pending' => '部分已有会话暂时无法可靠对齐，已跳过以避免重复。',
  'history_busy' => '正在执行的会话已跳过，结束后可再次同步。',
  'history_project_mismatch' => '不属于当前项目的会话已跳过。',
  'history_missing' => '部分原生会话已不存在，已有内容保留。',
  'history_too_large' => '部分会话记录过大，本次未导入。',
  'history_invalid' => '部分历史格式无法读取，其他会话继续同步。',
  _ => '部分会话读取失败，请检查电脑上的 Agent 后重试。',
};
