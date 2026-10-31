import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../chat/presentation/chat_palette.dart';
import '../voice_input_meter.dart';

enum VoiceActivity { idle, processing, speaking }

class VoiceActivityMotion extends StatefulWidget {
  final VoiceActivity activity;
  final bool enabled;
  final Widget child;
  const VoiceActivityMotion({
    super.key,
    required this.activity,
    required this.enabled,
    required this.child,
  });
  @override
  State<VoiceActivityMotion> createState() => _VoiceActivityMotionState();
}

class _VoiceActivityMotionState extends State<VoiceActivityMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController motion = AnimationController(vsync: this);
  VoiceActivity? running;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    sync();
  }

  @override
  void didUpdateWidget(VoiceActivityMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    sync();
  }

  void sync() {
    final activity =
        widget.enabled &&
            TickerMode.valuesOf(context).enabled &&
            !MediaQuery.disableAnimationsOf(context)
        ? widget.activity
        : VoiceActivity.idle;
    if (running == activity) return;
    running = activity;
    motion.stop();
    motion.value = 0;
    if (activity != VoiceActivity.idle) {
      motion.duration = Duration(
        milliseconds: activity == VoiceActivity.processing ? 2400 : 1200,
      );
      motion.repeat();
    }
  }

  @override
  void dispose() {
    motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: motion,
    child: RepaintBoundary(child: widget.child),
    builder: (context, child) => Transform.scale(
      key: const ValueKey('voice-activity-scale'),
      scale: running == VoiceActivity.idle
          ? 1
          : 1 +
                (running == VoiceActivity.processing ? .02 : .04) *
                    math.sin(motion.value * math.pi * 2),
      child: child,
    ),
  );
}

class VoiceInputWaveform extends StatelessWidget {
  final ValueListenable<VoiceInputFrame> meter;
  const VoiceInputWaveform({super.key, required this.meter});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<VoiceInputFrame>(
    valueListenable: meter,
    builder: (context, frame, _) => Semantics(
      label: frame.unavailable ? '音量反馈暂不可用' : '麦克风声音反馈',
      image: true,
      child: SizedBox(
        key: const ValueKey('voice-input-waveform'),
        height: 32,
        child: Center(
          child: frame.unavailable
              ? const Text(
                  '音量反馈暂不可用',
                  style: TextStyle(color: muted, fontSize: 12),
                )
              : CustomPaint(
                  size: const Size(112, 32),
                  painter: VoiceWaveformPainter(frame.bands),
                ),
        ),
      ),
    ),
  );
}

class VoiceWaveformPainter extends CustomPainter {
  final List<double> bands;
  VoiceWaveformPainter(this.bands);
  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < 7; i++) {
      final level = bands[i];
      final height = 4 + level * 24;
      final x = size.width / 2 + (i - 3) * 12;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(x, size.height / 2),
            width: 6,
            height: height,
          ),
          const Radius.circular(3),
        ),
        Paint()..color = level > 0 ? accent : muted.withValues(alpha: .35),
      );
    }
  }

  @override
  bool shouldRepaint(VoiceWaveformPainter oldDelegate) =>
      !listEquals(oldDelegate.bands, bands);
}
