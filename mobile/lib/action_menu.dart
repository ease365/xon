import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'features/chat/presentation/chat_palette.dart';

const destructiveColor = Color(0xffff3b30);
const destructiveConfirmStyle = ButtonStyle(
  backgroundColor: WidgetStatePropertyAll(dangerText),
  foregroundColor: WidgetStatePropertyAll(Colors.white),
);

PopupMenuItem<String> actionMenuItem(
  String value,
  String label,
  IconData icon, {
  bool enabled = true,
  bool destructive = false,
}) {
  final color = !enabled
      ? const Color(0xffb5b5ba)
      : destructive
      ? dangerText
      : ink;
  return PopupMenuItem<String>(
    value: value,
    enabled: enabled,
    child: Row(
      children: [
        Icon(
          icon,
          size: 20,
          color: enabled && destructive ? destructiveColor : color,
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(label, style: TextStyle(fontSize: 14, color: color)),
        ),
      ],
    ),
  );
}

Future<String?> showActionMenu({
  required BuildContext context,
  required Rect anchor,
  required List<PopupMenuEntry<String>> items,
  bool allowBackgroundInteraction = false,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  return Navigator.of(context).push<String>(
    _ActionMenuRoute(
      anchor: anchor,
      items: items,
      themes: InheritedTheme.capture(
        from: context,
        to: Navigator.of(context).context,
      ),
      label: MaterialLocalizations.of(context).popupMenuLabel,
      dismissLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      allowBackgroundInteraction: allowBackgroundInteraction,
    ),
  );
}

Rect actionMenuAnchor(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  final overlay =
      Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
}

class ActionMenuButton extends StatelessWidget {
  final List<PopupMenuEntry<String>> Function() items;
  final ValueChanged<String> onSelected;
  final String tooltip;
  final bool enabled;
  final bool allowBackgroundInteraction;
  const ActionMenuButton({
    super.key,
    required this.items,
    required this.onSelected,
    required this.tooltip,
    this.enabled = true,
    this.allowBackgroundInteraction = false,
  });

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    icon: const Icon(Icons.more_horiz),
    onPressed: enabled
        ? () async {
            final action = await showActionMenu(
              context: context,
              anchor: actionMenuAnchor(context),
              items: items(),
              allowBackgroundInteraction: allowBackgroundInteraction,
            );
            if (action != null && context.mounted) onSelected(action);
          }
        : null,
  );
}

class _ActionMenuRoute extends PopupRoute<String> {
  final Rect anchor;
  final List<PopupMenuEntry<String>> items;
  final CapturedThemes themes;
  final String label, dismissLabel;
  final bool reducedMotion;
  final bool allowBackgroundInteraction;
  _ActionMenuRoute({
    required this.anchor,
    required this.items,
    required this.themes,
    required this.label,
    required this.dismissLabel,
    required this.reducedMotion,
    required this.allowBackgroundInteraction,
  });

  @override
  Color? get barrierColor => Colors.transparent;
  @override
  bool get barrierDismissible => true;
  @override
  String get barrierLabel => dismissLabel;
  @override
  Widget buildModalBarrier() => allowBackgroundInteraction
      ? const SizedBox.shrink()
      : super.buildModalBarrier();
  @override
  Duration get transitionDuration =>
      Duration(milliseconds: reducedMotion ? 0 : 220);
  @override
  Duration get reverseTransitionDuration =>
      Duration(milliseconds: reducedMotion ? 0 : 150);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final padding = MediaQuery.paddingOf(context);
    final insets = EdgeInsets.fromLTRB(
      padding.left + 8,
      padding.top + 8,
      padding.right + 8,
      math.max(padding.bottom, MediaQuery.viewInsetsOf(context).bottom) + 8,
    );
    return CustomSingleChildLayout(
      delegate: _MenuLayout(anchor, insets),
      child: TapRegion(
        enabled: allowBackgroundInteraction,
        onTapUpOutside: (_) {
          // Popping a route cancels active pointers. Wait until the drag ends
          // so the very first gesture can scroll the conversation underneath.
          if (isCurrent) navigator?.pop();
        },
        child: themes.wrap(
          FadeTransition(
            key: const ValueKey('action-menu-fade'),
            opacity: animation.drive(CurveTween(curve: Curves.easeOutCubic)),
            child: ScaleTransition(
              key: const ValueKey('action-menu-scale'),
              alignment: Alignment.topRight,
              scale: animation
                  .drive(CurveTween(curve: Curves.easeOutCubic))
                  .drive(Tween(begin: .90, end: 1.0)),
              child: Semantics(
                role: ui.SemanticsRole.menu,
                scopesRoute: true,
                namesRoute: true,
                explicitChildNodes: true,
                label: label,
                child: Material(
                  key: const ValueKey('action-menu-surface'),
                  color: Colors.white,
                  surfaceTintColor: Colors.transparent,
                  elevation: 6,
                  shadowColor: const Color(0x33000000),
                  borderRadius: BorderRadius.circular(18),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: ListBody(children: items),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuLayout extends SingleChildLayoutDelegate {
  final Rect anchor;
  final EdgeInsets insets;
  _MenuLayout(this.anchor, this.insets);
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: math.min(
          240,
          math.max(0, constraints.maxWidth - insets.horizontal),
        ),
        maxWidth: math.min(
          280,
          math.max(0, constraints.maxWidth - insets.horizontal),
        ),
        maxHeight: math.max(0, constraints.maxHeight - insets.vertical),
      );
  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = (anchor.right - childSize.width).clamp(
      insets.left,
      math.max(insets.left, size.width - insets.right - childSize.width),
    );
    var y = anchor.bottom + 4;
    if (y + childSize.height > size.height - insets.bottom) {
      y = anchor.top - childSize.height - 4;
    }
    y = y.clamp(
      insets.top,
      math.max(insets.top, size.height - insets.bottom - childSize.height),
    );
    return Offset(x.toDouble(), y.toDouble());
  }

  @override
  bool shouldRelayout(_MenuLayout oldDelegate) =>
      anchor != oldDelegate.anchor || insets != oldDelegate.insets;
}
