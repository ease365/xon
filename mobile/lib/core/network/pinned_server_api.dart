import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../connection_diagnostics.dart';
import '../json.dart';
import '../errors/api_failure.dart';
import 'server_identity.dart';
import 'server_api.dart';
import '../protocol/json_decoding.dart';
import 'relay/relay_proxy.dart';

class PinnedServerApi implements ServerApi {
  final ServerIdentity identity;
  final ConnectionDiagnostics? diagnostics;
  final TlsTunnel? tunnel;
  PinnedServerApi? _alternate;
  void Function()? onAlternateFailure;
  late final HttpClient client;
  Future<RelayProxy>? _proxy;
  bool _closed = false;
  PinnedServerApi(this.identity, {this.diagnostics, this.tunnel}) {
    // Empty trust roots force every peer through the fingerprint check, even for
    // a publicly trusted certificate. Secrets are sent only after TLS succeeds.
    client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = const Duration(seconds: 10)
      ..badCertificateCallback = (certificate, host, port) {
        final accepted =
            host == identity.url.host &&
            port == identity.url.port &&
            sha256.convert(certificate.der).toString().toUpperCase() ==
                identity.fingerprint;
        if (!accepted) {
          diagnostics?.record('tls_pin_rejected', origin: identity.url.origin);
        }
        return accepted;
      };
  }
  Future<void> _prepare() async {
    if (_closed) throw const SocketException('connection_closed');
    if (!identity.usingRelay) return;
    final proxy = await (_proxy ??= RelayProxy.start(identity, tunnel: tunnel));
    if (_closed) {
      proxy.close();
      throw const SocketException('connection_closed');
    }
    client.findProxy = (_) => proxy.address;
  }

  void useAlternate(PinnedServerApi? api) => _alternate = api;

