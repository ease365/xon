import 'dart:async';

import 'package:flutter/material.dart';

import 'features/chat/conversation_runs.dart' show activeStatuses;
import 'data.dart';
import 'file_changes.dart';
import 'features/chat/presentation/chat_palette.dart' show muted;

String taskDuration(Duration value) {
  final seconds = value.inSeconds < 0 ? 0 : value.inSeconds;
  if (seconds < 60) return '$seconds秒';
  if (seconds < 3600) return '${seconds ~/ 60}分${seconds % 60}秒';
  return '${seconds ~/ 3600}小时${seconds % 3600 ~/ 60}分';
}

String taskFailure(Json run) => switch (run['failureReason'] ?? run['error']) {
  'host_restarted' => '电脑端服务已重启，这轮任务已中断。已有内容可能不完整，任务不会自动重新执行；无法确定准确的中断时间。',
  'workspace_path_changed' => '项目目录发生变化，任务无法继续。请检查电脑上的项目目录。',
  'session_mismatch' => '电脑端会话与当前对话不一致，任务已停止。',
  'history_changed' ||
  'history_conflict' ||
  'history_link_pending' => '电脑上的原生历史已变化，请先同步历史；本次未提交模型。',
  'history_missing' => '原生会话已不存在，本次未提交模型。已导入的历史仍可查看。',
  'history_project_mismatch' => '原生会话不属于当前项目，本次未提交模型。',
  'agent_session_busy' => '该原生会话仍有其他配对设备管理的后台任务。请先在原设备处理，再继续发送。',
  'invalid_cli_output' => '电脑端返回的数据无法解析，任务未正常完成。',
  'claude_budget_exceeded' => 'Claude Code 已达到本次执行的费用预算上限，任务已停止。已有文件改动会保留。',
  'claude_turn_limit_exceeded' => 'Claude Code 已达到执行轮次上限，任务已停止。已有文件改动会保留。',
  'claude_run_failed' => 'Claude Code 执行失败，电脑端未提供可识别的具体原因。已有内容可能不完整。',
  'pi_run_failed' => 'Pi 未正常完成本轮任务，已有内容可能不完整。请检查电脑上的模型和登录状态。',
  'trae_run_failed' => 'TRAE 未正常完成本轮任务。请检查电脑上的 TRAE CLI 和模型状态。',
  'agent_login_required' => '请在电脑端登录当前 Agent CLI，再继续发送。',
  'agent_permission_mismatch' => '电脑端 Agent 的权限模式与本轮请求不一致，任务已停止。',
  'pi_permission_bridge_unavailable' =>
    'Pi 的工具确认连接未就绪，本轮未提交模型。请检查电脑端的 Pi 版本与扩展加载。',
  _ => '电脑端任务未正常完成，已有内容可能不完整。可以检查结果后继续提问。',
};

// Only run terminal states establish completion. Text blocks and silence do not.
({String title, String? detail, IconData icon, Color color}) taskPresentation(
  Json run, {
  required bool confirmed,
  required DateTime now,
  String? toolName,
}) {
  final status = run['status'];
  final active = activeStatuses.contains(status);
  if (active && !confirmed) {
    return (
      title: '连接中断，任务状态待确认',
      detail: '重新连接后确认电脑端状态',
      icon: Icons.cloud_off_outlined,
      color: muted,
    );
  }
  final start = DateTime.tryParse(run['createdAt'] as String? ?? '');
  final end = DateTime.tryParse(run['endedAt'] as String? ?? '');
  final elapsed = start == null || (!active && end == null)
      ? ''
      : ' · ${active ? '已用时' : '用时'} ${taskDuration((active ? now : end!).difference(start))}';
  final progress =
      run['lastActivityType'] == 'run.progress' && run['progress'] is Map
      ? run['progress'] as Map
      : const {};
  final waitingBackground =
      status == 'running' && progress['phase'] == 'waiting_background';
  final (label, icon, color) = switch (status) {
    'completed' => ('已完成', Icons.check_circle_outline, const Color(0xff147d64)),
    'failed' => ('执行失败', Icons.error_outline, const Color(0xffa34232)),
    'interrupted' => (
      '已中断',
      Icons.warning_amber_rounded,
      const Color(0xff9a6600),
    ),
    'cancelled' => ('已停止', Icons.stop_circle_outlined, muted),
    'waiting_approval' => (
      '等待你批准操作',
      Icons.shield_outlined,
      const Color(0xff9a6600),
    ),
    'waiting_input' => (
      '等待你回答',
      Icons.chat_bubble_outline,
      const Color(0xff9a6600),
    ),
    'cancelling' => ('正在停止', Icons.stop_circle_outlined, muted),
    _ => (waitingBackground ? '等待后台任务' : '执行中', Icons.autorenew, muted),
  };
  String? detail;
  if (active) {
    final phase = switch (status) {
      'queued' => '等待启动',
      'starting' => '正在启动 Agent',
      'waiting_approval' => '请在下方选择允许或拒绝',
      'waiting_input' => '请回答下方的问题',
      'cancelling' => '正在等待电脑确认停止',
      _ => switch (run['lastActivityType']) {
        'run.progress' => switch (progress['phase']) {
          'waiting_background' =>
            '本轮回复已结束，仍有后台任务运行${progress['backgroundTasks'] is int && (progress['backgroundTasks'] as int) > 0 ? '（${progress['backgroundTasks']} 项）' : ''}',
          'finalizing' => '正在等待电脑确认任务结果',
          _ => '正在继续处理任务',
        },
        'message.completed' => '本段回复已结束，等待任务后续进展',
        'reasoning.delta' => '正在思考',
        'message.delta' => '正在生成回复',
        'tool.started' => switch (toolName) {
          'Bash' => '正在执行命令',
          'Read' => '正在读取文件',
          'Write' => '正在写入文件',
          'Edit' => '正在修改文件',
          'Glob' || 'Grep' => '正在搜索项目',
          _ => '正在执行工具',
        },
        _ => '等待下一步进展',
      },
    };
    final last = DateTime.tryParse(run['lastActivityAt'] as String? ?? '');
    detail = phase;
    if (last != null) {
      final age = now.difference(last);
      detail += ' · 最近进展：${age.inSeconds < 1 ? '刚刚' : '${taskDuration(age)}前'}';
    }
  } else if (status == 'failed' || status == 'interrupted') {
    detail = taskFailure(run);
  }
  return (title: '$label$elapsed', detail: detail, icon: icon, color: color);
}

