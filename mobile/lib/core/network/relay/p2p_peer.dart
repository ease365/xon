import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../pinned_server_api.dart';
import 'relay_proxy.dart';

const _maxChunk = 16 * 1024;
const _window = 256 * 1024;
const _data = 1, _credit = 2, _fin = 3;
const _closedSocket = SocketException('p2p_closed');

/// One peer connection for the selected host. Each CONNECT gets its own
/// ordered channel so a large upload does not share a byte stream with WSS.
class P2pPeer {
  final void Function() onClosed;
  final _streams = <_PeerStream>{};
  RTCPeerConnection? _peer;
  WebSocket? _signal;
  RTCDataChannel? _bootstrap;
  bool _closed = false;

  P2pPeer(this.onClosed);

  bool get closed => _closed;

  Future<void> establish(PinnedServerApi relay, String? stun) async {
    final peer = await createPeerConnection({
      'iceServers': [
        if (stun != null) {'urls': stun},
      ],
      'sdpSemantics': 'unified-plan',
    });
    if (_closed) {
      await peer.dispose();
      throw _closedSocket;
    }
    _peer = peer;
    peer.onIceConnectionState = (state) {
      if (state == RTCIceConnectionState.RTCIceConnectionStateFailed ||
          state == RTCIceConnectionState.RTCIceConnectionStateDisconnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateClosed) {
        close();
      }
    };
    final gathered = Completer<void>();
    peer.onIceGatheringState = (state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !gathered.isCompleted) {
        gathered.complete();
      }
    };
    final bootstrap = await peer.createDataChannel(
      'xon-bootstrap-v1',
      RTCDataChannelInit()..id = -1,
    );
    if (_closed) {
      await bootstrap.close();
      throw _closedSocket;
    }
    _bootstrap = bootstrap;
    final opened = Completer<void>();
    bootstrap.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen &&
          !opened.isCompleted) {
        opened.complete();
      }
    };
    // The Flutter plugin's default offer requests audio and video.
    await peer.setLocalDescription(await peer.createOffer({}));
    if (await peer.getIceGatheringState() !=
        RTCIceGatheringState.RTCIceGatheringStateComplete) {
      await gathered.future.timeout(const Duration(seconds: 6));
    }
    final offer = await peer.getLocalDescription();
    if (_closed) throw _closedSocket;
    final signal = await relay.connectSocket('/v1/p2p');
    if (_closed) {
      await signal.close();
      throw _closedSocket;
    }
    _signal = signal;
    final response = Completer<Object?>();
    signal.listen(
      (value) {
        if (!response.isCompleted) response.complete(value);
      },
      onError: (Object _) {
        if (!response.isCompleted) response.complete(null);
      },
      onDone: () {
        if (!response.isCompleted) response.complete(null);
      },
    );
    signal.add(jsonEncode({'v': 1, 'type': 'offer', 'sdp': offer?.sdp}));
    final raw = await response.future.timeout(const Duration(seconds: 6));
    if (raw is! String || raw.length > 36 * 1024) {
      throw const FormatException('p2p_answer');
    }
    final answer = jsonDecode(raw);
    if (answer is! Map ||
        answer['v'] != 1 ||
        answer['type'] != 'answer' ||
        answer['sdp'] is! String ||
        _closed) {
      throw const FormatException('p2p_answer');
    }
    await peer.setRemoteDescription(
      RTCSessionDescription(answer['sdp'] as String, 'answer'),
    );
    if (bootstrap.state != RTCDataChannelState.RTCDataChannelOpen) {
      await opened.future.timeout(const Duration(seconds: 6));
    }
    if (_closed) throw _closedSocket;
  }

  void finishSignaling() {
    final signal = _signal;
    _signal = null;
    if (signal != null) _dispose(signal.close);
  }

  Future<void> tunnel(Socket socket, StreamIterator<Uint8List> outgoing) async {
    if (_closed || _streams.length >= 16) throw _closedSocket;
    final stream = _PeerStream(socket);
    _streams.add(stream);
    try {
      final channel = await _peer!.createDataChannel(
        'xon-tls-v1',
        RTCDataChannelInit()..id = -1,
      );
      await stream.run(channel, outgoing);
    } finally {
      _streams.remove(stream);
      stream.close();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final stream in _streams) {
      stream.close();
    }
    finishSignaling();
    final bootstrap = _bootstrap;
    final peer = _peer;
    _bootstrap = null;
    _peer = null;
    _dispose(() async {
      try {
        await bootstrap?.close();
      } finally {
        await peer?.dispose();
      }
    });
    onClosed();
  }
}

