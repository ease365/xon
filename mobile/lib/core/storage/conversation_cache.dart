import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../json.dart';
import '../errors/failure_details.dart';
import '../protocol/execution_step.dart';
import '../protocol/json_decoding.dart';
import 'local_cache.dart';
import 'transactional_cache.dart';

class CachedConversation {
  final Json? snapshot;
  final Map<String, Json> summaries;
  CachedConversation(this.snapshot, this.summaries);
}

class CachedExecution {
  final List<Json> events;
  final bool complete;
  CachedExecution(this.events, this.complete);
}

/// One serialized owner for snapshot/trace migration, append, deletion and clear.
/// SQLite commits each operation atomically; simple test caches may use read/write.
class ConversationCache {
  final LocalCache cache;
  final void Function(Object error)? onBackgroundFailure;
  ConversationCache(this.cache, {this.onBackgroundFailure});
  Future<void>? _pending;
  final _prepared = <String>{}, _deleted = <String>{};
  final _buffer = <String, Map<String, List<Json>>>{};
  Timer? _timer;
  int _epoch = 0;
  final _computerEpochs = <String, int>{};
  (int, int) _version(String scope) =>
      (_epoch, _computerEpochs[scope.split(':').first] ?? 0);
  static String snapshotKey(String scope) => scope;
  static String _indexKey(String scope) => '$scope:execution:index:v1';
  static String _runKey(String scope, String run) =>
      '$scope:execution:run:$run';
  static String _eventKey(String scope, String run, String digest) =>
      '$scope:execution:event:$run:$digest';

  Future<T> _serial<T>(Future<T> Function() action) {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    Future<T> execute() async {
      try {
        return await action();
      } finally {
        if (identical(_pending, done.future)) _pending = null;
        done.complete();
      }
    }

    return previous == null ? execute() : previous.then((_) => execute());
  }

  Future<T> _atomic<T>(Future<T> Function(LocalCache rows) action) =>
      cache is TransactionalCache
      ? (cache as TransactionalCache).transaction(action)
      : action(cache);
  Json _object(dynamic value) => Map<String, dynamic>.from(value as Map);
  Future<Json> _index(LocalCache rows, String scope) async {
    final saved = await rows.read(_indexKey(scope));
    if (saved == null) return {'version': 1, 'runs': <String, dynamic>{}};
    final index = _object(saved);
    if (index['version'] != 1 || index['runs'] is! Map) {
      throw const StorageFailure(FailureSource.cache, StorageOperation.read);
    }
    return {...index, 'runs': _object(index['runs'])};
  }

  Map<String, Json> _summaries(Json index) => {
    for (final entry in (index['runs'] as Map).entries)
      entry.key as String: _object(entry.value),
  };
  Future<Json?> _prepare(LocalCache rows, String scope) async {
    final value = await rows.read(snapshotKey(scope));
    if (value == null) return null;
    final snapshot = _object(value);
    if (snapshot['executionEvents'] != null &&
        snapshot['executionEvents'] is! Map) {
      throw const StorageFailure(FailureSource.cache, StorageOperation.read);
    }
    if (snapshot['executionEvents'] case final Map legacy) {
      for (final entry in legacy.entries) {
        // Legacy full traces may have an empty array; retain their loaded flag.
        await _save(
          rows,
          scope,
          entry.key as String,
          jsonRecords(entry.value),
          complete: true,
          verify: true,
        );
      }
      final clean = Map<String, dynamic>.of(snapshot)
        ..remove('executionEvents');
      await rows.write(snapshotKey(scope), clean);
      return clean;
    }
    return snapshot;
  }

