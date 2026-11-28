import 'dart:async';

import 'package:flutter/material.dart';

import '../../../controller.dart';
import '../../../data.dart';
import 'agent_logo.dart';
import 'chat_palette.dart';
import 'chat_region.dart';
import 'chat_selections.dart';

class ChatSidebar extends StatefulWidget {
  final ChatController controller;
  final ValueNotifier<DateTime> day;
  final Future<void> Function() project, editWorkspace, connectionSettings;
  final VoidCallback appSettings;
  final Future<void> Function(BuildContext, Json, {Offset? position})
  projectMenu;
  final Future<void> Function(BuildContext, Json) conversationMenu;
  const ChatSidebar({
    super.key,
    required this.controller,
    required this.day,
    required this.project,
    required this.editWorkspace,
    required this.connectionSettings,
    required this.appSettings,
    required this.projectMenu,
    required this.conversationMenu,
  });
  @override
  State<ChatSidebar> createState() => _ChatSidebarState();
}

class _ChatSidebarState extends State<ChatSidebar> {
  ChatController get c => widget.controller;
  bool get _showChat => c.identity != null && !c.agentSelectionRequired;
  ValueNotifier<DateTime> get sidebarDay => widget.day;
  final projectExpansion = <String, bool>{};
  Future<void> project() => widget.project();
  Future<void> editWorkspace() => widget.editWorkspace();
  Future<void> connectionSettings() => widget.connectionSettings();
  void appSettings() => widget.appSettings();
  Future<void> sidebarProjectMenu(
    BuildContext context,
    Json workspace, {
    Offset? position,
  }) => widget.projectMenu(context, workspace, position: position);
  Future<void> sidebarConversationMenu(
    BuildContext context,
    Json conversation,
  ) => widget.conversationMenu(context, conversation);
  @override
  Widget build(BuildContext context) => ChatRegion(
    listenable: c,
    select: () => sidebarSelection(c),
    builder: (context) => Drawer(
      width: (MediaQuery.sizeOf(context).width - 48).clamp(0.0, 360.0),
      backgroundColor: Colors.white,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
              child: Row(
                children: [
                  const Text(
                    'Xon',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '收起侧边栏',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(
                      Icons.chevron_left_rounded,
                      size: 20,
                      color: muted,
                    ),
                  ),
                ],
              ),
            ),
            if (_showChat) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Material(
                  color: const Color(0xff242428),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: ListTile(
                    key: const ValueKey('sidebar-new-conversation'),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    minTileHeight: 44,
                    title: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.add_rounded,
                          size: 20,
                          color: Colors.white,
                        ),
                        SizedBox(width: 8),
                        Text(
                          '新对话',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      unawaited(c.newConversation());
                    },
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: '管理项目',
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            alignment: Alignment.centerLeft,
                            foregroundColor: const Color(0xff242428),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),
                          ),
                          onPressed: () {
                            Navigator.pop(context);
                            unawaited(project());
                          },
                          icon: const Icon(Icons.folder_outlined, size: 18),
                          label: const Text(
                            '项目',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('sidebar-new-project'),
                      tooltip: '新建项目',
                      onPressed:
                          c.online && c.workspaceManagement && !c.sending
                          ? () {
                              Navigator.pop(context);
                              unawaited(editWorkspace());
                            }
                          : null,
                      icon: const Icon(
                        Icons.create_new_folder_outlined,
                        size: 20,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            Expanded(
              child: ValueListenableBuilder<DateTime>(
                valueListenable: sidebarDay,
                builder: (context, day, child) => ListView(
                  padding: const EdgeInsets.only(bottom: 12),
                  children: _showChat ? recentConversations() : const [],
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: ListTile(
                key: const ValueKey('sidebar-connection'),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                minTileHeight: 56,
                minVerticalPadding: 4,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: Icon(
                  c.online ? Icons.computer_rounded : Icons.computer_outlined,
                  size: 22,
                  color: const Color(0xff242428),
                ),
                title: Row(
                  children: [
                    Expanded(
                      child: Text(
                        c.identity == null ? '连接开发主机' : c.computerLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    if (c.identity != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: c.online
                              ? accent
                              : c.connectionFailed
                              ? const Color(0xffa34232)
                              : muted,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        c.connectionLabel,
                        style: TextStyle(
                          fontSize: 10,
                          color: c.online ? accent : muted,
                        ),
                      ),
                    ],
                  ],
                ),
                subtitle: Row(
                  children: [
                    Flexible(
                      flex: 3,
                      child: Text(
                        c.identity?.url.host ?? '连接云服务器或开发机上的 Agent',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, color: muted),
                      ),
                    ),
                    if (c.identity != null) ...[
                      const SizedBox(width: 8),
                      if (c.selectedAgent != null) ...[
                        AgentLogo(provider: c.selectedAgent!, size: 16),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        flex: 4,
                        child: Text(
                          c.selectedAgent == null ? '未选择 Agent' : c.agentName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11, color: muted),
                        ),
                      ),
                    ],
                  ],
                ),
                trailing: const Icon(
                  Icons.chevron_right_rounded,
                  size: 19,
                  color: muted,
                ),
                onTap: () {
                  Navigator.pop(context);
                  connectionSettings();
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: ListTile(
                key: const ValueKey('sidebar-settings'),
                minTileHeight: 48,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: const Icon(
                  Icons.settings_outlined,
                  size: 22,
                  color: Color(0xff242428),
                ),
                title: const Text('设置', style: TextStyle(fontSize: 13)),
                trailing: const Icon(
                  Icons.chevron_right_rounded,
                  size: 19,
                  color: muted,
                ),
                onTap: () {
                  Navigator.pop(context);
                  appSettings();
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
  List<Widget> recentConversations() {
    final groups = <String, List<Json>>{};
    final conversations = [...c.conversations]
      ..sort(
        (a, b) => (b['updatedAt'] as String? ?? b['createdAt'] as String? ?? '')
            .compareTo(
              a['updatedAt'] as String? ?? a['createdAt'] as String? ?? '',
            ),
      );
    for (final conversation in conversations) {
      groups
          .putIfAbsent(conversation['workspaceId'] as String, () => [])
          .add(conversation);
    }
    for (final workspace in c.workspaces) {
      groups.putIfAbsent(workspace['id'] as String, () => []);
    }
    if (groups.isEmpty) {
      return [
        const Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            '暂无项目和对话\n点击「项目」管理，或右侧按钮新建',
            style: TextStyle(color: muted, fontSize: 12, height: 1.7),
          ),
        ),
      ];
    }
    return groups.entries.map((entry) {
      final workspace = c.workspaces
          .where((w) => w['id'] == entry.key)
          .firstOrNull;
      return ListTileTheme.merge(
        minLeadingWidth: 18,
        horizontalTitleGap: 8,
        child: Builder(
          builder: (projectContext) => GestureDetector(
            onLongPressStart: workspace == null
                ? null
                : (details) => sidebarProjectMenu(
                    projectContext,
                    workspace,
                    position: details.globalPosition,
                  ),
            child: ExpansionTile(
              key: PageStorageKey('recent-project:${entry.key}'),
              initiallyExpanded: projectExpansion[entry.key] ?? true,
              onExpansionChanged: (expanded) => setState(() {
                projectExpansion[entry.key] = expanded;
              }),
              shape: const Border(),
              collapsedShape: const Border(),
              tilePadding: const EdgeInsets.only(left: 16, right: 8),
              minTileHeight: 44,
              dense: true,
              leading: Icon(
                projectExpansion[entry.key] ?? true
                    ? Icons.expand_more
                    : Icons.chevron_right_rounded,
                key: ValueKey('project-chevron:${entry.key}'),
                size: 18,
                color: const Color(0xff242428),
              ),
              title: Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      triggerMode: TooltipTriggerMode.manual,
                      message:
                          workspace?['name'] as String? ??
                          '未登记项目 · ${entry.key}',
                      child: Text(
                        workspace?['name'] as String? ?? '未登记项目 · ${entry.key}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              trailing: Text(
                '${entry.value.length}',
                key: ValueKey('project-count:${entry.key}'),
                style: const TextStyle(fontSize: 11, color: muted),
              ),
              children: [
                if (entry.value.isEmpty)
                  const ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.only(left: 40),
                    title: Text(
                      '暂无对话',
                      style: TextStyle(fontSize: 12, color: muted),
                    ),
                  ),
                for (final conversation in entry.value)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 2,
                    ),
                    child: Builder(
                      builder: (rowContext) => ListTile(
                        key: ValueKey(
                          'sidebar-conversation:${conversation['id']}',
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        contentPadding: const EdgeInsets.only(
                          left: 24,
                          right: 4,
                        ),
                        minVerticalPadding: 6,
                        minTileHeight: 48,
                        selected: conversation['id'] == c.conversationId,
                        selectedTileColor: const Color(0xfff0f0f2),
                        selectedColor: const Color(0xff242428),
                        title: Text(
                          conversation['title'] as String,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.4,
                            fontWeight: conversation['id'] == c.conversationId
                                ? FontWeight.w500
                                : FontWeight.w400,
                          ),
                        ),
                        subtitle: switch (conversationRecency(
                          conversation['updatedAt'] as String? ??
                              conversation['createdAt'] as String?,
                          c.serverNow,
                        )) {
                          final String date => Text(
                            date,
                            style: const TextStyle(
                              fontSize: 10,
                              height: 1.6,
                              color: muted,
                            ),
                          ),
                          _ => null,
                        },
                        onLongPress: () =>
                            sidebarConversationMenu(rowContext, conversation),
                        onTap: () {
                          Navigator.pop(context);
                          unawaited(c.select(conversation['id'] as String));
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }).toList();
  }
}

String? conversationRecency(String? value, DateTime now) {
  final parsed = DateTime.tryParse(value ?? '');
  if (parsed == null) return null;
  final date = parsed.toLocal(), today = now.toLocal();
  final days = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime.utc(date.year, date.month, date.day)).inDays;
  final time =
      '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  if (days == 0) return '今天 $time';
  if (days == 1) return '昨天 $time';
  return '${date.year == today.year ? '' : '${date.year}年'}${date.month}月${date.day}日';
}
