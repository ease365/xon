import 'core/json.dart';
import 'core/protocol/execution_step.dart';

// Consolidate deltas and tool results without guessing model request boundaries.
List<Json> executionTimeline(List<Json> events) {
  final steps = <String, Json>{};
  for (final event in events) {
    final type = event['type'] as String? ?? '';
    final p = Map<String, dynamic>.from(event['payload'] as Map? ?? {});
    final identity = executionStepIdentity(event);
    if (identity == null) continue;
    final key = identity.key;
    final kind = type == 'interaction.resolved'
        ? (steps[key]?['kind'] as String? ?? identity.kind) : identity.kind;
    final step = steps.putIfAbsent(
      key,
      () => {
        'id': key,
        'kind': kind,
        'order': steps.length,
        'at': p['at'] ?? event['createdAt'],
        'complete': false,
      },
    );
    if (kind == 'thinking' || kind == 'reply') {
      step['text'] = type.endsWith('.completed')
          ? p['text']
          : '${step['text'] ?? ''}${p['text'] ?? ''}';
      step['complete'] = type.endsWith('.completed');
    } else if (kind == 'tool') {
      if (type == 'tool.started') {
        step['name'] = p['toolName'];
        step['input'] = p['input'];
      } else {
        step['result'] = p['content'];
        step['complete'] = true;
        step['failed'] = p['isError'] == true;
      }
    } else if (kind == 'model') {
      step[type == 'model.request' ? 'request' : 'response'] = p;
      step['name'] = p['model'];
      if (type == 'model.request' || step['at'] == null) {
        step['at'] = p['at'] ?? event['createdAt'];
      }
      if (type == 'model.response') step['complete'] = true;
    } else if (kind == 'approval' || kind == 'question') {
      if (type.endsWith('.requested')) {
        step['input'] = p['interaction'];
      } else {
        step['result'] = p['decision'];
        step['complete'] = true;
      }
    } else {
      step['type'] = type;
      step['input'] = p;
      step['complete'] = true;
    }
  }
  final result = steps.values.toList();
  if (result.every(
    (s) => DateTime.tryParse(s['at'] as String? ?? '') != null,
  )) {
    result.sort((a, b) {
      final at = DateTime.tryParse(a['at'] as String? ?? '');
      final bt = DateTime.tryParse(b['at'] as String? ?? '');
      if (at != null && bt != null) {
        final order = at.compareTo(bt);
        if (order != 0) return order;
      }
      return (a['order'] as int).compareTo(b['order'] as int);
    });
  }
  return result;
}
