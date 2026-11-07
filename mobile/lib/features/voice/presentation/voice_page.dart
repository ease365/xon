import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../controller.dart';
import '../../chat/presentation/chat_palette.dart';
import '../../chat/presentation/chat_region.dart';
import '../../chat/presentation/interaction_card.dart';
import 'voice_transcript_view.dart';
import 'voice_feedback.dart';
import 'voice_startup_view.dart';

VoiceActivity voiceActivity(ChatController c) {
  if (c.voiceConversation.pageError != null ||
      c.voiceStarting ||
      !c.online ||
      c.interactions.isNotEmpty) {
    return VoiceActivity.idle;
  }
  if (c.dialogueSpeech.state == 'playing') {
    return c.voiceConversation.livekit.remoteSpeaking == false
        ? VoiceActivity.processing
        : VoiceActivity.speaking;
  }
  if (c.dialogueSpeech.state == 'synthesizing' ||
      c.activeRun != null ||
      c.dialoguePhase == 'waiting' ||
      c.voiceConversation.livekit.narrationBusy) {
    return VoiceActivity.processing;
  }
  return VoiceActivity.idle;
}

String fullScreenVoiceStatus(ChatController c) {
  if (!c.online) return '语音已暂停';
  if (c.voiceConversation.pageError != null ||
      c.voiceStarting ||
      c.interactions.isNotEmpty ||
      c.queuedVoiceDraft ||
      c.dialoguePhase == 'question') {
    return voiceStatus(c);
  }
  return switch (voiceActivity(c)) {
    VoiceActivity.processing => '正在处理',
    VoiceActivity.speaking => 'Xon 正在讲解',
    VoiceActivity.idle => voiceStatus(c),
  };
}

String voiceStatus(ChatController c) {
  if (c.voiceConversation.pageError != null) return '语音已暂停';
  if (c.voiceStarting) return '正在连接语音…';
  if (c.interactions.any((i) => i['kind'] == 'approval')) return '需要你确认操作';
  if (c.dialoguePhase == 'question') return 'Xon 正在询问细节';
  if (c.dialogueSpeech.playback) return 'Xon 正在讲解';
  if (c.queuedVoiceDraft) return '补充已记下，等当前任务完成后发送';
  if (c.activeRun != null) return '正在处理，你也可以继续补充';
  if (c.dialoguePhase == 'waiting') return '正在等待回复…';
  return c.dialogueSpeech.transcript.trim().isEmpty ? '可以说话了' : '正在识别…';
}

/// Offstage keeps transcript position alive; neither view owns the room.
class VoiceOverlay extends StatelessWidget {
  final ChatController controller;
  final Widget child;
  const VoiceOverlay({
    super.key,
    required this.controller,
    required this.child,
  });
  @override
  Widget build(BuildContext context) => ChatRegion(
    listenable: controller,
    select: () => [
      controller.voiceConversation.pageVisible,
      controller.voiceConversation.fullScreen,
    ],
    builder: (context) {
      final voice = controller.voiceConversation;
      return PopScope(
        canPop: !voice.fullScreen,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || !voice.fullScreen) return;
          if (controller.voiceStarting || voice.pageError != null) {
            controller.endVoiceConversation();
          } else {
            voice.minimize();
          }
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: voice.fullScreen,
              child: TickerMode(enabled: !voice.fullScreen, child: child),
            ),
            if (voice.pageVisible)
              Offstage(
                offstage: !voice.fullScreen,
                child: TickerMode(
                  enabled: voice.fullScreen,
                  child: VoicePage(controller: controller),
                ),
              ),
          ],
        ),
      );
    },
  );
}

