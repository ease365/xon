import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../data.dart';

class AssistantFeed extends ChangeNotifier {
  PinnedServerApi? _api;
  WebSocket? _socket;
  Timer? _retry, _expiry;
  int _generation = 0, _attempt = 0, _cursor = 0;
  List<Json> offers = [];
  bool online = false;

  void connect(ServerApi? api) {
    if (identical(api, _api)) return;
    stop();
    if (api is! PinnedServerApi) return;
    _api = api;
    unawaited(_open(api, _generation));
  }

  void pathChanged() {
    final api = _api;
    if (api == null) return;
    _retry?.cancel();
    _attempt = 0;
    final previous = _socket;
    _socket = null;
    unawaited(_open(api, ++_generation));
    unawaited(previous?.close());
  }

  Future<void> _open(PinnedServerApi api, int generation) async {
    try {
      final socket = await api.connectAssistantSocket(_cursor);
      if (generation != _generation) {
        await socket.close();
        return;
      }
      _socket = socket;
      socket.pingInterval = const Duration(seconds: 20);
      await for (final message in socket) {
        if (generation != _generation) return;
        final event = jsonDecode(message as String) as Json;
        if (event['type'] != 'assistant.calls') continue;
        online = true;
        _cursor = event['cursor'] as int;
        _attempt = 0;
        offers = (event['calls'] as List).cast<Json>();
        _expire();
      }
      if (socket.closeCode == 4001) {
        _offline();
        return;
      }
    } catch (_) {
      // Chat has its own independent connection and recovery state.
    }
    if (generation != _generation) return;
    unawaited(_socket?.close());
    _socket = null;
    _offline();
    _retry?.cancel();
    if (_attempt < 3) {
      _retry = Timer(Duration(seconds: 1 << _attempt++), () {
        unawaited(_open(api, generation));
      });
    }
  }

  void _expire() {
    _expiry?.cancel();
    final now = DateTime.now();
    offers = offers.where((call) {
      final end = DateTime.tryParse(call['ringUntil'] as String? ?? '');
      return end != null && end.isAfter(now);
    }).toList();
    if (offers.isNotEmpty) {
      final end = offers
          .map((call) => DateTime.parse(call['ringUntil'] as String))
          .reduce((a, b) => a.isBefore(b) ? a : b);
      _expiry = Timer(end.difference(now), _expire);
    }
    notifyListeners();
  }

  void _offline() {
    if (!online) return;
    online = false;
    offers = [];
    _expiry?.cancel();
    notifyListeners();
  }

  void stop() {
    _generation++;
    _retry?.cancel();
    _expiry?.cancel();
    _attempt = 0;
    _cursor = 0;
    _api = null;
    unawaited(_socket?.close());
    _socket = null;
    if (online || offers.isNotEmpty) {
      online = false;
      offers = [];
      notifyListeners();
    }
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
