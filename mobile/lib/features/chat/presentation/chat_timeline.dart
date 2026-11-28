import 'dart:async';

import 'package:flutter/material.dart';

import '../../../controller.dart';
import '../../../data.dart';
import 'chat_palette.dart';
import 'chat_region.dart';
import '../../../attachments.dart';
import '../../../answer_markdown.dart';
import '../../../task_status.dart';
import '../../../execution_process.dart';
import 'interaction_card.dart';
import 'chat_reading_state.dart';
import 'chat_selections.dart';
import 'chat_turns.dart';
import 'user_message_bubble.dart';

class ChatTimeline extends StatefulWidget {
  final ChatController controller;
  final ChatReadingState reading;
  final Future<void> Function() pair, project;
  const ChatTimeline({
    super.key,
    required this.controller,
    required this.reading,
    required this.pair,
    required this.project,
  });
  @override
  State<ChatTimeline> createState() => _ChatTimelineState();
}

class _ChatTimelineState extends State<ChatTimeline> {
  ChatController get c => widget.controller;
  ChatReadingState get reading => widget.reading;
  Future<void> pair() => widget.pair();
  Future<void> project() => widget.project();
  final scroll = ScrollController();
  String? displayedConversation;
  bool previousCollapse = false;
  @override
  void initState() {
    super.initState();
    displayedConversation = c.conversationId;
    reading.addListener(readingChanged);
  }

