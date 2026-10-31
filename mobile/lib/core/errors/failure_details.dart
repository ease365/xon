import 'dart:async';
import 'dart:io';

import 'api_failure.dart';
import '../network/server_api.dart';

enum FailureSource { network, request, protocol, cache, identity, unknown }

enum StorageOperation { open, read, write, clear }

/// Only fixed categories belong in diagnostics, never the original exception.
class StorageFailure implements Exception {
  final FailureSource source;
  final StorageOperation operation;
  const StorageFailure(this.source, this.operation);
  String get code => '${source.name}_${operation.name}_failed';
  @override
  String toString() => code;
}

class ProtocolFailure extends FormatException {
  const ProtocolFailure() : super('Invalid Xon response');
}

FailureSource failureSource(Object error) => switch (error) {
  StorageFailure(:final source) => source,
  ApiFailure() => FailureSource.request,
  FormatException() => FailureSource.protocol,
  TimeoutException() ||
  SocketException() ||
  TlsException() ||
  WebSocketException() ||
  HttpException() ||
  EventConnectionFailure() => FailureSource.network,
  _ => FailureSource.unknown,
};

Future<T> guardStorage<T>(
  FailureSource source,
  StorageOperation operation,
  Future<T> Function() action,
) async {
  try {
    return await action();
  } on StorageFailure {
    rethrow;
  } catch (_, stack) {
    Error.throwWithStackTrace(StorageFailure(source, operation), stack);
  }
}
