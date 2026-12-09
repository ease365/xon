import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../server_identity.dart';

typedef TlsTunnel = Future<void> Function(Socket, StreamIterator<Uint8List>);

/// CONNECT carries the original TLS stream; the bridge never decrypts it.
class RelayProxy {
  final ServerIdentity identity;
  final ServerSocket _server;
  final TlsTunnel? _tunnel;
  final _sockets = <Socket>{};
  final _webSockets = <WebSocket>{};
  final _outerClients = <HttpClient>{};
  bool _closed = false;
  RelayProxy._(this.identity, this._server, this._tunnel) {
    _server.listen((socket) => unawaited(_handle(socket)));
  }
  static Future<RelayProxy> start(
    ServerIdentity identity, {
    TlsTunnel? tunnel,
  }) async {
    if (identity.relay == null) throw const FormatException('缺少中继连接信息');
    return RelayProxy._(
      identity,
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      tunnel,
    );
  }

  String get address => 'PROXY 127.0.0.1:${_server.port}';
  Future<void> _handle(Socket local) async {
    if (_closed || _sockets.length >= 16) {
      local.destroy();
      return;
    }
    _sockets.add(local);
    final outgoing = StreamIterator<Uint8List>(local);
    final outerClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    _outerClients.add(outerClient);
    WebSocket? ws;
    StreamIterator<dynamic>? incoming;
    try {
      // HttpServer parses authority-form IP targets as invalid URI schemes.
      final header = BytesBuilder(copy: false);
      String? text;
      while (text == null) {
        if (!await outgoing.moveNext().timeout(const Duration(seconds: 5))) {
          throw const SocketException('proxy_closed');
        }
        header.add(outgoing.current);
        if (header.length > 8192) {
          throw const FormatException('proxy_header_too_large');
        }
        final bytes = header.toBytes();
        final candidate = latin1.decode(bytes);
        final end = candidate.indexOf('\r\n\r\n');
        if (end >= 0) {
          if (end + 4 != bytes.length) {
            throw const FormatException('proxy_early_data');
          }
          text = candidate;
        }
      }
      final host = identity.url.host;
      final authority = host.contains(':') ? '[$host]' : host;
      final connect = text.split('\r\n').first;
      if (connect != 'CONNECT $authority:${identity.url.port} HTTP/1.1' &&
          connect != 'CONNECT $host:${identity.url.port} HTTP/1.1') {
        throw const FormatException('proxy_target_refused');
      }
      final tunnel = _tunnel;
      if (tunnel != null) {
        await tunnel(local, outgoing);
        return;
      }
      final relay = identity.relay!;
      final url = relay.url.replace(
        scheme: relay.url.scheme == 'https' ? 'wss' : 'ws',
        path: '/v1/connect',
      );
      ws = await WebSocket.connect(
        url.toString(),
        customClient: outerClient,
        compression: CompressionOptions.compressionOff,
      ).timeout(const Duration(seconds: 15));
      if (_closed) throw const SocketException('relay_closed');
      _webSockets.add(ws);
      ws.pingInterval = const Duration(seconds: 20);
      incoming = StreamIterator<dynamic>(ws);
      ws.add(
        jsonEncode({
          'type': 'connect',
          'v': 1,
          'hostId': relay.hostId,
          'credential': relay.credential,
        }),
      );
      if (!await incoming.moveNext().timeout(const Duration(seconds: 15)) ||
          incoming.current is! String ||
          jsonDecode(incoming.current as String)['type'] != 'ready') {
        throw const SocketException('relay_rejected');
      }
      if (_closed) throw const SocketException('relay_closed');
      await accept(local);
      final webSocket = ws, iterator = incoming;
      final outbound = webSocket.addStream(_chunks(outgoing));
      final inbound = () async {
        while (await iterator.moveNext()) {
          if (iterator.current is! List<int>) {
            throw const FormatException('invalid_relay_frame');
          }
          final bytes = iterator.current as List<int>;
          if (bytes.length > 65536) {
            throw const FormatException('relay_frame_too_large');
          }
          if (bytes.isEmpty) {
            await local.close();
            return;
          }
          local.add(bytes);
          await local.flush();
        }
        throw const SocketException('relay_closed');
      }();
      await Future.wait<void>([outbound, inbound], eagerError: true);
    } catch (_) {
      // Only transport failure is exposed; no credentials or remote frames enter logs.
    } finally {
      _sockets.remove(local);
      local.destroy();
      if (ws != null) {
        _webSockets.remove(ws);
        unawaited(ws.close());
      }
      if (incoming != null) unawaited(incoming.cancel());
      unawaited(outgoing.cancel());
      _outerClients.remove(outerClient);
      outerClient.close(force: true);
    }
  }

  static Future<void> accept(Socket socket) async {
    socket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
    await socket.flush();
  }

  Stream<Uint8List> _chunks(StreamIterator<Uint8List> iterator) async* {
    while (await iterator.moveNext()) {
      final bytes = iterator.current;
      for (var offset = 0; offset < bytes.length; offset += 65536) {
        yield Uint8List.sublistView(
          bytes,
          offset,
          (offset + 65536).clamp(0, bytes.length),
        );
      }
    }
    yield Uint8List(0);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final socket in _sockets) {
      socket.destroy();
    }
    for (final socket in _webSockets) {
      unawaited(socket.close());
    }
    for (final client in _outerClients) {
      client.close(force: true);
    }
    unawaited(_server.close());
  }
}
