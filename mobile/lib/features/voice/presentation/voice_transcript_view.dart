import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../controller.dart';
import '../../chat/presentation/chat_palette.dart';
import '../../chat/presentation/user_message_bubble.dart';
import '../voice_transcript.dart';

List<VoiceTurn> voiceTurnsForChat(ChatController c) =>
    voiceTranscript(c.messages, [
      ...c.runs,
      if (c.activeRun != null &&
          !c.runs.any((r) => r['id'] == c.activeRun!['id']))
        c.activeRun!,
    ], c.narrations);

class VoiceHistoryScreen extends StatefulWidget {
  final ChatController controller;
  const VoiceHistoryScreen({super.key, required this.controller});
  @override
  State<VoiceHistoryScreen> createState() => _VoiceHistoryScreenState();
}

class _VoiceHistoryScreenState extends State<VoiceHistoryScreen> {
  late final conversation = widget.controller.conversationId;
  late final identity = widget.controller.identity;
  @override
  Widget build(BuildContext context) => Scaffold(
    key: const ValueKey('voice-history'),
    appBar: AppBar(title: const Text('语音记录')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final c = widget.controller;
          if (c.conversationId != conversation ||
              !identical(c.identity, identity)) {
            return const Center(child: Text('对话已切换，请返回后重新打开语音记录。'));
          }
          return VoiceTranscriptView(turns: voiceTurnsForChat(c));
        },
      ),
    ),
  );
}

class VoiceTranscriptView extends StatefulWidget {
  final List<VoiceTurn> turns;
  final List<Widget> footer;
  final Object? liveState;
  const VoiceTranscriptView({
    super.key,
    required this.turns,
    this.footer = const [],
    this.liveState,
  });
  @override
  State<VoiceTranscriptView> createState() => _VoiceTranscriptViewState();
}

class _VoiceTranscriptViewState extends State<VoiceTranscriptView> {
  final scroll = ScrollController();
  bool following = true;
  int? signature;
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void bottom() {
    if (!scroll.hasClients) return;
    following = true;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    setState(() {});
  }

  Widget bubble(String role, String text, String id, {String? status}) {
    if (role == '你') {
      return UserMessageBubble(
        key: ValueKey('voice-text:$id'),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SelectableText(text, style: UserMessageBubble.textStyle),
            ),
          ],
        ),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        key: ValueKey('voice-text:$id'),
        margin: const EdgeInsets.only(bottom: 20),
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(role, style: const TextStyle(color: muted, fontSize: 12)),
                IconButton(
                  tooltip: '复制$role的文字',
                  visualDensity: VisualDensity.compact,
                  onPressed: text.isEmpty
                      ? null
                      : () => Clipboard.setData(ClipboardData(text: text)),
                  icon: const Icon(Icons.copy_rounded, size: 15, color: muted),
                ),
              ],
            ),
            SelectableText(
              text.isEmpty ? '未记录文字' : text,
              style: const TextStyle(fontSize: 16, height: 1.65),
            ),
            if (status != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  status,
                  style: const TextStyle(fontSize: 12, color: muted),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final next = Object.hash(
      widget.liveState,
      Object.hashAll(
        widget.turns.expand(
          (t) => [
            t.id,
            t.userText,
            ...t.narrations.expand((n) => [n['text'], n['status']]),
          ],
        ),
      ),
    );
    if (next != signature) {
      signature = next;
      if (following) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && scroll.hasClients && following) {
            scroll.jumpTo(scroll.position.maxScrollExtent);
          }
        });
      }
    }
    return Stack(
      children: [
        NotificationListener<UserScrollNotification>(
          onNotification: (event) {
            if (event.depth == 0) {
              final value = event.metrics.extentAfter < 64;
              if (following != value) setState(() => following = value);
            }
            return false;
          },
          child: ListView(
            key: const PageStorageKey('voice-transcript-scroll'),
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
            children: [
              if (widget.turns.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 80),
                  child: Text(
                    '这里会保留你与 Xon 的对话文字。',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: muted),
                  ),
                ),
              for (final turn in widget.turns) ...[
                if (turn.userText.isNotEmpty)
                  bubble('你', turn.userText, 'user:${turn.id}')
                else
                  const Text('此轮用户原话未记录。', style: TextStyle(color: muted)),
                if (turn.narrations.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 24),
                    child: Text(
                      '此轮没有记录 Xon 讲解。执行原文可在聊天中查看。',
                      style: TextStyle(color: muted, fontSize: 12),
                    ),
                  ),
                for (final n in turn.narrations)
                  if ((n['text'] as String? ?? '').isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 24),
                      child: Text(switch (n['status']) {
                        'streaming' => 'Xon 尚未返回讲解正文。',
                        'failed' => '讲解未完成，请查看聊天中的执行原文。',
                        'cancelled' => '讲解已中断，尚无可显示的正文。',
                        _ => '此轮没有记录讲解正文。',
                      }, style: const TextStyle(color: muted, fontSize: 12)),
                    )
                  else
                    bubble(
                      'Xon',
                      n['text'] as String? ?? '',
                      '${n['id']}',
                      status: switch (n['status']) {
                        'cancelled' => '讲解已中断，文字可能未全部播出。',
                        'failed' => '讲解未完成，请查看聊天中的执行原文。',
                        'streaming' => '正在讲解…',
                        _ => null,
                      },
                    ),
              ],
              ...widget.footer,
            ],
          ),
        ),
        if (!following)
          Positioned(
            bottom: 8,
            right: 20,
            child: FilledButton.tonalIcon(
              onPressed: bottom,
              icon: const Icon(Icons.arrow_downward_rounded, size: 16),
              label: const Text('回到最新'),
            ),
          ),
      ],
    );
  }
}