  void readingChanged() {
    if (reading.collapseAll && !previousCollapse) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scroll.hasClients) scroll.jumpTo(0);
      });
    }
    previousCollapse = reading.collapseAll;
  }

  void timelineChanged() {
    final switched = displayedConversation != c.conversationId;
    final follow =
        switched || !scroll.hasClients || scroll.position.extentAfter < 140;
    displayedConversation = c.conversationId;
    if (switched) reading.reset();
    if (follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scroll.hasClients) {
          unawaited(
            scroll.animateTo(
              scroll.position.maxScrollExtent,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
            ),
          );
        }
      });
    }
  }

  @override
  void dispose() {
    reading.removeListener(readingChanged);
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChatRegion(
    listenable: c,
    select: () => timelineSelection(c),
    onChanged: timelineChanged,
    builder: (context) => AnimatedBuilder(
      animation: reading,
      builder: (context, child) =>
          c.messages.isEmpty &&
              c.reasoning.isEmpty &&
              c.runs.isEmpty &&
              c.interactions.isEmpty &&
              c.activeRun == null
          ? welcome()
          : ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              children: [
                ...chatMessages(),
                ...c.interactions
                    .where(
                      (i) => !reading.collapsed(
                        i['runId'] as String? ?? i['id'] as String,
                      ),
                    )
                    .map(
                      (i) => InteractionCard(
                        key: ValueKey(i['id']),
                        interaction: i,
                        onRespond: c.respond,
                        onRemember: c.rememberApproval,
                        enabled: c.online,
                        voice: c.voiceConfigured && !c.dialogueActive
                            ? c.voice
                            : null,
                        spokenAnswers: c.spokenAnswersFor(i),
                        identity: c.identity,
                      ),
                    ),
              ],
            ),
    ),
  );
  Widget welcome() => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: box.maxWidth,
          minHeight: box.maxHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(19),
                child: Image.asset(
                  'assets/branding/xon-icon-ink-v2.png',
                  width: 58,
                  height: 58,
                  cacheWidth: 232,
                ),
              ),
              const SizedBox(height: 26),
              const Text(
                '今天想做点什么？',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 27,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -.8,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                c.identity == null ? '连接云服务器或开发机，让想法持续执行。' : '发一条消息，继续你的项目。',
                textAlign: TextAlign.center,
                style: const TextStyle(color: muted, fontSize: 14),
              ),
              const SizedBox(height: 28),
              if (c.identity == null)
                FilledButton.icon(
                  onPressed: pair,
                  icon: const Icon(Icons.link, size: 19),
                  label: const Text('连接开发主机'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 14,
                    ),
                  ),
                ),
              if (c.identity != null) ...[
                OutlinedButton.icon(
                  onPressed: project,
                  icon: const Icon(Icons.folder_outlined, size: 17),
                  label: Text(c.projectName),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: ['了解这个项目', '帮我修复一个问题', '运行测试并解释结果']
                      .map(
                        (text) => ActionChip(
                          label: Text(
                            text,
                            style: const TextStyle(fontSize: 12, color: muted),
                          ),
                          backgroundColor: Colors.white,
                          side: const BorderSide(color: Color(0xffe5e5e7)),
                          onPressed: () => c.setDraft(text),
                        ),
                      )
                      .toList(),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
  List<Widget> chatMessages() {
    final widgets = <Widget>[];
    final questions = c.messages.where((m) => m['role'] == 'user').toList();
    final collapsedCount = questions
        .where(
          (m) => reading.collapsed(m['runId'] as String? ?? m['id'] as String),
        )
        .length;
    if (collapsedCount > 0) {
      widgets.add(
        Padding(
          key: const ValueKey('question-index-heading'),
          padding: const EdgeInsets.only(bottom: 2),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        collapsedCount == questions.length
                            ? '回答已收起'
                            : '部分回答已收起',
                        style: const TextStyle(fontSize: 11, color: muted),
                      ),
                    ),
                    Text(
                      '${questions.length} 个提问',
                      style: const TextStyle(fontSize: 11, color: muted),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: Color(0xffe8e8eb)),
            ],
          ),
        ),
      );
    }
    var questionNumber = 0;
    final shown = <String>{}, statusShown = <String>{};
    final runs = {for (final run in c.runs) run['id'] as String: run};
    if (c.activeRun != null) runs[c.activeRun!['id'] as String] = c.activeRun!;
    final lastMessageByRun = <String, int>{
      for (var i = 0; i < c.messages.length; i++)
        if (c.messages[i]['runId'] is String)
          c.messages[i]['runId'] as String: i,
    };
    void addStatus(String? id) {
      if (id != null &&
          !reading.collapsed(id) &&
          runs.containsKey(id) &&
          statusShown.add(id)) {
        widgets.add(runStatus(runs[id]!));
      }
    }

    void addProcess(String? id) {
      if (id != null && !reading.collapsed(id) && shown.add(id)) {
        widgets.add(executionProcess(id));
      }
    }

    for (final group in groupChatMessages(c.messages)) {
      final index = group.endIndex;
      final m = group.parts.first;
      final run = m['runId'] as String?;
      if (m['role'] != 'user') addProcess(run);
      if (m['role'] == 'user') {
        widgets.add(message(m, questionNumber: ++questionNumber));
        addProcess(run);
      } else {
        final parts = group.parts;
        if (!reading.collapsed(run ?? m['id'] as String)) {
          final result = run == null ? null : runs[run];
          final merged =
              result != null &&
              lastMessageByRun[run] == index &&
              const {
                'completed',
                'failed',
                'cancelled',
                'interrupted',
              }.contains(result['status']);
          widgets.add(assistantMessages(parts, result: merged ? result : null));
          if (merged) statusShown.add(run!);
        }
      }
      if (run != null && lastMessageByRun[run] == index) addStatus(run);
    }
    final remaining = {
      ...runs.keys,
      for (final b in c.reasoning) b['runId'] as String,
      for (final e in c.tools) e['runId'] as String,
    };
    for (final id in remaining) {
      addProcess(id);
      addStatus(id);
    }
    return widgets;
  }

  Widget runStatus(Json run, {bool compact = false, Widget? actions}) {
    final conversation = c.conversationId;
    final runId = run['id'] as String?;
    final tool = c.tools
        .where((e) => e['runId'] == run['id'] && e['type'] == 'tool.started')
        .lastOrNull;
    return RunStatusBar(
      key: ValueKey('run-status:${c.conversationId}:${run['id']}:$compact'),
      run: run,
      confirmed: c.taskStateConfirmed,
      now: () => c.serverNow,
      compact: compact,
      actions: actions,
      toolName: (tool?['payload'] as Map?)?['toolName'] as String?,
      loadFileDiff: conversation == null || runId == null
          ? null
          : (index) => c.loadFileDiff(conversation, runId, index),
    );
  }

  Widget executionProcess(String run) => ExecutionProcessButton(
    key: ValueKey('execution-entry:${c.conversationId}:$run'),
    controller: c,
    conversationId: c.conversationId ?? '',
    runId: run,
  );

  Widget message(Json m, {int? questionNumber}) {
    final text = m['text'] as String? ?? '';
    if (m['role'] == 'user') {
      final answerId = m['runId'] as String? ?? m['id'] as String;
      final collapsed = reading.collapsed(answerId);
      if (collapsed) return collapsedQuestion(m, answerId, questionNumber ?? 1);
      return UserMessageBubble(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if ((m['attachments'] as List?)?.isNotEmpty == true)
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final attachment in (m['attachments'] as List))
                    AttachmentLabel(attachment: Json.from(attachment as Map)),
                ],
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: SelectableText(
                    text,
                    style: UserMessageBubble.textStyle,
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }
    return assistantMessages([m]);
  }

  Widget collapsedQuestion(Json m, String answerId, int number) {
    final text = m['text'] as String? ?? '';
    final attachments = m['attachments'] as List? ?? [];
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('expand-question:$answerId'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => reading.setCollapsed(answerId, false),
        child: Container(
          constraints: const BoxConstraints(minHeight: 76),
          padding: const EdgeInsets.symmetric(vertical: 18),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0xffe8e8eb))),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 26,
                child: Text(
                  number.toString().padLeft(2, '0'),
                  style: const TextStyle(
                    fontSize: 11,
                    color: muted,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      text.trim().isEmpty
                          ? (attachments.isNotEmpty ? '附件提问' : '空白提问')
                          : text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, height: 1.5),
                    ),
                    if (attachments.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        '${attachments.length} 个附件',
                        style: const TextStyle(fontSize: 11, color: muted),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Text('展开', style: TextStyle(fontSize: 11, color: muted)),
              const SizedBox(width: 2),
              const Icon(Icons.expand_more_rounded, size: 18, color: muted),
            ],
          ),
        ),
      ),
    );
  }

  Widget assistantMessages(List<Json> parts, {Json? result}) {
    final answerId =
        parts.first['runId'] as String? ?? parts.first['id'] as String;
    final text = parts
        .map((m) => m['text'] as String? ?? '')
        .where((text) => text.isNotEmpty)
        .join('\n\n');
    return Padding(
      key: ValueKey('assistant-turn:${c.conversationId}:${parts.first['id']}'),
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < parts.length; index++) ...[
            if (index > 0) const SizedBox(height: 12),
            AnswerMarkdown(
              key: ValueKey('assistant-text:${parts[index]['id']}'),
              data: parts[index]['text'] as String? ?? '',
              storageId: '${c.conversationId}:${parts[index]['id']}',
            ),
          ],
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: result == null
                ? answerActions(parts, text, answerId)
                : runStatus(
                    result,
                    actions: answerActions(parts, text, answerId),
                  ),
          ),
        ],
      ),
    );
  }

  Widget answerActions(List<Json> parts, String text, String answerId) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (text.isNotEmpty)
          IconButton(
            tooltip: '复制回答',
            onPressed: () => copyAnswerText(context, text, '回答'),
            icon: const Icon(Icons.copy_outlined, size: 18, color: muted),
          ),
        if (c.voiceConfigured && text.isNotEmpty)
          IconButton(
            tooltip: '播报回复',
            visualDensity: VisualDensity.compact,
            onPressed: c.online && !c.voice.busy && !c.dialogueActive
                ? () => c.readMessage({
                    'runId': parts.first['runId'],
                    'text': text,
                  })
                : null,
            icon: const Icon(Icons.volume_up_outlined, size: 19, color: muted),
          ),
        IconButton(
          key: ValueKey('toggle-answer:$answerId'),
          tooltip: '收起回答',
          onPressed: () => reading.setCollapsed(answerId, true),
          icon: const Icon(Icons.expand_less_rounded, size: 19, color: muted),
        ),
      ],
    );
  }
}
