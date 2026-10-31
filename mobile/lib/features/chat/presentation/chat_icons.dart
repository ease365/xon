import 'package:flutter/material.dart';

import 'chat_palette.dart';

class NewConversationIcon extends StatelessWidget {
  final double size;
  const NewConversationIcon({super.key, this.size = 24});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _NewConversationPainter(IconTheme.of(context).color!),
  );
}

class _NewConversationPainter extends CustomPainter {
  final Color color;
  const _NewConversationPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(13, 4.5)
        ..lineTo(5.5, 4.5)
        ..quadraticBezierTo(3.5, 4.5, 3.5, 6.5)
        ..lineTo(3.5, 18.5)
        ..quadraticBezierTo(3.5, 20.5, 5.5, 20.5)
        ..lineTo(17.5, 20.5)
        ..quadraticBezierTo(19.5, 20.5, 19.5, 18.5)
        ..lineTo(19.5, 11),
      pen,
    );
    canvas.drawPath(
      Path()
        ..moveTo(10, 14)
        ..lineTo(10.8, 10.8)
        ..lineTo(18.8, 2.8)
        ..quadraticBezierTo(19.6, 2, 20.4, 2.8)
        ..lineTo(21.2, 3.6)
        ..quadraticBezierTo(22, 4.4, 21.2, 5.2)
        ..lineTo(13.2, 13.2)
        ..close()
        ..moveTo(17.2, 4.4)
        ..lineTo(19.6, 6.8),
      pen,
    );
  }

  @override
  bool shouldRepaint(_NewConversationPainter oldDelegate) =>
      color != oldDelegate.color;
}

class OutlineMicrophoneIcon extends StatelessWidget {
  const OutlineMicrophoneIcon({super.key});
  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(25),
    painter: _OutlineMicrophonePainter(IconTheme.of(context).color ?? muted),
  );
}

class _OutlineMicrophonePainter extends CustomPainter {
  final Color color;
  const _OutlineMicrophonePainter(this.color);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(8.5, 2, 15.5, 14.5),
        const Radius.circular(3.5),
      ),
      pen,
    );
    canvas.drawPath(
      Path()
        ..moveTo(5.5, 10.5)
        ..lineTo(5.5, 12)
        ..cubicTo(5.5, 16.4, 8, 18.5, 12, 18.5)
        ..cubicTo(16, 18.5, 18.5, 16.4, 18.5, 12)
        ..lineTo(18.5, 10.5)
        ..moveTo(12, 18.5)
        ..lineTo(12, 22)
        ..moveTo(8.5, 22)
        ..lineTo(15.5, 22),
      pen,
    );
  }

  @override
  bool shouldRepaint(_OutlineMicrophonePainter oldDelegate) =>
      color != oldDelegate.color;
}
