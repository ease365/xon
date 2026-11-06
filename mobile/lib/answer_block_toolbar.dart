import 'package:flutter/material.dart';

import 'features/chat/presentation/chat_palette.dart';

class AnswerBlockToolbar extends StatelessWidget {
  final String label;
  final List<Widget> actions;

  const AnswerBlockToolbar({
    super.key,
    required this.label,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.only(left: 14, right: 4),
    decoration: const BoxDecoration(
      color: Color(0xffeeeef0),
      border: Border(bottom: BorderSide(color: Color(0xffdcdcdf))),
    ),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: muted),
          ),
        ),
        ...actions,
      ],
    ),
  );
}
