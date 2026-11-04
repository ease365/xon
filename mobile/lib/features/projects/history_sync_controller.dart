import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../data.dart';

class HistorySyncContext {
  final ServerApi? api;
  final Object? identity;
  final String prefix, provider;
  final bool online, foreground;
  final Object? connectionEpoch;
  const HistorySyncContext(
    this.api,
    this.identity,
    this.prefix,
    this.provider,
    this.online,
    this.foreground, {
    this.connectionEpoch,
  });
}

class HistorySyncController extends ChangeNotifier {
  final HistorySyncContext Function() readContext;
  final LocalCache cache;
  final Future<void> Function() refresh;
  HistorySyncController({
    required this.readContext,
    required this.cache,
    required this.refresh,
  });
  Json? job;
  String? error;
  bool loading = false;
  bool _disposed = false;
  int _generation = 0;
  Timer? _timer;
  String? _workspace;
  HistorySyncContext? _context;
  bool get active => const ['queued', 'running'].contains(job?['status']);
  static String key(HistorySyncContext c, String id) =>
      '${c.prefix}:history-sync:${c.provider}:$id';
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  bool _current(HistorySyncContext c, int generation) {
    final next = readContext();
    if (_disposed || generation != _generation) return false;
    if (!identical(c.api, next.api) ||
        !identical(c.connectionEpoch, next.connectionEpoch) ||
        !identical(c.identity, next.identity) ||
        c.provider != next.provider ||
        !next.foreground) {
      _timer?.cancel();
      loading = false;
      error = '连接或页面状态已改变，同步结果待确认；恢复连接后请重试查询。';
      _notify();
      return false;
    }
    return true;
  }

  Future<void> start(String workspace) async {
    stopWatching();
    final c = readContext(), generation = _generation;
    _context = c;
    if (!c.online || c.api == null) {
      error = '请先连接电脑。';
      _notify();
      return;
    }
    _workspace = workspace;
    error = null;
    loading = true;
    job = null;
    _notify();
    try {
      final stored = await cache.read(key(c, workspace));
      if (!_current(c, generation)) return;
      final pending = stored is Map
          ? Map<String, dynamic>.from(stored)
          : <String, dynamic>{};
      final random = Random.secure();
      final request =
          pending['clientRequestId'] as String? ??
          List.generate(
            24,
            (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join();
      await cache.write(key(c, workspace), {'clientRequestId': request});
      if (!_current(c, generation)) return;
      final result = await c.api!.request(
        'POST',
        '/v1/workspaces/${Uri.encodeComponent(workspace)}/history-sync',
        {'provider': c.provider, 'clientRequestId': request},
      );
      if (!_current(c, generation)) return;
      job = Map<String, dynamic>.from(result['job'] as Map);
      await _received(c, generation, workspace);
    } catch (failure) {
      if (_current(c, generation)) {
        error = failure is ApiFailure
            ? failure.toString()
            : '同步结果未确认，请重试以查询原任务。';
      }
    } finally {
      if (_current(c, generation)) {
        loading = false;
        _notify();
      }
    }
  }

  Future<void> _received(
    HistorySyncContext c,
    int generation,
    String workspace,
  ) async {
    if (!_current(c, generation)) return;
    _notify();
    _timer?.cancel();
    _timer = null;
    if (active) {
      _timer = Timer(
        const Duration(seconds: 1),
        () => unawaited(_poll(c, generation, workspace)),
      );
    } else {
      await cache.write(key(c, workspace), null);
      if (!_current(c, generation)) return;
      await refresh();
    }
  }

  Future<void> _poll(
    HistorySyncContext c,
    int generation,
    String workspace,
  ) async {
    if (!_current(c, generation)) return;
    if (!readContext().online) {
      error = '连接已断开，任务状态待确认；重新连接后可重试查询。';
      _notify();
      return;
    }
    try {
      final result = await c.api!.request(
        'GET',
        '/v1/history-sync/${job!['id']}',
      );
      if (!_current(c, generation)) return;
      job = Map<String, dynamic>.from(result['job'] as Map);
      await _received(c, generation, workspace);
    } catch (failure) {
      if (_current(c, generation)) {
        error = failure is ApiFailure ? failure.toString() : '暂时无法查询同步进度，请重试。';
        _notify();
      }
    }
  }

  Future<void> cancel() async {
    if (!active || job == null || _workspace == null) return;
    final c = _context;
    if (c == null || !_current(c, _generation) || !readContext().online) return;
    _timer?.cancel();
    final generation = ++_generation;
    try {
      await c.api!.request('DELETE', '/v1/history-sync/${job!['id']}');
      if (_current(c, generation)) await _poll(c, generation, _workspace!);
    } catch (failure) {
      if (_current(c, generation)) {
        error = failure is ApiFailure ? failure.toString() : '取消结果未确认，请重试。';
        _notify();
      }
    }
  }

  void stopWatching() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    loading = false;
  }

  @override
  void dispose() {
    _disposed = true;
    stopWatching();
    super.dispose();
  }
}
