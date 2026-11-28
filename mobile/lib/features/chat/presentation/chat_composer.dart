import 'dart:async';

import 'package:flutter/material.dart';

import '../../../controller.dart';
import '../../../data.dart';
import 'chat_palette.dart';
import 'chat_region.dart';
import '../../../attachments.dart';
import '../../../model_picker.dart';
import '../../../approval_icon.dart';
import '../../../background_tasks.dart';
import 'chat_icons.dart';
import 'chat_selections.dart';
import '../../voice/presentation/voice_page.dart';

class ChatComposer extends StatefulWidget {
  final ChatController controller;
  const ChatComposer({super.key, required this.controller});
  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  ChatController get c => widget.controller;
  final composer = TextEditingController();
  bool dictatingDraft = false,
      pickingAttachment = false,
      attachmentPanelOpen = false;
  String? displayedConversation;
  String lastVoiceNote = '';
  String? voiceNotice;
  Timer? voiceNoticeTimer;
  @override
  void initState() {
    super.initState();
    displayedConversation = c.conversationId;
    lastVoiceNote = c.dialogueNote;
    syncInput();
  }

  void syncInput() {
    if (c.dialogueNote != lastVoiceNote) {
      lastVoiceNote = c.dialogueNote;
      updateVoiceNotice(lastVoiceNote);
    }
    if (displayedConversation != c.conversationId ||
        c.dialogueActive ||
        c.sending ||
        c.pending != null) {
      attachmentPanelOpen = false;
    }
    displayedConversation = c.conversationId;
    if (composer.text != c.draft) {
      composer.value = TextEditingValue(
        text: c.draft,
        selection: TextSelection.collapsed(offset: c.draft.length),
      );
    }
  }

