import 'package:flutter/material.dart';

import 'features/chat/presentation/chat_palette.dart';

Future<T?> showXonBottomSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  backgroundColor: Colors.white,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
  ),
  builder: builder,
);

class XonSheetHeader extends StatelessWidget {
  final String title, closeTooltip;
  final List<Widget> actions;

  const XonSheetHeader({
    super.key,
    required this.title,
    required this.closeTooltip,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(title, style: pageTitleStyle)),
      ...actions,
      IconButton(
        tooltip: closeTooltip,
        onPressed: () => Navigator.pop(context),
        icon: const Icon(Icons.close_rounded, size: 21, color: muted),
      ),
    ],
  );
}