  Future<CachedConversation> read(String scope) => _serial(() async {
    if (_deleted.contains(scope)) return CachedConversation(null, {});
    final result = await _atomic((rows) async {
      final snapshot = await _prepare(rows, scope);
      return CachedConversation(
        snapshot,
        _summaries(await _index(rows, scope)),
      );
    });
    _prepared.add(scope);
    return result;
  });
  Future<void> writeSnapshot(String scope, Json snapshot) async {
    final version = _version(scope);
    await flush();
    return _serial(() async {
      if (version != _version(scope) || _deleted.contains(scope)) return;
      await _atomic((rows) async {
        if (!_prepared.contains(scope)) await _prepare(rows, scope);
        // Never overwrite an unmigrated legacy trace supplied by a caller.
        if (snapshot['executionEvents'] != null &&
            snapshot['executionEvents'] is! Map) {
          throw const StorageFailure(
            FailureSource.cache,
            StorageOperation.read,
          );
        }
        if (snapshot['executionEvents'] case final Map legacy) {
          for (final entry in legacy.entries) {
            await _save(
              rows,
              scope,
              entry.key as String,
              jsonRecords(entry.value),
              complete: true,
              verify: true,
            );
          }
        }
        await rows.write(
          snapshotKey(scope),
          Map<String, dynamic>.of(snapshot)..remove('executionEvents'),
        );
      });
      _prepared.add(scope);
    });
  }

  Future<Json> _save(
    LocalCache rows,
    String scope,
    String run,
    List<Json> events, {
    required bool complete,
    bool verify = false,
  }) async {
    final index = await _index(rows, scope);
    final saved = await rows.read(_runKey(scope, run));
    final manifest = saved == null ? <String, dynamic>{} : _object(saved);
    final entries = _object(manifest['entries'] ?? {});
    final steps = _object(manifest['steps'] ?? {});
    for (var i = 0; i < events.length; i++) {
      final event = events[i];
      final seq = event['seq'];
      final slot = seq is int ? 'seq:$seq' : 'legacy:$i';
      final encoded = jsonEncode(event);
      final digest = sha256.convert(utf8.encode(encoded)).toString();
      final previous = entries[slot] as Map?;
      final key = _eventKey(scope, run, digest);
      if (previous?['digest'] != digest) {
        await rows.write(key, event);
        if (previous?['digest'] case final String old) {
          if (!entries.entries.any(
            (e) => e.key != slot && (e.value as Map)['digest'] == old,
          )) {
            await rows.write(_eventKey(scope, run, old), null);
          }
        }
      }
      if (verify && jsonEncode(await rows.read(key)) != encoded) {
        throw const StorageFailure(FailureSource.cache, StorageOperation.write);
      }
      entries[slot] = {
        'digest': digest,
        'seq': seq,
        'order': previous?['order'] ?? entries.length,
      };
      final step = executionStepIdentity(event);
      if (step != null) steps.putIfAbsent(step.key, () => step.kind);
    }
    final loaded = complete || manifest['complete'] == true;
    final summary = <String, dynamic>{
      'models': steps.values.where((kind) => kind == 'model').length,
      'tools': steps.values.where((kind) => kind == 'tool').length,
      'steps': steps.length,
      'complete': loaded,
    };
    final nextManifest = {
      'entries': entries,
      'steps': steps,
      'complete': loaded,
    };
    await rows.write(_runKey(scope, run), nextManifest);
    (index['runs'] as Json)[run] = summary;
    await rows.write(_indexKey(scope), index);
    if (verify &&
        (jsonEncode(await rows.read(_runKey(scope, run))) !=
                jsonEncode(nextManifest) ||
            jsonEncode(await rows.read(_indexKey(scope))) !=
                jsonEncode(index))) {
      throw const StorageFailure(FailureSource.cache, StorageOperation.write);
    }
    return summary;
  }

  Future<Json> saveExecution(
    String scope,
    String run,
    List<Json> events, {
    required bool complete,
  }) async {
    final version = _version(scope);
    await flush();
    return _serial(() async {
      if (version != _version(scope) || _deleted.contains(scope)) return {};
      return _atomic(
        (rows) => _save(rows, scope, run, events, complete: complete),
      );
    });
  }

