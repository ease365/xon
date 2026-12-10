part of 'conversation_cache.dart';

/// Each event body and its ordering metadata are independent rows.
/// The per-run row contains only counters and the next insertion order.
class _ExecutionCache {
  static String _indexKey(String scope) => '$scope:execution:index:v1';
  static String _runKey(String scope, String run) =>
      '$scope:execution:run:$run';
  static String _slots(String scope, String run) =>
      '$scope:execution:slot:$run:';
  static String _bodies(String scope, String run) =>
      '$scope:execution:event:v2:$run:';
  static String _steps(String scope, String run) =>
      '$scope:execution:step:$run:';
  static String _legacyBody(String scope, String run, String digest) =>
      '$scope:execution:event:$run:$digest';

  static const _readFailure = StorageFailure(
    FailureSource.cache,
    StorageOperation.read,
  );
  static const _writeFailure = StorageFailure(
    FailureSource.cache,
    StorageOperation.write,
  );
  static Json _object(Object? value) =>
      value is Map ? Json.from(value) : throw _readFailure;
  static String _digest(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  Future<Json> _index(LocalCache rows, String scope) async {
    final saved = await rows.read(_indexKey(scope));
    if (saved == null) return {'version': 1, 'runs': <String, dynamic>{}};
    final index = _object(saved);
    if (index['version'] != 1 || index['runs'] is! Map) throw _readFailure;
    return {...index, 'runs': _object(index['runs'])};
  }

  Future<Map<String, Json>> summaries(LocalCache rows, String scope) async => {
    for (final entry in (await _index(rows, scope))['runs'].entries)
      entry.key as String: _object(entry.value),
  };

  Future<void> _write(
    LocalCache rows,
    String key,
    Object value,
    bool verify,
  ) async {
    await rows.write(key, value);
    if (verify && jsonEncode(await rows.read(key)) != jsonEncode(value)) {
      throw _writeFailure;
    }
  }

  Future<Json?> _loadRun(LocalCache rows, String scope, String run) async {
    final key = _runKey(scope, run);
    final stored = await rows.read(key);
    if (stored == null) return null;
    final runInfo = _object(stored);
    if (runInfo['version'] == 2) return runInfo;

    // Convert the previous split format only when this run is used. The caller
    // holds a cache transaction so the old trace survives any interrupted write.
    final entries = _object(runInfo['entries']);
    final steps = _object(runInfo['steps']);
    final legacy = <String>{};
    var nextOrder = 0;
    for (final entry in entries.entries) {
      final descriptor = _object(entry.value);
      final oldKey = _legacyBody(scope, run, descriptor['digest'] as String);
      final event = _object(await rows.read(oldKey));
      if (_digest(jsonEncode(event)) != descriptor['digest']) {
        throw _readFailure;
      }
      await _write(rows, _bodies(scope, run) + entry.key, event, true);
      await _write(rows, _slots(scope, run) + entry.key, descriptor, true);
      final order = descriptor['order'] as int;
      if (order >= nextOrder) nextOrder = order + 1;
      legacy.add(oldKey);
    }
    for (final step in steps.entries) {
      await _write(
        rows,
        _steps(scope, run) + step.key,
        step.value as String,
        true,
      );
    }
    final migrated = <String, dynamic>{
      'version': 2,
      'nextOrder': nextOrder,
      'models': steps.values.where((kind) => kind == 'model').length,
      'tools': steps.values.where((kind) => kind == 'tool').length,
      'steps': steps.length,
      'complete': runInfo['complete'] == true,
    };
    await _write(rows, key, migrated, true);
    for (final oldKey in legacy) {
      await rows.write(oldKey, null);
    }
    return migrated;
  }

  Future<Json> save(
    LocalCache rows,
    String scope,
    String run,
    List<Json> events, {
    required bool complete,
    bool verify = false,
  }) async {
    final runInfo =
        await _loadRun(rows, scope, run) ??
        {
          'version': 2,
          'nextOrder': 0,
          'models': 0,
          'tools': 0,
          'steps': 0,
          'complete': false,
        };
    var order = runInfo['nextOrder'] as int;
    for (var i = 0; i < events.length; i++) {
      final event = events[i];
      final seq = event['seq'];
      final slot = seq is int ? 'seq:$seq' : 'legacy:$i';
      final slotKey = _slots(scope, run) + slot;
      final bodyKey = _bodies(scope, run) + slot;
      final prior = await rows.read(slotKey) as Map?;
      final digest = _digest(jsonEncode(event));
      if (prior?['digest'] != digest) {
        await _write(rows, bodyKey, event, verify);
        await _write(rows, slotKey, {
          'digest': digest,
          'seq': seq,
          'order': prior?['order'] ?? order++,
        }, verify);
      } else if (verify &&
          jsonEncode(await rows.read(bodyKey)) != jsonEncode(event)) {
        throw _writeFailure;
      }
      final step = executionStepIdentity(event);
      if (step == null) continue;
      final stepKey = _steps(scope, run) + step.key;
      if (await rows.read(stepKey) != null) continue;
      await _write(rows, stepKey, step.kind, verify);
      runInfo['steps'] = (runInfo['steps'] as int) + 1;
      if (step.kind == 'model') {
        runInfo['models'] = (runInfo['models'] as int) + 1;
      }
      if (step.kind == 'tool') runInfo['tools'] = (runInfo['tools'] as int) + 1;
    }
    runInfo['nextOrder'] = order;
    runInfo['complete'] = complete || runInfo['complete'] == true;
    final summary = <String, dynamic>{
      'models': runInfo['models'],
      'tools': runInfo['tools'],
      'steps': runInfo['steps'],
      'complete': runInfo['complete'],
    };
    await _write(rows, _runKey(scope, run), runInfo, verify);
    final index = await _index(rows, scope);
    final runs = index['runs'] as Json;
    if (jsonEncode(runs[run]) != jsonEncode(summary)) {
      runs[run] = summary;
      await _write(rows, _indexKey(scope), index, verify);
    }
    return summary;
  }

  Future<CachedExecution?> read(
    LocalCache rows,
    String scope,
    String run,
  ) async {
    final info = await _loadRun(rows, scope, run);
    if (info == null) return null;
    final prefix = _slots(scope, run);
    final entries = <(String, Json)>[];
    for (final key in await rows.keysWithPrefix(prefix)) {
      entries.add((
        key.substring(prefix.length),
        _object(await rows.read(key)),
      ));
    }
    if (entries.length != info['nextOrder']) throw _readFailure;
    final order = entries.every((entry) => entry.$2['seq'] is int)
        ? 'seq'
        : 'order';
    entries.sort((a, b) => (a.$2[order] as int).compareTo(b.$2[order] as int));
    final events = <Json>[];
    for (final entry in entries) {
      events.add(_object(await rows.read(_bodies(scope, run) + entry.$1)));
    }
    return CachedExecution(events, info['complete'] == true);
  }

  Future<void> remove(LocalCache rows, String scope) async {
    final index = await _index(rows, scope);
    for (final run in (index['runs'] as Map).keys.cast<String>()) {
      final key = _runKey(scope, run);
      final info = await rows.read(key);
      if (info is Map && info['version'] != 2) {
        for (final entry in _object(info['entries']).values) {
          await rows.write(
            _legacyBody(scope, run, _object(entry)['digest'] as String),
            null,
          );
        }
      }
      for (final prefix in [
        _slots(scope, run),
        _steps(scope, run),
        _bodies(scope, run),
      ]) {
        for (final row in await rows.keysWithPrefix(prefix)) {
          await rows.write(row, null);
        }
      }
      await rows.write(key, null);
    }
    await rows.write(_indexKey(scope), null);
  }
}
