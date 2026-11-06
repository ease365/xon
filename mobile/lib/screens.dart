import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'connection_diagnostics_screen.dart';
import 'data.dart';
import 'settings_screens.dart';
import 'workspace_screen.dart';
import 'answer_markdown.dart';
import 'conversation_title_dialog.dart';
import 'action_menu.dart';
import 'workspace_name_dialog.dart';
import 'features/chat/presentation/agent_picker.dart';
import 'features/projects/history_sync_sheet.dart';

import 'features/chat/presentation/chat_header.dart';
import 'features/chat/presentation/chat_sidebar.dart';
import 'features/chat/presentation/chat_timeline.dart';
import 'features/chat/presentation/chat_composer.dart';
import 'features/chat/presentation/chat_reading_state.dart';
import 'features/chat/presentation/chat_palette.dart';
import 'features/chat/presentation/chat_region.dart';
import 'features/voice/presentation/voice_page.dart';
import 'features/chat/presentation/pairing_screens.dart';
export 'features/chat/presentation/pairing_screens.dart';
export 'features/chat/presentation/interaction_card.dart';
export 'features/chat/presentation/chat_sidebar.dart' show conversationRecency;
export 'features/chat/presentation/chat_palette.dart';

class ChatScreen extends StatefulWidget {
  final ChatController controller;
  const ChatScreen({super.key, required this.controller});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  ChatController get c => widget.controller;
  final reading = ChatReadingState();
  late final ValueNotifier<DateTime> sidebarDay;
  DateTime sidebarCalendarDay() {
    final now = c.serverNow.toLocal();
    return DateTime.utc(now.year, now.month, now.day);
  }

  bool screenAwake = false;
  static const device = MethodChannel('xon/device');
  void keepVoiceScreenAwake(bool active) {
    if (screenAwake == active) return;
    screenAwake = active;
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(
        device
            .invokeMethod<void>('setKeepScreenOn', active)
            .catchError((Object _) {}),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    sidebarDay = ValueNotifier(sidebarCalendarDay());
    WidgetsBinding.instance.addObserver(this);
    c.addListener(changed);
    keepVoiceScreenAwake(c.dialogueActive || c.voiceStarting);
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != c) {
      oldWidget.controller.removeListener(changed);
      c.addListener(changed);
      reading.reset();
      keepVoiceScreenAwake(c.dialogueActive || c.voiceStarting);
    }
  }