void _dispose(Future<dynamic> Function() release) {
  unawaited(
    Future<void>(() async {
      try {
        await release();
      } catch (_) {
        // Native objects can already be gone after disposal or network loss.
      }
    }),
  );
}

class _PeerStream {
  final Socket _socket;
  RTCDataChannel? _channel;
  final _incoming = Queue<Uint8List>();
  Completer<void> _incomingChanged = Completer<void>();
  Completer<void> _outgoingChanged = Completer<void>();
  int _sendCredit = 0, _receiveCredit = 0;
  bool _closed = false, _remoteEnded = false;

  _PeerStream(this._socket);

  void _wakeIncoming() {
    _incomingChanged.complete();
    _incomingChanged = Completer<void>();
  }

  void _wakeOutgoing() {
    _outgoingChanged.complete();
    _outgoingChanged = Completer<void>();
  }

  Future<void> run(
    RTCDataChannel channel,
    StreamIterator<Uint8List> input,
  ) async {
    if (_closed) {
      await channel.close();
      return;
    }
    _channel = channel;
    channel.onMessage = _receive;
    channel.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelClosing ||
          state == RTCDataChannelState.RTCDataChannelClosed) {
        close();
      }
    };
    // The host's initial credit means its TCP socket reached the TLS server.
    await _waitForCredit().timeout(const Duration(seconds: 3));
    await RelayProxy.accept(_socket);
    await _grant(_window);
    await Future.wait<void>([
      _sendSocket(input),
      _writeSocket(),
    ], eagerError: true);
  }

  void _receive(RTCDataChannelMessage message) {
    if (_closed) return;
    if (!message.isBinary || message.binary.isEmpty) {
      close();
      return;
    }
    final bytes = message.binary;
    final size = bytes.length - 1;
    switch (bytes[0]) {
      case _credit when size == 4:
        final amount = ByteData.sublistView(bytes).getUint32(1);
        if (amount == 0 || _sendCredit + amount > _window) break;
        _sendCredit += amount;
        _wakeOutgoing();
        return;
      case _data
          when !_remoteEnded &&
              size > 0 &&
              size <= _maxChunk &&
              size <= _receiveCredit:
        _receiveCredit -= size;
        _incoming.add(Uint8List.sublistView(bytes, 1));
        _wakeIncoming();
        return;
      case _fin when !_remoteEnded && size == 0:
        _remoteEnded = true;
        _incoming.add(Uint8List(0));
        _wakeIncoming();
        return;
    }
    close();
  }

  Future<void> _waitForCredit() async {
    while (!_closed && _sendCredit == 0) {
      await _outgoingChanged.future;
    }
    if (_closed) throw _closedSocket;
  }

  Future<void> _sendSocket(StreamIterator<Uint8List> input) async {
    while (await input.moveNext()) {
      final bytes = input.current;
      var offset = 0;
      while (offset < bytes.length) {
        await _waitForCredit();
        final size = (bytes.length - offset)
            .clamp(0, _maxChunk)
            .clamp(0, _sendCredit);
        final frame = Uint8List(size + 1)..[0] = _data;
        frame.setRange(1, frame.length, bytes, offset);
        _sendCredit -= size;
        offset += size;
        await _send(frame);
      }
    }
    await _send(Uint8List.fromList([_fin]));
  }

  Future<void> _writeSocket() async {
    while (!_closed) {
      if (_incoming.isEmpty) {
        await _incomingChanged.future;
        continue;
      }
      final bytes = _incoming.removeFirst();
      if (bytes.isEmpty) {
        await _socket.close();
        return;
      }
      _socket.add(bytes);
      await _socket.flush();
      if (!_remoteEnded) await _grant(bytes.length);
    }
  }

  Future<void> _grant(int amount) async {
    final frame = Uint8List(5)..[0] = _credit;
    ByteData.sublistView(frame).setUint32(1, amount);
    _receiveCredit += amount;
    await _send(frame);
  }

  Future<void> _send(Uint8List bytes) async {
    final channel = _channel;
    if (_closed ||
        channel == null ||
        (channel.bufferedAmount ?? 0) > _window * 2) {
      throw _closedSocket;
    }
    await channel.send(RTCDataChannelMessage.fromBinary(bytes));
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
    _incoming.clear();
    _wakeIncoming();
    _wakeOutgoing();
    final channel = _channel;
    if (channel != null) _dispose(channel.close);
  }
}
