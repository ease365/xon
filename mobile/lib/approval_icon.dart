import 'package:flutter/material.dart';
import 'features/chat/presentation/chat_palette.dart' show muted;

class ApprovalModeIcon extends StatelessWidget {
  final String mode;
  final double size;
  const ApprovalModeIcon({super.key, required this.mode, this.size = 24});

  @override
  Widget build(BuildContext context) => mode == 'full'
      ? Icon(Icons.lock_open_rounded, size: size)
      : CustomPaint(
          size: Size.square(size),
          painter: _ShieldPainter(
            IconTheme.of(context).color ?? muted,
            mode == 'assist',
          ),
        );
}

class _ShieldPainter extends CustomPainter {
  final Color color;
  final bool checked;
  const _ShieldPainter(this.color, this.checked);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final shield = Path()
      ..moveTo(12, 2.8)
      ..lineTo(19.4, 6)
      ..lineTo(18.7, 13.2)
      ..cubicTo(18.3, 17.1, 15.3, 19.9, 12, 21.4)
      ..cubicTo(8.7, 19.9, 5.7, 17.1, 5.3, 13.2)
      ..lineTo(4.6, 6)
      ..close();
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.1
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(shield, pen);
    if (checked) {
      canvas.drawPath(
        Path()
          ..moveTo(8.4, 11.8)
          ..lineTo(11, 14.3)
          ..lineTo(15.8, 9.3),
        pen,
      );
    }
  }

  @override
  bool shouldRepaint(_ShieldPainter oldDelegate) =>
      color != oldDelegate.color || checked != oldDelegate.checked;
}