  @override
  void didUpdateWidget(covariant ChatComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != c) syncInput();
  }

  @override
  void dispose() {
    voiceNoticeTimer?.cancel();
    composer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChatRegion(
    listenable: c,
    select: () => composerSelection(c),
    onChanged: syncInput,
    builder: (context) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        BackgroundTaskNotice(controller: c),
        if (c.pending != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    '这条消息的发送状态待确认',
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                ),
                TextButton(
                  onPressed: c.online && !c.sending ? c.retryPending : null,
                  child: const Text('重试同一条消息'),
                ),
              ],
            ),
          ),
        if (c.voice.error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Text(
              c.voice.error!,
              style: const TextStyle(color: Color(0xffa34232), fontSize: 12),
            ),
          ),
        if (c.voice.busy && !c.dialogueActive) voiceStatus(),
        if (voiceNotice != null && !c.dialogueActive && !c.voiceStarting)
          Container(
            key: const ValueKey('voice-notice'),
            margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            decoration: BoxDecoration(
              color: soft,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                const Icon(Icons.info_outline, size: 17, color: muted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    voiceNotice!,
                    style: const TextStyle(fontSize: 12, color: muted),
                  ),
                ),
                if (c.canStartDialogue)
                  TextButton(onPressed: startDialogue, child: const Text('重试')),
                IconButton(
                  tooltip: '关闭语音提示',
                  onPressed: () => setState(() => updateVoiceNotice('')),
                  icon: const Icon(Icons.close, size: 17, color: muted),
                ),
              ],
            ),
          ),
        if (c.dialogueActive || c.voiceStarting) VoiceMiniBar(controller: c),
        if (!c.dialogueActive && !c.voiceStarting) input(),
        if (attachmentPanelOpen && !c.dialogueActive)
          MediaQuery.fromView(
            view: View.of(context),
            child: Builder(
              builder: (context) => MediaQuery.viewInsetsOf(context).bottom == 0
                  ? AttachmentSources(
                      key: const ValueKey('attachment-sources'),
                      onSelected: chooseAttachment,
                      onClose: () =>
                          setState(() => attachmentPanelOpen = false),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        if (c.dialogueActive)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Align(
              alignment: Alignment.centerLeft,
              child: approvalModeControl(),
            ),
          ),
        if (c.approvalModeNote != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
            child: Text(
              c.approvalModeNote!,
              style: const TextStyle(fontSize: 11, color: muted),
            ),
          ),
        const SizedBox(height: 8),
      ],
    ),
  );
  Widget approvalModeControl({bool compact = false}) => compact
      ? IconButton(
          key: const ValueKey('composer-approval'),
          style: IconButton.styleFrom(
            fixedSize: const Size.square(48),
            foregroundColor: muted,
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          constraints: const BoxConstraints.tightFor(width: 48, height: 48),
          tooltip: '当前对话权限：${approvalModeLabel(c.approvalMode)}',
          onPressed:
              !c.sending &&
                  !c.changingApprovalMode &&
                  c.pending == null &&
                  ((c.conversationId == null && c.identity == null) ||
                      (c.online && c.approvalModesAvailable))
              ? chooseApprovalMode
              : null,
          icon: c.changingApprovalMode
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                )
              : ApprovalModeIcon(mode: c.approvalMode),
        )
      : Tooltip(
          message: '当前对话权限：${approvalModeLabel(c.approvalMode)}',
          child: TextButton.icon(
            onPressed:
                !c.sending &&
                    !c.changingApprovalMode &&
                    c.pending == null &&
                    ((c.conversationId == null && c.identity == null) ||
                        (c.online && c.approvalModesAvailable))
                ? chooseApprovalMode
                : null,
            icon: c.changingApprovalMode
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  )
                : ApprovalModeIcon(mode: c.approvalMode, size: 18),
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    c.changingApprovalMode
                        ? '正在切换权限模式'
                        : approvalModeLabel(c.approvalMode),
                    style: const TextStyle(fontSize: 12),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Icon(Icons.expand_more, size: 16),
              ],
            ),
          ),
        );

  Future<void> chooseApprovalMode() async {
    final mode = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 8, 24, 12),
                child: Text(
                  '当前对话权限',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                ),
              ),
              for (final mode in approvalModes)
                ListTile(
                  title: Text(approvalModeLabel(mode)),
                  subtitle: Text(approvalModeDescription(mode)),
                  trailing: c.approvalMode == mode
                      ? const Icon(Icons.check, color: accent)
                      : null,
                  onTap: () => Navigator.pop(context, mode),
                ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
    if (mode != null && mounted) {
      await c.setApprovalMode(mode);
    }
  }

  void startDialogue() {
    if (c.canStartDialogue) {
      FocusScope.of(context).unfocus();
      unawaited(c.startVoiceConversation());
      return;
    }
    final reason = c.identity == null
        ? '请先连接开发主机。'
        : !c.online
        ? '请先恢复与电脑的连接。'
        : c.identity?.usingRelay == true
        ? '连续语音暂仅支持局域网，普通听写和播报可用。'
        : !c.voiceConfigured
        ? '请在 Debian 配置豆包语音 API Key，然后重启电脑端服务。'
        : c.pending != null
        ? '请先确认上一条消息的发送状态。'
        : c.workspaceId == null
        ? '请先选择项目。'
        : c.voiceStarting
        ? '正在连接语音，请稍候。'
        : c.localRecoveryBlocked
        ? '正在恢复本地草稿，请稍候或重试读取。'
        : c.sending
        ? '正在发送消息，请稍候。'
        : '正在结束上一轮语音，请稍后重试。';
    setState(() => updateVoiceNotice(reason));
  }

  void updateVoiceNotice(String note) {
    voiceNoticeTimer?.cancel();
    voiceNotice = note.isEmpty ? null : note;
    if (voiceNotice != null) {
      voiceNoticeTimer = Timer(const Duration(seconds: 6), () {
        if (mounted) setState(() => voiceNotice = null);
      });
    }
  }

  Widget composerModelControl() => Tooltip(
    message: c.modelLabel,
    child: TextButton(
      key: const ValueKey('composer-model'),
      style: TextButton.styleFrom(
        foregroundColor: const Color(0xff242428),
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: c.online && !c.sending && !c.changingModel && c.pending == null
          ? () => showModelPicker(context, c)
          : null,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Flexible(
            child: Text(
              c.changingModel ? '切换中…' : c.modelLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w400),
            ),
          ),
          const Icon(Icons.expand_more_rounded, size: 14),
        ],
      ),
    ),
  );

  // Keyboard animation changes insets every frame. Keep that dependency below
  // the chat so long Markdown answers aren't recreated, even under another route.
  Widget input() => MediaQuery.fromView(
    // Scaffold consumes the body's bottom insets; restore them locally from
    // the same View while retaining inherited text/accessibility settings.
    view: View.of(context),
    child: Builder(
      builder: (context) =>
          composerInput(MediaQuery.viewInsetsOf(context).bottom > 0),
    ),
  );

  Widget composerInput(bool keyboardOpen) {
    final waiting = c.activeRun != null;
    final hasDraft = c.draft.trim().isNotEmpty || c.draftAttachments.isNotEmpty;
    final voiceAction = !waiting && !hasDraft;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        key: const ValueKey('message-composer'),
        decoration: BoxDecoration(
          color: soft,
          borderRadius: BorderRadius.circular(20),
        ),
        padding: const EdgeInsets.all(6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (c.draftAttachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 105),
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final attachment in c.draftAttachments)
                          AttachmentLabel(
                            key: ValueKey(
                              'draft-attachment:${attachment['id']}',
                            ),
                            attachment: attachment,
                            onRemove: !c.sending && c.pending == null
                                ? () => c.removeAttachment(
                                    attachment['id'] as String,
                                  )
                                : null,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: TextField(
                controller: composer,
                onTap: () {
                  if (attachmentPanelOpen) {
                    setState(() => attachmentPanelOpen = false);
                  }
                },
                enabled:
                    !dictatingDraft &&
                    !c.sending &&
                    !c.changingComputer &&
                    c.pending == null,
                onChanged: c.setDraft,
                minLines: 1,
                maxLines: keyboardOpen ? 3 : 5,
                style: const TextStyle(fontSize: 15, height: 1.5),
                decoration: const InputDecoration(
                  hintText: '发消息给 Xon',
                  hintStyle: TextStyle(color: muted),
                  contentPadding: EdgeInsets.fromLTRB(0, 4, 0, 3),
                  isDense: true,
                ),
              ),
            ),
            Row(
              key: const ValueKey('composer-actions'),
              children: [
                IconButton(
                  tooltip: attachmentPanelOpen ? '收起附件' : '添加附件',
                  style: IconButton.styleFrom(
                    fixedSize: const Size.square(48),
                    padding: EdgeInsets.zero,
                  ),
                  constraints: const BoxConstraints.tightFor(
                    width: 48,
                    height: 48,
                  ),
                  onPressed:
                      !pickingAttachment &&
                          !c.sending &&
                          c.pending == null &&
                          !c.dialogueActive
                      ? () {
                          FocusScope.of(context).unfocus();
                          setState(
                            () => attachmentPanelOpen = !attachmentPanelOpen,
                          );
                        }
                      : null,
                  icon: Icon(
                    attachmentPanelOpen ? Icons.cancel_outlined : Icons.add,
                    size: 25,
                  ),
                ),
                approvalModeControl(compact: true),
                if (c.modelSelectionAvailable)
                  Expanded(child: composerModelControl())
                else
                  const Spacer(),
                IconButton(
                  tooltip: dictatingDraft && c.voice.recording
                      ? '结束录音'
                      : '语音输入',
                  style: IconButton.styleFrom(
                    fixedSize: const Size.square(48),
                    foregroundColor: muted,
                    disabledForegroundColor: muted.withValues(alpha: .4),
                  ),
                  constraints: const BoxConstraints.tightFor(
                    width: 48,
                    height: 48,
                  ),
                  onPressed:
                      c.online &&
                          c.voiceConfigured &&
                          !waiting &&
                          c.pending == null &&
                          !c.sending &&
                          (!c.voice.busy ||
                              (dictatingDraft && c.voice.recording))
                      ? dictateDraft
                      : null,
                  icon: dictatingDraft && c.voice.recording
                      ? const Icon(
                          Icons.stop_circle_outlined,
                          size: 23,
                          color: accent,
                        )
                      : const OutlineMicrophoneIcon(),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 48,
                  height: 48,
                  child: IconButton.filled(
                    tooltip: waiting
                        ? '停止任务'
                        : voiceAction
                        ? '语音对话'
                        : '发送',
                    onPressed: waiting
                        ? (c.online ? c.stop : null)
                        : voiceAction
                        ? (!c.sending &&
                                  c.pending == null &&
                                  !dictatingDraft &&
                                  !pickingAttachment &&
                                  !c.voice.busy
                              ? startDialogue
                              : null)
                        : c.online &&
                              !c.sending &&
                              c.pending == null &&
                              !dictatingDraft &&
                              !pickingAttachment &&
                              (c.draft.trim().isNotEmpty ||
                                  c.draftAttachments.isNotEmpty) &&
                              c.workspaceId != null
                        ? () => c.send()
                        : null,
                    icon: c.sending
                        ? const SizedBox(
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Icon(
                            waiting
                                ? Icons.stop_rounded
                                : voiceAction
                                ? Icons.graphic_eq_rounded
                                : Icons.arrow_upward_rounded,
                            size: 22,
                          ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> chooseAttachment(String source) async {
    FocusScope.of(context).unfocus();
    final conversation = c.conversationId,
        workspace = c.workspaceId,
        identity = c.identity;
    setState(() {
      pickingAttachment = true;
      attachmentPanelOpen = false;
    });
    try {
      if (c.draftAttachments.length >= attachmentCount) {
        throw ApiFailure('attachment_count_limit');
      }
      final attachment = await pickAttachment(source);
      if (!mounted || attachment == null) return;
      if (conversation != c.conversationId ||
          workspace != c.workspaceId ||
          !identical(identity, c.identity)) {
        return;
      }
      await c.addAttachment(attachment);
    } catch (failure) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failure is ApiFailure ? failure.toString() : '无法添加附件，请重新选择。',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => pickingAttachment = false);
    }
  }

  Future<void> dictateDraft() async {
    if (dictatingDraft) {
      await c.voice.finishRecording();
      return;
    }
    final conversation = c.conversationId,
        workspace = c.workspaceId,
        identity = c.identity;
    if (identity == null) return;
    final original = c.draft;
    setState(() => dictatingDraft = true);
    final text = await c.voice.dictate(identity);
    if (!mounted) return;
    setState(() => dictatingDraft = false);
    if (text != null &&
        c.conversationId == conversation &&
        c.workspaceId == workspace &&
        identical(c.identity, identity)) {
      c.setDraft(
        original.isEmpty ? text : '$original\n$text',
        source: 'voice_draft',
      );
    }
  }

  Widget voiceStatus() => Padding(
    padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
    child: Row(
      children: [
        const Icon(Icons.graphic_eq, color: accent, size: 20),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            c.voice.transcript.isNotEmpty && !c.voice.playback
                ? c.voice.transcript
                : switch (c.voice.state) {
                    'connecting' => '正在连接语音…',
                    'recording' => '正在听，停顿后自动结束 · 最长 60 秒',
                    'recognizing' => '正在确认识别结果…',
                    'synthesizing' => '正在生成语音…',
                    _ => '正在播报…',
                  },
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: muted),
          ),
        ),
        if (c.voice.recording)
          TextButton(
            onPressed: c.voice.finishRecording,
            child: const Text('结束录音'),
          ),
        IconButton(
          tooltip: c.voice.playback ? '停止播报' : '取消录音',
          onPressed: c.voice.cancel,
          icon: const Icon(Icons.close, size: 19),
        ),
      ],
    ),
  );
}