class VoicePage extends StatelessWidget {
  final ChatController controller;
  const VoicePage({super.key, required this.controller});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller, voice = c.voiceConversation;
      final failed = voice.pageError != null;
      final starting = c.voiceStarting;
      final setup = starting || failed;
      return Material(
        key: const ValueKey('voice-fullscreen'),
        color: voicePageBackground,
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 12, 0),
                child: SizedBox(
                  height: math.max(
                    56.0,
                    MediaQuery.textScalerOf(context).scale(20) * 1.4 + 16,
                  ),
                  child: NavigationToolbar(
                    centerMiddle: true,
                    leading: IconButton(
                      tooltip: setup ? '返回聊天' : '最小化语音',
                      onPressed: setup
                          ? c.endVoiceConversation
                          : voice.minimize,
                      icon: Icon(
                        setup
                            ? Icons.arrow_back_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: setup ? 24 : 30,
                      ),
                    ),
                    middle: Text(
                      c.assistantAvailable ? 'Xon 小助手' : 'Xon',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    trailing: setup
                        ? null
                        : TextButton.icon(
                            key: const ValueKey('voice-transcript-toggle'),
                            onPressed: voice.toggleTranscript,
                            icon: const Icon(
                              Icons.subtitles_outlined,
                              size: 20,
                            ),
                            label: Text(voice.showTranscript ? '收起文字' : '文字'),
                          ),
                  ),
                ),
              ),
              if (!setup && voice.showTranscript)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 10,
                  ),
                  child: Text(
                    fullScreenVoiceStatus(c),
                    style: const TextStyle(color: accent, fontSize: 13),
                  ),
                ),
              Expanded(
                child: setup
                    ? VoiceStartupView(
                        key: ValueKey(failed),
                        stage: c.voiceStartupStage,
                        error: voice.pageError,
                        avatar: const VoiceAvatar(
                          size: 150,
                          speaking: false,
                          waiting: false,
                        ),
                      )
                    : IndexedStack(
                        sizing: StackFit.expand,
                        index: voice.showTranscript ? 1 : 0,
                        children: [
                          LayoutBuilder(
                            builder: (context, box) => SingleChildScrollView(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                              ),
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: box.maxHeight,
                                  minWidth: math.max(0, box.maxWidth - 48),
                                ),
                                child: Column(
                                  mainAxisAlignment:
                                      c.interactions.isNotEmpty ||
                                          c.queuedVoiceDraft
                                      ? MainAxisAlignment.start
                                      : MainAxisAlignment.center,
                                  children: [
                                    if (c.interactions.isEmpty &&
                                        !c.queuedVoiceDraft)
                                      VoiceActivityMotion(
                                        activity: voiceActivity(c),
                                        enabled:
                                            voice.fullScreen &&
                                            !voice.showTranscript,
                                        child: VoiceAvatar(
                                          size: (box.maxHeight * .43).clamp(
                                            100.0,
                                            248.0,
                                          ),
                                          speaking: false,
                                          waiting: false,
                                        ),
                                      ),
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        top: 12,
                                        bottom: 16,
                                      ),
                                      child: VoiceInputWaveform(
                                        meter: voice.livekit.inputMeter,
                                      ),
                                    ),
                                    Text(
                                      fullScreenVoiceStatus(c),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontSize: 20,
                                        height: 1.45,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    Text(
                                      c.dialogueNote.isNotEmpty
                                          ? c.dialogueNote
                                          : voice
                                                .livekit
                                                .assistantHandoff
                                                .isNotEmpty
                                          ? voice.livekit.assistantHandoff
                                          : '停顿后自动发送 · 开口即可打断',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: muted,
                                        height: 1.5,
                                      ),
                                    ),
                                    VoiceLivePanels(
                                      controller: c,
                                      reserveStopSpace: true,
                                    ),
                                    const SizedBox(height: 20),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          VoiceTranscriptView(
                            turns: voice.livekit.assistantMode
                                ? const []
                                : voiceTurnsForChat(c),
                            liveState: Object.hash(
                              c.draft,
                              Object.hashAll(
                                c.interactions.map((i) => i['id']),
                              ),
                              voice.pageError,
                            ),
                            footer: [
                              if (voice.livekit.assistantMode)
                                for (final turn in voice.livekit.assistantTurns)
                                  ListTile(
                                    title: Text(
                                      turn['user'] == null ? 'Xon 小助手' : '你',
                                    ),
                                    subtitle: SelectableText(
                                      (turn['user'] ?? turn['reply']) as String,
                                    ),
                                  ),
                              VoiceLivePanels(controller: c),
                            ],
                          ),
                        ],
                      ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 22),
                child: setup
                    ? _VoiceSetupActions(controller: c, failed: failed)
                    : Column(
                        children: [
                          SizedBox(
                            height: 48,
                            child: c.dialogueSpeech.playback
                                ? TextButton.icon(
                                    onPressed: c.dialogueSpeech.cancel,
                                    icon: const Icon(Icons.skip_next_rounded),
                                    label: const Text('跳过播报'),
                                  )
                                : null,
                          ),
                          Tooltip(
                            message: '结束语音',
                            excludeFromSemantics: true,
                            child: FilledButton.icon(
                              key: const ValueKey('voice-end'),
                              onPressed: c.endVoiceConversation,
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xffc54039),
                                foregroundColor: Colors.white,
                                minimumSize: const Size(176, 56),
                              ),
                              icon: const Icon(Icons.call_end_rounded),
                              label: const Text('结束语音'),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _VoiceSetupActions extends StatelessWidget {
  final ChatController controller;
  final bool failed;
  const _VoiceSetupActions({required this.controller, required this.failed});

  @override
  Widget build(BuildContext context) {
    if (!failed) {
      return OutlinedButton(
        onPressed: controller.endVoiceConversation,
        style: OutlinedButton.styleFrom(
          foregroundColor: ink,
          side: const BorderSide(color: voiceStartupLine),
          minimumSize: const Size(176, 52),
        ),
        child: const Text('取消连接'),
      );
    }
    return Column(
      children: [
        FilledButton(
          onPressed: controller.canStartDialogue
              ? controller.retryVoiceConversation
              : null,
          style: FilledButton.styleFrom(
            backgroundColor: voiceStartupAccent,
            foregroundColor: Colors.white,
            minimumSize: const Size(176, 52),
          ),
          child: const Text('重试连接'),
        ),
        TextButton(
          onPressed: controller.endVoiceConversation,
          style: TextButton.styleFrom(foregroundColor: muted),
          child: const Text('返回聊天'),
        ),
      ],
    );
  }
}

class VoiceAvatar extends StatelessWidget {
  final double size;
  final bool speaking, waiting;
  const VoiceAvatar({
    super.key,
    required this.size,
    required this.speaking,
    required this.waiting,
  });
  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Xon 语音状态',
    image: true,
    child: TweenAnimationBuilder<double>(
      // Transition on real state changes, with no perpetual idle animation.
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 650),
      curve: Curves.easeInOut,
      tween: Tween(
        end: speaking
            ? 1
            : waiting
            ? .45
            : .15,
      ),
      child: ClipOval(
        child: Image.asset(
          'assets/branding/xon-voice-avatar-v1.png',
          width: size,
          height: size,
          cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
        ),
      ),
      builder: (context, value, child) => SizedBox.square(
        dimension: size,
        child: Transform.scale(
          scale: .96 + value * .04,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: accent.withValues(alpha: .12 + value * .2),
                width: 1.5,
              ),
            ),
            child: Padding(padding: EdgeInsets.all(size * .035), child: child),
          ),
        ),
      ),
    ),
  );
}

