import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'core/errors/failure_details.dart';

/// A bounded journal independent of chat storage. Never accept payloads,
/// headers, exception messages, certificate material or conversation IDs.
class ConnectionDiagnostics {
  static const capacity = 300;
  final File? file;
  final String? appVersion;
  final Future<Map<String, dynamic>> Function()? networkReader;
  final _entries = <Map<String, dynamic>>[];
  int _sequence = 0;
  Future<void> _pending = Future.value();
  bool _saving = false, _dirty = false;
  bool persistenceFailed = false;

  ConnectionDiagnostics({this.file, this.networkReader, this.appVersion});

  Future<void> restore() async {
    if (file == null) return;
    try {
      if (!await file!.exists()) return;
      if (await file!.length() > 512 * 1024) {
        persistenceFailed = true;
        return;
      }
      final saved = jsonDecode(await file!.readAsString()) as Map;
      // Reapply the field whitelist even when reading our own file.
      for (final item in (saved['entries'] as List).take(capacity)) {
        final entry = _safeEntry(Map<String, dynamic>.from(item as Map));
        if (entry['id'] is! int || entry['time'] is! String) continue;
        _entries.add(entry);
        if ((entry['id'] as int) > _sequence) _sequence = entry['id'] as int;
      }
    } catch (_) {
      persistenceFailed = true;
    }
  }

  List<Map<String, dynamic>> get entries =>
      _entries.map((entry) => Map<String, dynamic>.of(entry)).toList();

  int record(
    String event, {
    String? origin,
    String? stage,
    String? operation,
    String? error,
    String? source,
    String? trigger,
    int? attempt,
    int? relatedId,
    int? elapsedMs,
    int? status,
    int? closeCode,
    int? errno,
    int? delayMs,
    bool? foreground,
    Map<String, dynamic>? network,
  }) {
    final id = ++_sequence;
    _entries.add(
      _safeEntry({
        'id': id,
        'time': DateTime.now().toUtc().toIso8601String(),
        'event': event,
        'origin': ?origin,
        'stage': ?stage,
        'operation': ?operation,
        'error': ?error,
        'source': ?source,
        'trigger': ?trigger,
        'attempt': ?attempt,
        'relatedId': ?relatedId,
        'elapsedMs': ?elapsedMs,
        'status': ?status,
        'closeCode': ?closeCode,
        'errno': ?errno,
        'delayMs': ?delayMs,
        'foreground': ?foreground,
        'network': ?network,
      }),
    );
    if (_entries.length > capacity) _entries.removeAt(0);
    _save();
    return id;
  }

  Future<Map<String, dynamic>?> captureNetwork(int relatedId) async {
    if (networkReader == null) return null;
    try {
      final network = await networkReader!().timeout(
        const Duration(seconds: 1),
      );
      record('network_snapshot', relatedId: relatedId, network: network);
      return Map<String, dynamic>.from(_entries.last['network'] as Map);
    } catch (_) {
      record('network_unavailable', relatedId: relatedId);
      return null;
    }
  }

  String export() => const JsonEncoder.withIndent('  ').convert({
    'schema': 1,
    'appVersion': appVersion ?? 'unknown',
    'persistenceFailed': persistenceFailed,
    'entries': entries,
  });

  Future<void> flush() => _pending;

  void _save() {
    if (file == null) return;
    _dirty = true;
    if (_saving) return;
    _saving = true;
    // Coalesce bursts into a single serialized atomic writer.
    _pending = Future<void>(() async {
      while (_dirty) {
        _dirty = false;
        try {
          final temporary = File('${file!.path}.tmp');
          await temporary.writeAsString(export(), flush: true);
          await temporary.rename(file!.path);
          persistenceFailed = false;
        } catch (_) {
          persistenceFailed = true;
        }
      }
      _saving = false;
    });
  }

  static Map<String, dynamic> _safeEntry(Map<String, dynamic> source) {
    final result = <String, dynamic>{};
    for (final key in [
      'id',
      'attempt',
      'relatedId',
      'elapsedMs',
      'status',
      'closeCode',
      'errno',
      'delayMs',
    ]) {
      if (source[key] is int) result[key] = source[key];
    }
    for (final key in ['event', 'stage', 'operation', 'error', 'trigger']) {
      final value = source[key];
      if (value is String && RegExp(r'^[a-z0-9_]{1,64}$').hasMatch(value)) {
        result[key] = value;
      }
    }
    if (FailureSource.values.any((value) => value.name == source['source'])) {
      result['source'] = source['source'];
    }
    final time = source['time'];
    if (time is String && DateTime.tryParse(time) != null && time.length < 40) {
      result['time'] = time;
    }
    final origin = Uri.tryParse(source['origin'] as String? ?? '');
    if (origin != null && origin.scheme == 'https' && origin.host.isNotEmpty) {
      // Strip user info, query, fragment and path even if a caller makes a mistake.
      result['origin'] = Uri(
        scheme: 'https',
        host: origin.host,
        port: origin.port,
      ).origin;
    }
    if (source['foreground'] is bool) {
      result['foreground'] = source['foreground'];
    }
    if (source['network'] case final Map network) {
      result['network'] = {
        if (const [
          'wifi',
          'cellular',
          'vpn',
          'ethernet',
          'other',
          'none',
        ].contains(network['transport']))
          'transport': network['transport'],
        for (final key in [
          'validated',
          'metered',
          'wifiAvailable',
          'wifiValidated',
          'powerSave',
        ])
          if (network[key] is bool) key: network[key],
        if (network['networkId'] is int) 'networkId': network['networkId'],
      };
    }
    return result;
  }
}

String connectionErrorKind(Object error) => switch (error) {
  TimeoutException() => 'timeout',
  HandshakeException() => 'tls_handshake',
  TlsException() => 'tls',
  SocketException() => 'socket',
  WebSocketException() => 'websocket',
  HttpException() => 'http',
  FormatException() => 'invalid_response',
  _ => 'other',
};

int? connectionErrno(Object error) =>
    error is SocketException ? error.osError?.errorCode : null;

String connectionOperation(String path) {
  final parts = Uri.parse(path).pathSegments;
  if (parts.length == 2 && parts.first == 'v1') {
    return switch (parts.last) {
      'host' => 'host',
      'workspaces' => 'workspaces',
      'conversations' => 'conversations',
      'events' => 'events',
      'pair' => 'pair',
      _ => 'other',
    };
  }
  if (parts.lastOrNull == 'snapshot') return 'snapshot';
  if (parts.length > 1 && parts[1] == 'speech') return 'speech';
  return 'other';
}
