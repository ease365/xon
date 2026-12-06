import 'dart:collection';

import '../../core/json.dart';

const activeStatuses = {
  'queued',
  'starting',
  'running',
  'waiting_input',
  'waiting_approval',
  'cancelling',
};

const terminalStatuses = {'completed', 'failed', 'cancelled', 'interrupted'};

/// Projects the same run state from submission replies, snapshots and events.
class ConversationRuns {
  final _runs = <Json>[];
  final _interactions = <Json>[];
  late final runs = UnmodifiableListView(_runs);
  late final interactions = UnmodifiableListView(_interactions);
  Json? _active;
  Json? get active => _active;

  Json? forId(Object? id) => _runs.where((run) => run['id'] == id).firstOrNull;

  void restore(Iterable<Json> runs, Iterable<Json> interactions) {
    _runs
      ..clear()
      ..addAll(runs);
    _interactions
      ..clear()
      ..addAll(interactions.where((item) => item['status'] == 'pending'));
    _active = _runs
        .where((run) => activeStatuses.contains(run['status']))
        .firstOrNull;
  }

  void clear() => restore(const [], const []);

  void accept(Json run) {
    final index = _runs.indexWhere((item) => item['id'] == run['id']);
    if (index == -1) {
      _runs.add(run);
      _updateActive(run);
      return;
    }
    // A streamed event may already have advanced this run past the reply.
    final current = _runs[index];
    final merged = {...run, ...current};
    if (terminalStatuses.contains(run['status']) &&
        !terminalStatuses.contains(current['status'])) {
      merged['status'] = run['status'];
      merged['error'] = run['error'];
    }
    _runs[index] = merged;
    _updateActive(merged);
  }

  void apply(Json event) {
    final type = event['type'] as String;
    final id = event['runId'];
    if (id is! String) return;
    final payload = event['payload'] as Json;
    if (type == 'files.summary' || type == 'model.effective') {
      final run = forId(id);
      if (run != null) {
        if (type == 'files.summary') run['fileChanges'] = payload;
        if (type == 'model.effective') run['effectiveModel'] = payload['model'];
      }
      return;
    }
    var status = switch (type) {
      'run.started' => 'running',
      'run.queued' ||
      'run.starting' ||
      'run.cancelling' ||
      'run.completed' ||
      'run.failed' ||
      'run.cancelled' ||
      'run.interrupted' => type.substring(4),
      'question.requested' => 'waiting_input',
      'approval.requested' => 'waiting_approval',
      'interaction.resolved' => 'running',
      _ => null,
    };
    if (status == null &&
        !const {
          'message.delta',
          'message.completed',
          'reasoning.delta',
          'reasoning.completed',
          'tool.started',
          'tool.completed',
          'run.progress',
        }.contains(type)) {
      return;
    }
    var run = forId(id);
    if (run == null) {
      run = {'id': id, 'status': status ?? 'running'};
      _runs.add(run);
    }
    if (activeStatuses.contains(status) &&
        terminalStatuses.contains(run['status']) &&
        type != 'interaction.resolved') {
      return;
    }
    switch (type) {
      case 'interaction.resolved':
        _interactions.removeWhere((item) => item['id'] == payload['id']);
        if (!activeStatuses.contains(run['status']) ||
            run['status'] == 'cancelling') {
          return;
        }
        final remaining = _interactions.where((item) => item['runId'] == id);
        status = remaining.any((item) => item['kind'] == 'question')
            ? 'waiting_input'
            : remaining.isNotEmpty
            ? 'waiting_approval'
            : 'running';
      case 'question.requested':
      case 'approval.requested':
        _interactions.add(payload['interaction'] as Json);
    }
    if (status != null) run['status'] = status;
    final at = event['createdAt'];
    if (type == 'run.queued') {
      if (at is String) run['createdAt'] ??= at;
      run['model'] = payload['model'];
      run['voiceSessionId'] = payload['voiceSessionId'];
    }
    run['lastActivityType'] = type;
    if (type == 'run.progress') run['progress'] = payload;
    if (at is String) run['lastActivityAt'] = at;
    if (terminalStatuses.contains(status)) {
      run['error'] = payload['reason'];
      run['endedAt'] = run['error'] == 'host_restarted' ? null : at;
    }
    _updateActive(run);
  }

  void _updateActive(Json run) {
    final status = run['status'];
    if (activeStatuses.contains(status)) {
      _active = run;
    } else if (terminalStatuses.contains(status)) {
      final id = run['id'];
      if (_active?['id'] == id) _active = null;
      _interactions.removeWhere((item) => item['runId'] == id);
    }
  }
}
