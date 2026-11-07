// ignore_for_file: invalid_use_of_internal_member
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
// SDK connection injection keeps self-signed LAN TLS scoped to this room.
// ignore: implementation_imports
import 'package:livekit_client/src/core/engine.dart';
// ignore: implementation_imports
import 'package:livekit_client/src/core/signal_client.dart';
// ignore: implementation_imports
import 'package:livekit_client/src/extensions.dart';
// ignore: implementation_imports
import 'package:livekit_client/src/internal/events.dart';
// ignore: implementation_imports
import 'package:livekit_client/src/support/websocket.dart';

import '../../data.dart';

class PinnedLiveKitOverrides extends HttpOverrides {
  final ServerIdentity identity;
  PinnedLiveKitOverrides(this.identity);
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(SecurityContext(withTrustedRoots: false))
        ..connectionTimeout = const Duration(seconds: 10)
        ..badCertificateCallback = (certificate, host, port) =>
            host == identity.url.host &&
            port == identity.url.port &&
            sha256.convert(certificate.der).toString().toUpperCase() ==
                identity.fingerprint;
}

Future<T> withLiveKitPin<T>(
  ServerIdentity identity,
  Future<T> Function() body,
) => HttpOverrides.runWithHttpOverrides(body, PinnedLiveKitOverrides(identity));

WebSocketConnector pinnedLiveKitConnector(ServerIdentity identity) =>
    (uri, {options, headers, networkOptions}) async {
      if (uri.scheme != 'wss' ||
          uri.host != identity.url.host ||
          uri.port != identity.url.port) {
        throw const HandshakeException('LiveKit endpoint changed');
      }
      final client = PinnedServerApi(identity);
      try {
        final socket = await WebSocket.connect(
          uri.toString(),
          headers: headers,
          customClient: client.client,
        ).timeout(const Duration(seconds: 15));
        return _PinnedSocket(socket, client, options);
      } catch (_) {
        client.close();
        rethrow;
      }
    };

lk.Room pinnedLiveKitRoom(
  ServerIdentity identity, {
  void Function(String)? onJoinMilestone,
}) {
  final signal = SignalClient(pinnedLiveKitConnector(identity));
  final engine = Engine(
    connectOptions: const lk.ConnectOptions(),
    roomOptions: const lk.RoomOptions(),
    signalClient: signal,
  );
  if (onJoinMilestone != null) {
    signal.events.once<SignalConnectedEvent>(
      (_) => onJoinMilestone('join_signal_ready'),
    );
    engine.events.once<EngineJoinResponseEvent>(
      (_) => onJoinMilestone('join_response_ready'),
    );
    engine.events.once<EnginePeerStateUpdatedEvent>(
      (_) => onJoinMilestone('join_media_ready'),
      filter: (event) => event.isPrimary && event.state.isConnected(),
    );
  }
  return lk.Room(
    engine: engine,
    roomOptions: const lk.RoomOptions(
      defaultAudioCaptureOptions: lk.AudioCaptureOptions(
        echoCancellation: true,
        noiseSuppression: true,
        autoGainControl: true,
      ),
    ),
  );
}

class _PinnedSocket extends LiveKitWebSocket {
  final WebSocket socket;
  _PinnedSocket(
    this.socket,
    PinnedServerApi client,
    WebSocketEventHandlers? handlers,
  ) {
    final subscription = socket.listen(
      handlers?.onData,
      onError: (Object error) => handlers?.onError?.call(error),
      onDone: () => handlers?.onDispose?.call(),
    );
    onDispose(() async {
      await subscription.cancel();
      await socket.close();
      client.close();
    });
  }
  @override
  void send(List<int> data) => socket.add(data);
}
