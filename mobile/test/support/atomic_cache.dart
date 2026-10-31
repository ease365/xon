import 'dart:convert';

import 'package:xon/data.dart';

import 'memory.dart';

class AtomicMemoryCache extends MemoryCache implements TransactionalCache {
  final writes = <String>[], reads = <String>[];
  int? failWrite;
  int? skipWrite;
  int _writeNumber = 0;
  void reset({int? failAt}) {
    writes.clear();
    reads.clear();
    _writeNumber = 0;
    failWrite = failAt;
  }

  @override
  Future<T> transaction<T>(Future<T> Function(LocalCache rows) action) async {
    final staged = _Staged(this)
      ..values.addAll(jsonDecode(jsonEncode(values)) as Map<String, dynamic>);
    final result = await action(staged);
    values
      ..clear()
      ..addAll(staged.values);
    return result;
  }
}

class _Staged extends MemoryCache {
  final AtomicMemoryCache owner;
  _Staged(this.owner);
  @override
  Future<dynamic> read(String key) async {
    owner.reads.add(key);
    return super.read(key);
  }

  @override
  Future<void> write(String key, dynamic value) async {
    owner.writes.add(key);
    if (++owner._writeNumber == owner.failWrite) {
      throw const StorageFailure(FailureSource.cache, StorageOperation.write);
    }
    if (owner._writeNumber != owner.skipWrite) await super.write(key, value);
  }
}