  PinnedServerApi forkActivePath() {
    final path = _alternate ?? this;
    return PinnedServerApi(path.identity, tunnel: path.tunnel);
  }

  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    final alternate = _alternate;
    try {
      return await (alternate ?? this)._fixedRequest(method, path, body);
    } on Exception catch (error) {
      if (error is! SocketException &&
          error is! TimeoutException &&
          error is! TlsException &&
          error is! HttpException) {
        rethrow;
      }
      if (alternate != null) {
        if (identical(alternate, _alternate)) onAlternateFailure?.call();
      } else if (_alternate == null) {
        rethrow;
      }
      throw RoutedRequestFailure(error);
    }
  }

  Future<Json> _fixedRequest(String method, String path, Json? body) async {
    final watch = Stopwatch()..start();
    final operation = connectionOperation(path);
    final requestId = diagnostics?.record(
      'http_start',
      origin: identity.url.origin,
      operation: operation,
    );
    var stage = 'connect_tls';
    int? status;
    try {
      await _prepare();
      final timeout = Duration(
        seconds:
            path.startsWith('/v1/speech/') ||
                path.contains('/attachments/') ||
                path.endsWith('/title-suggestion')
            ? 55
            : 15,
      );
      final request = await client
          .openUrl(method, identity.url.resolve(path))
          .timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      if (identity.token.isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${identity.token}',
        );
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      stage = 'response_headers';
      final response = await request.close().timeout(timeout);
      status = response.statusCode;
      stage = 'response_body';
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      stage = 'decode';
      final value = decodeJsonObject(text);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ApiFailure(value['error'] as String? ?? 'request_failed');
      }
      diagnostics?.record(
        'http_ok',
        operation: operation,
        relatedId: requestId,
        status: status,
        elapsedMs: watch.elapsedMilliseconds,
      );
      return value;
    } catch (error) {
      diagnostics?.record(
        'http_failed',
        operation: operation,
        relatedId: requestId,
        stage: stage,
        status: status,
        elapsedMs: watch.elapsedMilliseconds,
        error: error is ApiFailure
            ? (error.code == 'unauthorized' ? 'unauthorized' : 'api_error')
            : connectionErrorKind(error),
        errno: connectionErrno(error),
      );
      rethrow;
    }
  }

  @override
  Stream<Json> events(String conversationId, int afterSeq) {
    final alternate = _alternate;
    if (alternate != null) return alternate.events(conversationId, afterSeq);
    // An async* generator can forward a pending connection error through
    // subscription.cancel(). Handle the handshake independently so navigation
    // can cancel immediately and a late socket is always closed or consumed.
    late StreamController<Json> controller;
    WebSocket? socket;
    StreamSubscription<dynamic>? subscription;
    var cancelled = false;
    final watch = Stopwatch()..start();
    int? socketId;
    Future<void> connect() async {
      try {
        final connected = await connectSocket('/v1/events');
        socketId = diagnostics?.record('events_open');
        socket = connected;
        if (cancelled) {
          await connected.close();
          return;
        }
        connected.add(
          jsonEncode({
            'type': 'subscribe',
            'conversationId': conversationId,
            'afterSeq': afterSeq,
          }),
        );
        subscription = connected.listen(
          (message) {
            if (cancelled) return;
            try {
              final value = decodeJsonObject(message as String);
              if (value['type'] == 'subscribed') {
                diagnostics?.record(
                  'events_subscribed',
                  relatedId: socketId,
                  elapsedMs: watch.elapsedMilliseconds,
                );
              }
              controller.add(value);
            } catch (_, stack) {
              diagnostics?.record('events_protocol_error', relatedId: socketId);
              controller.addError(
                EventConnectionFailure('events_protocol_error'),
                stack,
              );
            }
          },
          onError: (Object error, StackTrace stack) {
            if (!cancelled) {
              diagnostics?.record(
                'events_socket_error',
                relatedId: socketId,
                error: connectionErrorKind(error),
                errno: connectionErrno(error),
                closeCode: connected.closeCode,
                elapsedMs: watch.elapsedMilliseconds,
              );
              controller.addError(
                EventConnectionFailure(
                  'events_socket_error',
                  connected.closeCode,
                  error,
                ),
                stack,
              );
            }
          },
          onDone: () {
            if (!cancelled) {
              diagnostics?.record(
                'events_closed',
                relatedId: socketId,
                closeCode: connected.closeCode,
                elapsedMs: watch.elapsedMilliseconds,
              );
              controller.addError(
                EventConnectionFailure('events_closed', connected.closeCode),
              );
              unawaited(controller.close());
            }
          },
        );
      } catch (error, stack) {
        if (!cancelled) {
          controller.addError(error, stack);
          unawaited(controller.close());
        }
      }
    }

    controller = StreamController<Json>(
      onListen: () => unawaited(connect()),
      onCancel: () async {
        cancelled = true;
        diagnostics?.record('events_cancel', relatedId: socketId);
        await subscription?.cancel();
        await socket?.close();
      },
    );
    return controller.stream;
  }

  Future<WebSocket> connectSocket(String path) => _connectSocket(path);

  Future<WebSocket> connectAssistantSocket(int cursor) => (_alternate ?? this)
      ._connectSocket('/v1/assistant/events', query: {'after': '$cursor'});

  Future<WebSocket> _connectSocket(
    String path, {
    Map<String, String>? query,
  }) async {
    final watch = Stopwatch()..start();
    final id = diagnostics?.record(
      'socket_start',
      origin: identity.url.origin,
      operation: connectionOperation(path),
    );
    try {
      await _prepare();
      final socket = await WebSocket.connect(
        identity.url
            .replace(scheme: 'wss', path: path, queryParameters: query)
            .toString(),
        headers: {HttpHeaders.authorizationHeader: 'Bearer ${identity.token}'},
        customClient: client,
      ).timeout(const Duration(seconds: 15));
      diagnostics?.record(
        'socket_ok',
        relatedId: id,
        elapsedMs: watch.elapsedMilliseconds,
      );
      return socket;
    } catch (error) {
      diagnostics?.record(
        'socket_failed',
        relatedId: id,
        stage: 'websocket_upgrade',
        elapsedMs: watch.elapsedMilliseconds,
        error: connectionErrorKind(error),
        errno: connectionErrno(error),
      );
      rethrow;
    }
  }

  @override
  void close() {
    _closed = true;
    client.close(force: true);
    unawaited(_proxy?.then((proxy) => proxy.close()).catchError((Object _) {}));
  }
}

/// The request may have reached the host. The caller keeps its original ID.
class RoutedRequestFailure implements Exception {
  final Object cause;
  RoutedRequestFailure(this.cause);

  @override
  String toString() => cause.toString();
}
