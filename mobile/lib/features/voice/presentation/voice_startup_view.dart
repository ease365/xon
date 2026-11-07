import 'dart:async';

import 'package:flutter/material.dart';

import '../../chat/presentation/chat_palette.dart';
import '../livekit_speech.dart';

const voicePageBackground = Color(0xfff8fbfa);
const voiceStartupAccent = Color(0xff245d4c);
const voiceStartupLine = Color(0xffd5e1dc);

class VoiceStartupView extends StatefulWidget {
  final VoiceStartupStage? stage;
  final String? error;
  final Widget avatar;
  const VoiceStartupView({
    super.key,
    required this.stage,
    required this.error,
    required this.avatar,
  });

  @override
  State<VoiceStartupView> createState() => _VoiceStartupViewState();
}

class _VoiceStartupViewState extends State<VoiceStartupView> {
  Timer? _revealTimer, _slowTimer;
  bool _showSteps = false, _slow = false;

  @override
  void initState() {
    super.initState();
    if (widget.error == null) {
      _revealTimer = Timer(const Duration(milliseconds: 400), () {
        setState(() => _showSteps = true);
      });
      _waitForStage();
    }
  }

  void _waitForStage() {
    _slowTimer?.cancel();
    _slow = false;
    _slowTimer = Timer(const Duration(seconds: 2), () {
      setState(() => _slow = true);
    });
  }

  @override
  void didUpdateWidget(VoiceStartupView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.error != null) {
      _revealTimer?.cancel();
      _slowTimer?.cancel();
    } else if (widget.stage != oldWidget.stage) {
      _waitForStage();
    }
  }

  @override
  void dispose() {
    _revealTimer?.cancel();
    _slowTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stage = widget.stage, error = widget.error;
    final title = error != null
        ? stage == null
              ? '语音已暂停'
              : '语音连接失败'
        : _slow && stage != null
        ? '正在${_stepLabel(stage)}'
        : '正在准备语音';
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          (box.maxHeight * .075).clamp(24.0, 52.0),
          24,
          20,
        ),
        child: Column(
          children: [
            widget.avatar,
            const SizedBox(height: 24),
            Semantics(
              liveRegion: true,
              child: Column(
                children: [
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 23,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 7),
                  Text(
                    error ?? (_slow ? '这一步比平时久一点，请稍等' : '接通后就可以说话'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: muted, height: 1.5),
                  ),
                ],
              ),
            ),
            if (stage != null && (_showSteps || error != null)) ...[
              const SizedBox(height: 28),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 257),
                child: _VoiceStartupSteps(stage: stage, failed: error != null),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _stepLabel(VoiceStartupStage stage) => switch (stage) {
  VoiceStartupStage.conversation => '同步对话',
  VoiceStartupStage.room => '准备房间',
  VoiceStartupStage.audio => '连接音频',
  VoiceStartupStage.microphone => '启用麦克风',
};

class _VoiceStartupSteps extends StatelessWidget {
  final VoiceStartupStage stage;
  final bool failed;
  const _VoiceStartupSteps({required this.stage, required this.failed});

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      const Positioned(
        top: 23,
        bottom: 23,
        left: 11.5,
        width: 1,
        child: ColoredBox(color: voiceStartupLine),
      ),
      Column(
        children: [
          for (final step in VoiceStartupStage.values)
            _buildStep(context, step),
        ],
      ),
    ],
  );

  Widget _buildStep(BuildContext context, VoiceStartupStage step) {
    final current = step == stage;
    final done = step.index < stage.index;
    final label = current
        ? failed
              ? '失败'
              : '进行中'
        : done
        ? '已完成'
        : '等待';
    final color = current
        ? failed
              ? dangerText
              : voiceStartupAccent
        : done
        ? ink
        : muted;
    final Widget marker;
    if (done) {
      marker = const CircleAvatar(
        backgroundColor: Color(0xffe4f1eb),
        child: Icon(Icons.check_rounded, color: voiceStartupAccent, size: 15),
      );
    } else if (current && failed) {
      marker = const CircleAvatar(
        backgroundColor: Color(0xfffaeae5),
        child: Icon(Icons.priority_high_rounded, color: dangerText, size: 16),
      );
    } else if (current) {
      marker = CircularProgressIndicator(
        value: MediaQuery.disableAnimationsOf(context) ? .7 : null,
        color: voiceStartupAccent,
        backgroundColor: voiceStartupLine,
        strokeWidth: 2,
      );
    } else {
      marker = Center(
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: voiceStartupLine, width: 1.5),
          ),
        ),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 46),
      child: Row(
        children: [
          ExcludeSemantics(
            child: SizedBox.square(
              dimension: 24,
              child: ColoredBox(color: voicePageBackground, child: marker),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _stepLabel(step),
              style: TextStyle(
                color: color,
                fontSize: 15,
                fontWeight: current ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(color: current ? color : muted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
