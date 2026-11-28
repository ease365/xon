import 'dart:async';

import 'package:flutter/material.dart';

import '../../../controller.dart';
import '../../../data.dart';
import 'chat_palette.dart';
import 'chat_region.dart';
import '../../../action_menu.dart';
import 'chat_icons.dart';
import 'chat_reading_state.dart';
import 'chat_selections.dart';
import '../../voice/presentation/voice_transcript_view.dart';

class ChatHeader extends StatefulWidget {
  static const _titleSize = 18.0;
  static const _titleLineHeight = 1.2;
  static const _contextSize = 12.0;
  static const _contextLineHeight = 1.25;
  static const _touchSize = 48.0;
  static const _compactContextHeight = 36.0;
  static const _badgeVerticalPadding = 3.0;
  static const _lineGap = 2.0;
  static const _verticalPadding = 3.0;

  final ChatController controller;
  final ChatReadingState reading;
  final Future<void> Function() project,
      connectionSettings,
      claudeSessionInfo,
      permissions;
  final Future<void> Function(Json) renameConversation,
      confirmDeleteConversation;
  const ChatHeader({
    super.key,
    required this.controller,
    required this.reading,
    required this.project,
    required this.connectionSettings,
    required this.claudeSessionInfo,
    required this.permissions,
    required this.renameConversation,
    required this.confirmDeleteConversation,
  });
  static double toolbarHeightOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(_titleSize) * _titleLineHeight +
      _lineGap +
      _contextControlHeightOf(context) +
      2 * _verticalPadding;

  static double _contextHeightOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(_contextSize) * _contextLineHeight;

  static double _contextControlHeightOf(BuildContext context) {
    final lineHeight = _contextHeightOf(context);
    final minimum =
        MediaQuery.accessibleNavigationOf(context) || lineHeight >= 22.5
        ? _touchSize
        : _compactContextHeight;
    return (lineHeight + 8).clamp(minimum, double.infinity);
  }

  @override
  State<ChatHeader> createState() => _ChatHeaderState();
}

class _ChatHeaderState extends State<ChatHeader> {
  ChatController get c => widget.controller;
  bool get _showChat => c.identity != null && !c.agentSelectionRequired;
  bool get collapseAllAnswers => widget.reading.collapseAll;
  void toggleAllAnswers() => widget.reading.toggleAll();
  Future<void> project() => widget.project();
  Future<void> connectionSettings() => widget.connectionSettings();
  Future<void> claudeSessionInfo() => widget.claudeSessionInfo();
  Future<void> permissions() => widget.permissions();
  Future<void> renameConversation(Json value) =>
      widget.renameConversation(value);
  Future<void> confirmDeleteConversation(Json value) =>
      widget.confirmDeleteConversation(value);
  late Listenable updates;
  @override
  void initState() {
    super.initState();
    updates = Listenable.merge([c, widget.reading]);
  }