class RunStatusBar extends StatefulWidget {
  final Json run;
  final bool confirmed, compact;
  final DateTime Function() now;
  final String? toolName;
  final Widget? actions;
  final Future<String> Function(int)? loadFileDiff;
  const RunStatusBar({
    super.key,
    required this.run,
    required this.confirmed,
    required this.now,
    this.toolName,
    this.compact = false,
    this.actions,
    this.loadFileDiff,
  });
  @override
  State<RunStatusBar> createState() => _RunStatusBarState();
}

class _RunStatusBarState extends State<RunStatusBar> {
  Timer? _timer;
  void syncTimer() {
    final ticking =
        widget.confirmed && activeStatuses.contains(widget.run['status']);
    if (!ticking) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    syncTimer();
  }

  @override
  void didUpdateWidget(covariant RunStatusBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    syncTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = taskPresentation(
      widget.run,
      confirmed: widget.confirmed,
      now: widget.now(),
      toolName: widget.toolName,
    );
    final failure = const {
      'failed',
      'interrupted',
    }.contains(widget.run['status']);
    final changes =
        widget.run['fileChanges'] is Map &&
            !activeStatuses.contains(widget.run['status'])
        ? Map<String, dynamic>.from(widget.run['fileChanges'] as Map)
        : null;
    final active = activeStatuses.contains(widget.run['status']);
    final attention = active || failure;
    final integrated = widget.actions != null && !active;
    final result = Material(
      key: ValueKey('task-result:${widget.run['id']}'),
      color: failure || (attention && !widget.compact)
          ? p.color.withValues(alpha: .06)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: failure
            ? () => showRunDetails(
                context,
                widget.run,
                changes,
                true,
                loadFileDiff: widget.loadFileDiff,
              )
            : null,
        child: Padding(
          padding: failure || (attention && !widget.compact)
              ? const EdgeInsets.all(12)
              : const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
          child: Row(
            mainAxisSize: integrated && !failure
                ? MainAxisSize.min
                : MainAxisSize.max,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(p.icon, color: p.color, size: 17),
              const SizedBox(width: 8),
              Flexible(
                fit: integrated && !failure ? FlexFit.loose : FlexFit.tight,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.title,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: attention ? p.color : muted,
                        fontWeight: attention
                            ? FontWeight.w500
                            : FontWeight.w400,
                      ),
                    ),
                    if (p.detail != null)
                      Text(
                        p.detail!,
                        maxLines: failure ? 2 : null,
                        overflow: failure
                            ? TextOverflow.ellipsis
                            : TextOverflow.clip,
                        style: const TextStyle(
                          fontSize: 11,
                          height: 1.5,
                          color: muted,
                        ),
                      ),
                  ],
                ),
              ),
              if (failure) ...[
                const SizedBox(width: 6),
                Icon(Icons.chevron_right_rounded, color: p.color, size: 18),
              ],
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: integrated
          ? EdgeInsets.zero
          : widget.compact
          ? const EdgeInsets.fromLTRB(20, 3, 20, 5)
          : const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (integrated && failure) ...[
            Align(alignment: Alignment.centerLeft, child: widget.actions!),
            const SizedBox(height: 6),
            result,
          ] else if (integrated)
            LayoutBuilder(
              builder: (context, constraints) => Wrap(
                key: ValueKey('answer-footer:${widget.run['id']}'),
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 2,
                children: [
                  widget.actions!,
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                    child: result,
                  ),
                ],
              ),
            )
          else
            result,
          if (changes != null &&
              (changes['state'] != 'available' || changes['total'] != 0)) ...[
            const SizedBox(height: 8),
            FileChangesSummary(
              key: ValueKey('file-changes-summary:${widget.run['id']}'),
              changes: changes,
              onTap: () => showRunDetails(
                context,
                widget.run,
                changes,
                failure,
                loadFileDiff: widget.loadFileDiff,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

void showRunDetails(
  BuildContext context,
  Json run,
  Json? changes,
  bool failure, {
  Future<String> Function(int)? loadFileDiff,
}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: Colors.white,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: .7,
      minChildSize: .35,
      maxChildSize: .95,
      builder: (context, scroll) => SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 8, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      failure
                          ? run['status'] == 'failed'
                                ? '执行失败'
                                : '任务已中断'
                          : '本轮文件变化',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭任务详情',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
                children: [
                  if (failure)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(taskFailure(run)),
                    ),
                  if (changes != null)
                    FileChangesDetails(
                      changes: changes,
                      storageId: run['id'] as String? ?? '',
                      loadFileDiff: loadFileDiff,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
