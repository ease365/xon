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
        height: 40,
        child: Center(
          child: frame.unavailable
              ? const Text(
                  '音量反馈暂不可用',
                  style: TextStyle(color: muted, fontSize: 12),
                )
              : CustomPaint(
                  size: const Size(124, 40),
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
    final level = bands.fold(0.0, math.max);
    final middle = size.height / 2;
    final inset = size.width * .045;
    final span = size.width - inset * 2;
    final amplitude = size.height * .4 * level;
    final path = Path()..moveTo(inset, middle);
    if (level == 0) {
      path.lineTo(inset + span, middle);
    } else {
      const segments = 64;
      for (var step = 1; step <= segments; step++) {
        final position = step / segments;
        path.lineTo(
          inset + position * span,
          middle - amplitude * math.sin(position * 4 * math.pi),
        );
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = level == 0 ? const Color(0xffa7b2ac) : const Color(0xff373a3d)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(VoiceWaveformPainter oldDelegate) =>
      !listEquals(oldDelegate.bands, bands);
}