  void changed() {
    keepVoiceScreenAwake(c.dialogueActive || c.voiceStarting);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(c.foreground(true));
    }
    if (state == AppLifecycleState.paused) {
      unawaited(c.foreground(false));
    }
  }

  @override
  void dispose() {
    keepVoiceScreenAwake(false);
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(changed);
    reading.dispose();
    sidebarDay.dispose();
    super.dispose();
  }

  Future<void> pair() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '连接电脑',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              const Text('在电脑上生成配对信息，连接同一局域网。', style: TextStyle(color: muted)),
              const SizedBox(height: 20),
              ListTile(
                leading: const Icon(Icons.qr_code_scanner_rounded),
                title: const Text('扫描配对二维码'),
                onTap: () => Navigator.pop(context, 'scan'),
              ),
              ListTile(
                leading: const Icon(Icons.content_paste_rounded),
                title: const Text('粘贴配对信息'),
                onTap: () => Navigator.pop(context, 'paste'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    String? payload;
    if (action == 'scan') {
      payload = await Navigator.push<String>(
        context,
        MaterialPageRoute(builder: (_) => const ScanScreen()),
      );
    } else {
      payload = await showDialog<String>(
        context: context,
        builder: (_) => const PairDialog(),
      );
    }
    if (!mounted || payload == null) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('正在与电脑建立连接…')));
    try {
      await c.pair(payload);
    } catch (error) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              error is ApiFailure || error is FormatException
                  ? error.toString()
                  : '配对失败，请核对信息、证书和局域网连接。',
            ),
          ),
        );
      }
    }
  }

  Future<void> permissions() async {
    final id = c.conversationId;
    if (id == null) return;
    try {
      final rules = await c.conversationPermissions();
      if (!mounted) return;
      final clear = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('当前对话授权'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('仅此对话生效。清除后从下一次提问起重新确认。'),
                  const SizedBox(height: 12),
                  if (rules.isEmpty) const Text('尚未记住任何授权。'),
                  for (final rule in rules)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: SelectableText(rule['label'] as String),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('关闭'),
            ),
            if (rules.isNotEmpty)
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('清除已记住的授权'),
              ),
          ],
        ),
      );
      if (clear == true) await c.clearConversationPermissions(id);
    } catch (failure) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              failure is ApiFailure
                  ? failure.toString()
                  : '无法读取或清除授权，请检查连接后重试。',
            ),
          ),
        );
      }
    }
  }

  Future<void> connectionSettings() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final action = await showModalBottomSheet<ConnectionAction>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => ComputerConnectionSheet(controller: c),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case ConnectionAction.agent:
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => AgentPicker(controller: c, closeOnSelect: true),
        );
      case ConnectionAction.reconnect:
        unawaited(c.reconnect());
      case ConnectionAction.diagnostics:
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  ConnectionDiagnosticsScreen(diagnostics: c.diagnostics),
            ),
          ),
        );
      case ConnectionAction.pair:
        unawaited(pair());
      case ConnectionAction.forget:
        unawaited(c.forget());
    }
  }

  void appSettings() {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => AppSettingsScreen(controller: c)),
    );
  }

  Future<void> claudeSessionInfo() async {
    final id = c.conversationId, identity = c.identity;
    if (id == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      builder: (sheetContext) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final sameConversation =
              c.conversationId == id && identical(c.identity, identity);
          final conversation = sameConversation
              ? c.conversations.where((item) => item['id'] == id).firstOrNull
              : null;
          final value = conversation?['providerSessionId'] as String?;
          return SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${c.agentName} 会话 ID',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭会话 ID',
                        onPressed: () => Navigator.pop(sheetContext),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (value != null && value.isNotEmpty) ...[
                    SelectableText(
                      value,
                      key: const ValueKey('claude-session-id'),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: () {
                        if (c.conversationId == id &&
                            identical(c.identity, identity)) {
                          copyAnswerText(
                            context,
                            value,
                            '${c.agentName} 会话 ID',
                          );
                        }
                      },
                      icon: const Icon(Icons.copy_outlined, size: 18),
                      label: const Text('复制 ID'),
                    ),
                  ] else
                    Text(
                      sameConversation
                          ? '尚未生成 ${c.agentName} 会话 ID，开始执行后会自动显示。'
                          : '对话或电脑已切换，请重新打开查看。',
                      style: const TextStyle(color: muted, height: 1.6),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> project() async {
    if (c.agentSelectionRequired) return;
    final identityAtStart = c.identity;
    try {
      await c.refreshWorkspaces();
    } catch (_) {
      // Cached projects remain available when refreshing fails.
    }
    if (!mounted || !identical(identityAtStart, c.identity)) return;
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                '选择项目',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.create_new_folder_outlined),
              title: const Text('新建项目'),
              subtitle: const Text('选择已有文件夹，或创建新文件夹'),
              enabled: c.online && c.workspaceManagement && !c.sending,
              onTap: () => Navigator.pop(context, ':create'),
            ),
            if (!c.online || !c.workspaceManagement)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 8,
                ),
                child: Text(
                  !c.online ? '连接电脑后可添加项目。' : '更新电脑端服务后可在 App 内添加项目。',
                  style: const TextStyle(color: muted),
                ),
              ),
            const Divider(),
            if (c.workspaces.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('还没有项目，先新建或添加一个。'),
              ),
            ...c.workspaces.map(
              (w) => ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(w['name'] as String),
                subtitle: w['path'] == null
                    ? null
                    : Text(
                        w['path'] as String,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (w['id'] == c.workspaceId)
                      const Icon(Icons.check, color: accent),
                    projectActions(
                      w,
                      () => Navigator.pop(context, ':delete:${w['id']}'),
                      onEdit: () => Navigator.pop(context, ':edit:${w['id']}'),
                    ),
                  ],
                ),
                onTap: () => Navigator.pop(context, w['id']),
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted || id == null || !identical(identityAtStart, c.identity)) {
      return;
    }
    if (id.startsWith(':edit:')) {
      final workspace = c.workspaces
          .where((w) => w['id'] == id.substring(6))
          .firstOrNull;
      if (workspace != null) await editWorkspaceName(workspace);
      return;
    }
    if (id.startsWith(':delete:')) {
      final workspace = c.workspaces
          .where((w) => w['id'] == id.substring(8))
          .firstOrNull;
      if (workspace != null) await confirmDeleteWorkspace(workspace);
      return;
    }
    if (id == ':create') {
      await editWorkspace();
    } else {
      await c.newConversation(id);
    }
  }

  Future<void> editWorkspace() async {
    if (!c.online || !c.workspaceManagement || c.sending) return;
    FocusManager.instance.primaryFocus?.unfocus();
    await c.endVoiceConversation();
    if (!mounted || !c.online || !c.workspaceManagement || c.sending) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => WorkspaceScreen(controller: c)),
    );
  }

  Future<void> renameConversation(Json conversation) async {
    if (!c.online ||
        !c.conversationTitles ||
        c.renamingConversationId != null) {
      return;
    }
    final id = conversation['id'] as String;
    final revision = conversation['titleRevision'] as int? ?? 0;
    final identity = c.identity, selectedAtOpen = c.conversationId;
    final model = id == c.conversationId
        ? c.selectedModel
        : conversation['model'] as String? ?? 'default';
    bool valid() =>
        identical(identity, c.identity) && c.conversationId == selectedAtOpen;
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ListenableBuilder(
        listenable: c,
        builder: (context, _) => ConversationTitleDialog(
          title: conversation['title'] as String,
          generationEnabled: valid() && c.online,
          onGenerate: c.titleSuggestions
              ? (requestId) {
                  if (!valid()) throw ApiFailure('connection_changed');
                  return c.suggestConversationTitle(
                    id,
                    requestId,
                    revision,
                    model,
                  );
                }
              : null,
          onSave: (title) {
            if (!valid()) throw ApiFailure('connection_changed');
            return c.renameConversation(id, title, revision);
          },
        ),
      ),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('对话已重命名')));
    }
  }

  Future<void> confirmDeleteConversation(Json conversation) async {
    if (c.deletingConversationId != null) return;
    if (!c.online || !c.conversationDeletion) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(c.online ? '请更新电脑端服务后再删除会话。' : '连接电脑后才能删除会话。')),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除会话？'),
        content: Text(
          '删除「${conversation['title']}」及其在 Xon 中的聊天、执行记录和授权？'
          '\n\n删除后无法恢复。项目文件和 Agent 原生记录会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: destructiveColor),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await c.deleteConversation(conversation['id'] as String);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('会话已删除')));
    } catch (failure) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failure is ApiFailure ? failure.toString() : '删除结果未确认，请检查连接后重试。',
          ),
        ),
      );
    }
  }

  List<PopupMenuEntry<String>> projectMenuItems() => [
    if (c.historySyncAvailable)
      actionMenuItem(
        'history-sync',
        '同步历史对话',
        Icons.sync_rounded,
        enabled: c.online && !c.sending && c.deletingWorkspaceId == null,
      ),
    actionMenuItem(
      'edit',
      '编辑项目',
      Icons.drive_file_rename_outline,
      enabled:
          c.online &&
          c.workspaceRenaming &&
          c.renamingWorkspaceId == null &&
          c.deletingWorkspaceId == null,
    ),
    actionMenuItem(
      'delete',
      '删除项目',
      Icons.delete_outline_rounded,
      destructive: true,
      enabled:
          c.online &&
          c.workspaceDeletion &&
          !c.sending &&
          c.deletingWorkspaceId == null &&
          c.renamingWorkspaceId == null,
    ),
  ];

  Widget projectActions(
    Json workspace,
    VoidCallback onDelete, {
    VoidCallback? onEdit,
  }) => ActionMenuButton(
    tooltip: '项目操作',
    items: projectMenuItems,
    onSelected: (action) {
      if (action == 'history-sync') {
        unawaited(syncProjectHistory(workspace));
      } else if (action == 'delete') {
        onDelete();
      } else if (onEdit != null) {
        onEdit();
      } else {
        unawaited(editWorkspaceName(workspace));
      }
    },
  );

  Future<void> editWorkspaceName(Json workspace) async {
    if (!c.online ||
        !c.workspaceRenaming ||
        c.renamingWorkspaceId != null ||
        c.deletingWorkspaceId != null) {
      return;
    }
    final id = workspace['id'] as String, name = workspace['name'] as String;
    final identity = c.identity;
    FocusManager.instance.primaryFocus?.unfocus();
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => WorkspaceNameDialog(
        name: name,
        path: workspace['path'] as String? ?? '路径未记录',
        onSave: (value) {
          if (!identical(identity, c.identity)) {
            throw ApiFailure('connection_changed');
          }
          return c.renameWorkspace(id, value, name);
        },
      ),
    );
  }

  Future<void> syncProjectHistory(Json workspace) async {
    if (!c.online || !c.historySyncAvailable || c.sending) return;
    FocusManager.instance.primaryFocus?.unfocus();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      builder: (_) => HistorySyncSheet(
        controller: c.historySync,
        workspaceId: workspace['id'] as String,
        workspaceName: workspace['name'] as String,
      ),
    );
  }

  Future<void> sidebarProjectMenu(
    BuildContext rowContext,
    Json workspace, {
    Offset? position,
  }) async {
    final identity = c.identity;
    final overlay =
        Navigator.of(rowContext).overlay!.context.findRenderObject()!
            as RenderBox;
    final anchor = position == null
        ? actionMenuAnchor(rowContext)
        : (overlay.globalToLocal(position) & Size.zero);
    final action = await showActionMenu(
      context: rowContext,
      anchor: anchor,
      items: projectMenuItems(),
    );
    if (!mounted || action == null || !identical(identity, c.identity)) return;
    if (!c.workspaces.any((w) => w['id'] == workspace['id'])) return;
    if (action == 'history-sync') {
      await syncProjectHistory(workspace);
    } else if (action == 'edit') {
      await editWorkspaceName(workspace);
    } else {
      await confirmDeleteWorkspace(workspace);
    }
  }

  Future<void> sidebarConversationMenu(
    BuildContext rowContext,
    Json conversation,
  ) async {
    final identity = c.identity;
    final action = await showActionMenu(
      context: rowContext,
      anchor: actionMenuAnchor(rowContext),
      items: [
        actionMenuItem(
          'rename',
          '重命名对话',
          Icons.drive_file_rename_outline,
          enabled:
              c.online &&
              c.conversationTitles &&
              c.renamingConversationId == null &&
              c.deletingConversationId == null,
        ),
        actionMenuItem(
          'delete',
          '删除对话',
          Icons.delete_outline_rounded,
          destructive: true,
          enabled:
              c.online &&
              c.conversationDeletion &&
              !c.sending &&
              c.deletingConversationId == null &&
              c.renamingConversationId == null &&
              (conversation['id'] != c.conversationId ||
                  (c.pending == null && c.activeRun == null)),
        ),
      ],
    );
    if (!mounted || action == null || !identical(identity, c.identity)) return;
    if (!c.conversations.any((item) => item['id'] == conversation['id'])) {
      return;
    }
    if (action == 'rename') {
      await renameConversation(conversation);
    } else {
      await confirmDeleteConversation(conversation);
    }
  }

  Future<void> confirmDeleteWorkspace(Json workspace) async {
    if (!c.online || !c.workspaceDeletion || c.deletingWorkspaceId != null) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除项目「${workspace['name']}」？'),
        content: const Text(
          '将删除此项目在当前 Agent 下的对话及缓存。电脑上的文件夹、源码和 Agent 原生历史将保留。\n\n有运行中任务的项目无法删除。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: destructiveColor),
            child: const Text('删除项目'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await c.deleteWorkspace(workspace['id'] as String);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('项目已删除，电脑文件已保留')));
      }
    } catch (failure) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              failure is ApiFailure
                  ? failure.toString()
                  : '删除结果未确认，请检查连接后重试核对。',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => VoiceOverlay(
    controller: c,
    child: Scaffold(
      onDrawerChanged: (opened) {
        if (opened) {
          sidebarDay.value = sidebarCalendarDay();
          unawaited(c.refreshConversationTitles());
          unawaited(c.refreshWorkspaces().catchError((Object _) {}));
        }
      },
      drawer: ChatSidebar(
        controller: c,
        day: sidebarDay,
        project: project,
        editWorkspace: editWorkspace,
        connectionSettings: connectionSettings,
        appSettings: appSettings,
        projectMenu: sidebarProjectMenu,
        conversationMenu: sidebarConversationMenu,
      ),
      appBar: PreferredSize(
        preferredSize: Size.fromHeight(
          (MediaQuery.textScalerOf(context).scale(18) * 1.2 +
                  MediaQuery.textScalerOf(context).scale(11) * 1.2 +
                  8)
              .clamp(56.0, double.infinity),
        ),
        child: ChatHeader(
          controller: c,
          reading: reading,
          pair: pair,
          project: project,
          connectionSettings: connectionSettings,
          claudeSessionInfo: claudeSessionInfo,
          permissions: permissions,
          renameConversation: renameConversation,
          confirmDeleteConversation: confirmDeleteConversation,
        ),
      ),
      body: ChatRegion(
        listenable: c,
        select: () => [c.identity != null, c.agentSelectionRequired],
        builder: (context) => c.agentSelectionRequired
            ? SafeArea(child: AgentPicker(controller: c))
            : SafeArea(
                top: false,
                child: Column(
                  children: [
                    ChatRegion(
                      listenable: c,
                      select: () => [
                        c.connectionNotice,
                        c.online,
                        c.connecting,
                        c.cacheNotice,
                      ],
                      builder: (context) => Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (c.connectionNotice != null)
                            Material(
                              color: const Color(0xfffff8e9),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 8,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        c.connectionNotice!,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Color(0xff796033),
                                        ),
                                      ),
                                    ),
                                    if (!c.online || c.cacheNotice != null)
                                      TextButton(
                                        onPressed: c.connecting
                                            ? null
                                            : c.reconnect,
                                        child: const Text('重试'),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ChatTimeline(
                        controller: c,
                        reading: reading,
                        pair: pair,
                        project: project,
                      ),
                    ),
                    if (c.identity != null) ChatComposer(controller: c),
                  ],
                ),
              ),
      ),
    ),
  );
}
