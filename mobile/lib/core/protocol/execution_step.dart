import '../json.dart';

/// Shared step identities keep cached counts aligned with the process renderer.
({String key, String kind})? executionStepIdentity(Json event) {
  final type = event['type'] as String? ?? '';
  final p = event['payload'] as Map? ?? {};
  if (type.startsWith('reasoning.') || type.startsWith('message.')) {
    final kind = type.startsWith('reasoning.') ? 'thinking' : 'reply';
    return (key: '$kind:${p['messageId']}:${p['blockIndex'] ?? 0}', kind: kind);
  }
  if (type == 'tool.started' || type == 'tool.completed') {
    return (key: 'tool:${p['toolUseId']}', kind: 'tool');
  }
  if (type == 'model.request' || type == 'model.response') {
    return (key: 'model:${p['callId']}', kind: 'model');
  }
  if (type == 'model.error') {
    return (key: 'error:${p['callId']}', kind: 'modelError');
  }
  if (type == 'approval.requested' || type == 'question.requested') {
    return (
      key: 'interaction:${(p['interaction'] as Map?)?['id']}',
      kind: type == 'approval.requested' ? 'approval' : 'question',
    );
  }
  if (type == 'interaction.resolved') {
    return (key: 'interaction:${p['id']}', kind: 'approval');
  }
  if (const {
    'run.started',
    'run.completed',
    'run.failed',
    'run.cancelled',
    'run.interrupted',
  }.contains(type)) {
    return (key: type, kind: 'status');
  }
  return null;
}
