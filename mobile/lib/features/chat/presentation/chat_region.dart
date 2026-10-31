import 'package:flutter/material.dart';

/// A region retains an immutable selection because protocol maps are mutable.
/// Strings are retained by reference; execution bodies are never selected here.
Object? freezeChatSelection(Object? value) {
  if (value is Map) {
    return {for (final e in value.entries) e.key: freezeChatSelection(e.value)};
  }
  if (value is Iterable) {
    return value.map(freezeChatSelection).toList(growable: false);
  }
  return value;
}

bool sameChatSelection(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!sameChatSelection(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !sameChatSelection(a[key], b[key])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

class ChatRegion extends StatefulWidget {
  final Listenable listenable;
  final Object? Function() select;
  final WidgetBuilder builder;
  final VoidCallback? onChanged;
  const ChatRegion({
    super.key,
    required this.listenable,
    required this.select,
    required this.builder,
    this.onChanged,
  });
  @override
  State<ChatRegion> createState() => _ChatRegionState();
}

class _ChatRegionState extends State<ChatRegion> {
  Object? selection;
  @override
  void initState() {
    super.initState();
    selection = freezeChatSelection(widget.select());
    widget.listenable.addListener(changed);
  }

  @override
  void didUpdateWidget(covariant ChatRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(changed);
      widget.listenable.addListener(changed);
    }
    // Parent/local-state rebuilds are legitimate even if controller data is equal.
    selection = freezeChatSelection(widget.select());
  }

  void changed() {
    final next = freezeChatSelection(widget.select());
    if (sameChatSelection(selection, next)) return;
    selection = next;
    widget.onChanged?.call();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.listenable.removeListener(changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
