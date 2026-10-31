import '../../../core/json.dart';

class ChatMessageGroup {
  final List<Json> parts;
  final int endIndex;
  const ChatMessageGroup(this.parts, this.endIndex);
}

/// Only consecutive assistant segments with a known, equal runId are merged.
Iterable<ChatMessageGroup> groupChatMessages(List<Json> messages) sync* {
  for (var index = 0; index < messages.length; index++) {
    final first = messages[index], run = first['runId'];
    final parts = <Json>[first];
    if (first['role'] != 'user' && run is String) {
      while (index + 1 < messages.length) {
        final next = messages[index + 1];
        if (next['role'] == 'user' || next['runId'] != run) break;
        parts.add(next);
        index++;
      }
    }
    yield ChatMessageGroup(parts, index);
  }
}