class VoiceMiniBar extends StatelessWidget {
  final ChatController controller;
  const VoiceMiniBar({super.key, required this.controller});
  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Container(
      key: const ValueKey('voice-mini-bar'),
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xffedf6f2),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              VoiceAvatar(
                size: 32,
                speaking: c.dialogueSpeech.playback,
                waiting: c.voiceStarting || c.activeRun != null,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  onTap: c.voiceConversation.expand,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      voiceStatus(c),
                      style: const TextStyle(fontSize: 13, height: 1.4),
                    ),
                  ),
                ),
              ),
              if (c.dialogueSpeech.playback)
                IconButton(
                  tooltip: '跳过播报',
                  onPressed: c.dialogueSpeech.cancel,
                  icon: const Icon(Icons.skip_next_rounded),
                ),
              IconButton(
                tooltip: '展开语音',
                onPressed: c.voiceConversation.expand,
                icon: const Icon(Icons.open_in_full_rounded, size: 19),
              ),
              IconButton(
                tooltip: '结束语音',
                onPressed: c.endVoiceConversation,
                icon: const Icon(Icons.close_rounded, size: 21),
              ),
            ],
          ),
          VoiceLivePanels(controller: c, interactions: false),
        ],
      ),
    );
  }
}

class VoiceLivePanels extends StatelessWidget {
  final ChatController controller;
  final bool interactions;
  final bool reserveStopSpace;
  const VoiceLivePanels({
    super.key,
    required this.controller,
    this.interactions = true,
    this.reserveStopSpace = false,
  });
  Future<void> edit(BuildContext context) async {
    final c = controller,
        conversation = c.conversationId,
        identity = c.identity;
    final value = await showDialog<String>(
      context: context,
      builder: (_) => _EditSupplementDialog(text: c.draft),
    );
    if (value != null &&
        c.conversationId == conversation &&
        identical(c.identity, identity)) {
      c.setDraft(value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (c.queuedVoiceDraft)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '待发送补充',
                  style: TextStyle(fontSize: 12, color: muted),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  c.draft,
                  style: const TextStyle(fontSize: 14, height: 1.5),
                ),
                Wrap(
                  alignment: WrapAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => edit(context),
                      child: const Text('编辑补充'),
                    ),
                    TextButton(
                      onPressed: c.cancelQueuedVoice,
                      child: const Text('取消补充'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        if (interactions)
          ...c.interactions.map(
            (i) => InteractionCard(
              key: ValueKey('voice-interaction:${i['id']}'),
              interaction: i,
              onRespond: c.respond,
              onRemember: c.rememberApproval,
              enabled: c.online,
              spokenAnswers: c.spokenAnswersFor(i),
              identity: c.identity,
            ),
          ),
        if (c.activeRun != null || reserveStopSpace)
          Visibility(
            visible: c.activeRun != null,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: TextButton(
              onPressed: c.online && c.activeRun != null ? c.stop : null,
              child: const Text(
                '停止电脑任务',
                style: TextStyle(color: muted, fontSize: 12),
              ),
            ),
          ),
      ],
    );
  }
}

class _EditSupplementDialog extends StatefulWidget {
  final String text;
  const _EditSupplementDialog({required this.text});
  @override
  State<_EditSupplementDialog> createState() => _EditSupplementDialogState();
}

class _EditSupplementDialogState extends State<_EditSupplementDialog> {
  late final input = TextEditingController(text: widget.text);
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('编辑补充'),
    content: TextField(
      controller: input,
      minLines: 2,
      maxLines: 5,
      autofocus: true,
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, input.text),
        child: const Text('转为手动发送'),
      ),
    ],
  );
}