  @override
  void didUpdateWidget(covariant ChatHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != c || oldWidget.reading != widget.reading) {
      updates = Listenable.merge([c, widget.reading]);
    }
  }

  @override
  Widget build(BuildContext context) => ChatRegion(
    listenable: updates,
    select: () => [headerSelection(c), collapseAllAnswers],
    builder: (context) {
      // Align the side buttons with the two visible text lines.
      final bottomInset =
          ChatHeader._contextControlHeightOf(context) -
          ChatHeader._contextHeightOf(context) -
          ChatHeader._badgeVerticalPadding;
      Widget alignWithHeading(Widget button) => Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: button,
      );
      return AppBar(
        leadingWidth: ChatHeader._touchSize,
        leading: alignWithHeading(const DrawerButton()),
        titleSpacing: 4,
        toolbarHeight: ChatHeader.toolbarHeightOf(context),
        title: conversationHeading(_showChat),
        actions: [
          if (_showChat) ...[
            alignWithHeading(
              IconButton(
                tooltip: '新对话',
                onPressed: () => c.newConversation(),
                icon: const NewConversationIcon(size: 22),
              ),
            ),
            alignWithHeading(conversationActions()),
          ],
          const SizedBox(width: 6),
        ],
      );
    },
  );
  static const _contextStyle = TextStyle(
    color: muted,
    fontSize: ChatHeader._contextSize,
    height: ChatHeader._contextLineHeight,
    fontWeight: FontWeight.w400,
  );

  Widget conversationHeading(bool showChat) {
    final title = !showChat
        ? 'Xon'
        : c.title.trim().isEmpty
        ? '新对话'
        : c.title;
    final connection = c.connectionLabel;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Tooltip(
          message: title,
          child: Text(
            title,
            key: const ValueKey('conversation-heading'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: ChatHeader._titleSize,
              height: ChatHeader._titleLineHeight,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: ChatHeader._lineGap),
        LayoutBuilder(
          builder: (context, box) => Row(
            key: const ValueKey('conversation-context'),
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showChat) ...[
                Flexible(
                  child: _contextAction(
                    key: const ValueKey('header-project-control'),
                    label: '选择项目 · ${c.projectName}',
                    onTap: project,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.folder_outlined,
                          key: ValueKey('header-project-icon'),
                          size: 13,
                          color: muted,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            c.projectName,
                            key: const ValueKey('header-project'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: _contextStyle,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: showChat
                      ? (box.maxWidth - 54).clamp(0.0, box.maxWidth)
                      : box.maxWidth,
                ),
                child: _contextAction(
                  key: const ValueKey('header-connection'),
                  label: c.online
                      ? '开发主机已连接，点击查看连接设置'
                      : '${c.identity == null ? connection : c.connectionStatus}，点击查看连接设置',
                  onTap: connectionSettings,
                  emphasis: c.connectionFailed,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: c.online
                              ? accent
                              : c.connectionFailed
                              ? dangerText
                              : muted,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          connection,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: c.connectionFailed
                              ? _contextStyle.copyWith(color: dangerText)
                              : _contextStyle,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _contextAction({
    required Key key,
    required String label,
    required VoidCallback onTap,
    required Widget child,
    bool emphasis = false,
  }) => Tooltip(
    message: label,
    excludeFromSemantics: true,
    child: Semantics(
      label: label,
      button: true,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: ChatHeader._touchSize,
            minHeight: ChatHeader._contextControlHeightOf(context),
          ),
          child: Align(
            alignment: AlignmentDirectional.topStart,
            widthFactor: 1,
            heightFactor: 1,
            child: Ink(
              padding: const EdgeInsets.symmetric(
                horizontal: 4,
                vertical: ChatHeader._badgeVerticalPadding,
              ),
              decoration: BoxDecoration(
                color: emphasis
                    ? const Color(0xfffff2ef)
                    : const Color(0xfff3f3f5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );

  Widget conversationActions() {
    final conversationId = c.conversationId;
    final conversation = c.conversations
        .where((value) => value['id'] == c.conversationId)
        .firstOrNull;
    final identity = c.identity;
    return ActionMenuButton(
      key: const ValueKey('conversation-actions'),
      tooltip: '对话操作',
      allowBackgroundInteraction: true,
      onSelected: (action) {
        if (c.conversationId != conversationId ||
            !identical(c.identity, identity)) {
          return;
        }
        switch (action) {
          case 'voice-history':
            unawaited(
              Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => VoiceHistoryScreen(controller: c),
                ),
              ),
            );
          case 'session':
            unawaited(claudeSessionInfo());
          case 'rename':
            if (conversation != null) {
              unawaited(renameConversation(conversation));
            }
          case 'collapse':
            toggleAllAnswers();
          case 'permissions':
            unawaited(permissions());
          case 'delete':
            if (conversation != null) {
              unawaited(confirmDeleteConversation(conversation));
            }
        }
      },
      items: () => [
        actionMenuItem(
          'rename',
          '重命名对话',
          Icons.drive_file_rename_outline,
          enabled:
              conversation != null &&
              c.online &&
              c.conversationTitles &&
              c.renamingConversationId == null,
        ),
        actionMenuItem(
          'collapse',
          collapseAllAnswers ? '展开全部回答' : '收起全部回答',
          collapseAllAnswers
              ? Icons.unfold_more_rounded
              : Icons.unfold_less_rounded,
          enabled: c.messages.isNotEmpty,
        ),
        actionMenuItem(
          'permissions',
          '当前对话授权',
          Icons.shield_outlined,
          enabled: conversation != null && c.online && c.permissionRules,
        ),
        actionMenuItem(
          'voice-history',
          '语音记录',
          Icons.voice_chat_outlined,
          enabled: conversationId != null,
        ),
        actionMenuItem(
          'session',
          '${c.agentName} 会话 ID',
          Icons.tag_rounded,
          enabled: conversationId != null,
        ),
        const PopupMenuDivider(),
        actionMenuItem(
          'delete',
          '删除对话',
          Icons.delete_outline_rounded,
          destructive: true,
          enabled:
              conversation != null &&
              c.online &&
              c.conversationDeletion &&
              !c.sending &&
              c.pending == null &&
              c.activeRun == null &&
              c.deletingConversationId == null,
        ),
      ],
    );
  }
}
