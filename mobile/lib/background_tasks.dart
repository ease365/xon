import 'package:flutter/material.dart';

import 'controller.dart';
import 'data.dart';
import 'features/chat/presentation/chat_palette.dart' show muted;

const _accent = Color(0xff147d64);

int _count(Json background) =>
    background['count'] is int && (background['count'] as int) > 0
    ? background['count'] as int
    : 0;

class BackgroundTaskNotice extends StatelessWidget {
  final ChatController controller;
  const BackgroundTaskNotice({super.key, required this.controller});
  @override
  Widget build(BuildContext context) {
    final c = controller, count = _count(controller.backgroundTasks);
    if (count == 0) return const SizedBox.shrink();
    final live =
        c.taskStateConfirmed && c.backgroundTasks['state'] == 'running';
    return Padding(
      key: const ValueKey('background-task-notice'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('open-background-tasks'),
          borderRadius: BorderRadius.circular(8),
          onTap: () => showBackgroundTasks(context, c),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              children: [
                const Icon(Icons.terminal_rounded, size: 16, color: muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    live
                        ? '有 $count 项后台任务在运行${c.activeRun == null ? '，可继续发送消息' : ''}'
                        : '后台任务状态待确认（上次 $count 项）',
                    style: const TextStyle(fontSize: 11, color: muted),
                  ),
                ),
                const Icon(
                  Icons.chevron_right_rounded,
                  size: 17,
                  color: muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showBackgroundTasks(BuildContext context, ChatController c) {
  FocusManager.instance.primaryFocus?.unfocus(
    disposition: UnfocusDisposition.scope,
  );
  final conversation = c.conversationId;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) => AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final switched = c.conversationId != conversation;
        final background = switched ? <String, dynamic>{} : c.backgroundTasks;
        final count = _count(background);
        final live = c.taskStateConfirmed && background['state'] == 'running';
        final tasks =
            (background['tasks'] is List ? background['tasks'] as List : [])
                .whereType<Map>()
                .map((task) => Map<String, dynamic>.from(task))
                .toList();
        return SizedBox(
          height: MediaQuery.sizeOf(context).height * .65,
          child: SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '后台任务',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              live
                                  ? '正在运行 · $count 项'
                                  : count > 0
                                  ? '状态待确认 · 上次 $count 项'
                                  : '当前没有后台任务',
                              style: const TextStyle(
                                fontSize: 12,
                                color: muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭后台任务',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: count == 0 || tasks.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              switched
                                  ? '当前对话已切换'
                                  : count == 0
                                  ? '当前没有后台任务'
                                  : '暂未收到具体任务名称',
                              style: const TextStyle(color: muted),
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: tasks.length,
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, indent: 56),
                          itemBuilder: (context, index) {
                            final task = tasks[index];
                            return ListTile(
                              leading: Icon(
                                task['kind'] == 'agent'
                                    ? Icons.smart_toy_outlined
                                    : Icons.terminal_rounded,
                                color: muted,
                                size: 21,
                              ),
                              title: Text(
                                task['name'] is String &&
                                        (task['name'] as String).isNotEmpty
                                    ? task['name'] as String
                                    : '后台任务',
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 14),
                              ),
                              subtitle: Text(
                                live ? '运行中' : '状态待确认',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: live ? _accent : muted,
                                ),
                              ),
                            );
                          },
                        ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 12, 20, 20),
                  child: Text(
                    '后台任务独立运行，不影响继续发送消息。',
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
