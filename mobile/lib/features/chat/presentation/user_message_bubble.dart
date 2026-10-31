import 'package:flutter/material.dart';

import 'chat_palette.dart';

/// Shared user-message appearance for chat and the read-only voice projection.
class UserMessageBubble extends StatelessWidget {
  final Widget child;
  const UserMessageBubble({super.key, required this.child});
  static const textStyle = TextStyle(fontSize: 15, height: 1.5);

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerRight,
    child: Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * .82,
      ),
      margin: const EdgeInsets.only(bottom: 28),
      padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
      decoration: BoxDecoration(
        color: soft,
        borderRadius: BorderRadius.circular(23),
      ),
      child: child,
    ),
  );
}