  Future<CachedExecution?> readExecution(String scope, String run) =>
      _serial(() async {
        if (_deleted.contains(scope)) return null;
        return _atomic((rows) async {
          final saved = await rows.read(_runKey(scope, run));
          if (saved == null) return null;
          final manifest = _object(saved);
          final entries = (manifest['entries'] as Map).values
              .map(_object)
              .toList();
          final sequenced = entries.every((e) => e['seq'] is int);
          entries.sort(
            (a, b) => ((a[sequenced ? 'seq' : 'order']) as int).compareTo(
              b[sequenced ? 'seq' : 'order'] as int,
            ),
          );
          final events = <Json>[];
          for (final entry in entries) {
            final value = await rows.read(
              _eventKey(scope, run, entry['digest'] as String),
            );
            if (value == null) {
              throw const StorageFailure(
                FailureSource.cache,
                StorageOperation.read,
              );
            }
            events.add(_object(value));
          }
          return CachedExecution(events, manifest['complete'] == true);
        });
      });
  void append(String scope, String run, Json event) {
    if (_deleted.contains(scope)) return;
    (_buffer.putIfAbsent(
      scope,
      () => {},
    )).putIfAbsent(run, () => []).add(Map.of(event));
    _timer ??= Timer(const Duration(milliseconds: 200), () {
      _timer = null;
      unawaited(
        flush().catchError((Object error) {
          onBackgroundFailure?.call(error);
        }),
      );
    });
  }

  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    final batch = Map<String, Map<String, List<Json>>>.of(_buffer);
    _buffer.clear();
    if (batch.isEmpty) return _pending ?? Future.value();
    final versions = {for (final scope in batch.keys) scope: _version(scope)};
    return _serial(
      () => _atomic((rows) async {
        for (final scope in batch.entries) {
          if (versions[scope.key] != _version(scope.key) ||
              _deleted.contains(scope.key)) {
            continue;
          }
          for (final run in scope.value.entries) {
            await _save(rows, scope.key, run.key, run.value, complete: false);
          }
        }
      }),
    ).catchError((Object error, StackTrace stack) {
      for (final scope in batch.entries) {
        if (versions[scope.key] != _version(scope.key) ||
            _deleted.contains(scope.key)) {
          continue;
        }
        for (final run in scope.value.entries) {
          final pending = _buffer
              .putIfAbsent(scope.key, () => {})
              .putIfAbsent(run.key, () => []);
          pending.insertAll(0, run.value);
        }
      }
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<void> remove(String scope, {Map<String, dynamic> related = const {}}) {
    _deleted.add(scope);
    _buffer.remove(scope);
    _prepared.remove(scope);
    return _serial(
      () => _atomic((rows) async {
        final index = await _index(rows, scope);
        for (final run in (index['runs'] as Map).keys) {
          final value = await rows.read(_runKey(scope, run as String));
          if (value is Map) {
            for (final entry in (value['entries'] as Map).values) {
              await rows.write(
                _eventKey(scope, run, (entry as Map)['digest'] as String),
                null,
              );
            }
          }
          await rows.write(_runKey(scope, run), null);
        }
        await rows.write(_indexKey(scope), null);
        await rows.write(snapshotKey(scope), null);
        for (final entry in related.entries) {
          await rows.write(entry.key, entry.value);
        }
      }),
    );
  }

  Future<void> clear({String? computer}) {
    bool matches(String key) =>
        computer == null || key.startsWith('$computer:');
    if (computer == null) {
      _epoch++;
    } else {
      _computerEpochs.update(computer, (value) => value + 1, ifAbsent: () => 1);
    }
    _buffer.removeWhere((key, _) => matches(key));
    if (_buffer.isEmpty) {
      _timer?.cancel();
      _timer = null;
    }
    return _serial(() async {
      await cache.clear(computer: computer);
      _prepared.removeWhere(matches);
    });
  }

  void dispose() {
    unawaited(
      flush().catchError((Object error) {
        onBackgroundFailure?.call(error);
      }),
    );
  }
}
