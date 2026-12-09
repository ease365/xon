import 'dart:async';
import 'dart:io';

import '../../core/network/pinned_server_api.dart';
import '../../core/network/relay/p2p_peer.dart';
import '../../core/network/server_identity.dart';

enum HostPath { relay, direct, p2p }

typedef CommitPath = bool Function();

/// Owns one bounded probe per foreground connection cycle. The saved pairing
/// continues to select relay and never receives the probe's transient route.
class AutomaticHostPath {
  final void Function() onLost;
  final _probing = <PinnedServerApi>{};
  PinnedServerApi? _relay, _active;
  P2pPeer? _peer;
  bool _attempted = false;
  int _generation = 0;

  HostPath path = HostPath.relay;
  Uri? get directOrigin =>
      path == HostPath.direct ? _active?.identity.url : null;

  AutomaticHostPath(this.onLost);

  Future<void> probe(
    PinnedServerApi relay,
    Object? policy,
    Future<bool> Function(PinnedServerApi, CommitPath) activate,
  ) async {
    if (_attempted || policy is! Map || policy['v'] != 1) return;
    _attempted = true;
    _relay = relay;
    relay.onAlternateFailure = onLost;
    final generation = ++_generation;
    bool current() => generation == _generation;

    Future<bool> promote(PinnedServerApi api, HostPath next) async {
      return activate(api, () {
        if (!current() || (next == HostPath.p2p && _peer?.closed != false)) {
          return false;
        }
        _active = api;
        _probing.remove(api);
        path = next;
        relay.useAlternate(api);
        return true;
      });
    }

    PinnedServerApi? tcp;
    try {
      tcp = await _tryTcp(relay, policy['directOrigin']);
      if (!current()) return;
      if (tcp != null && await promote(tcp, HostPath.direct)) return;
      tcp?.close();
      if (!current()) return;
      final peer = _peer = P2pPeer(() {
        if (current() && path == HostPath.p2p) onLost();
      });
      final api = PinnedServerApi(relay.identity, tunnel: peer.tunnel);
      _probing.add(api);
      final stun = policy['stun'];
      await (() async {
        await peer.establish(relay, stun is String ? stun : null);
        if (!current() || !await _verify(api)) return;
        peer.finishSignaling();
        if (current()) await promote(api, HostPath.p2p);
      })().timeout(const Duration(seconds: 10));
    } catch (_) {
      // A probe failure leaves the already authenticated relay usable.
    } finally {
      if (current()) {
        if (_active == null) {
          // Also invalidate any late success after the probe deadline.
          _generation++;
        }
        _closeProbes();
        if (path != HostPath.p2p) {
          _peer?.close();
          _peer = null;
        }
      } else if (!identical(tcp, _active)) {
        tcp?.close();
      }
    }
  }

  Future<PinnedServerApi?> _tryTcp(
    PinnedServerApi relay,
    Object? hostOrigin,
  ) async {
    final identity = relay.identity;
    final advertised = hostOrigin is String ? Uri.tryParse(hostOrigin) : null;
    final addresses = <Uri>{identity.url, ?advertised}.where(_usableOrigin);
    final candidates = [
      for (final origin in addresses)
        PinnedServerApi(
          ServerIdentity(
            origin,
            identity.fingerprint,
            deviceId: identity.deviceId,
            token: identity.token,
          ),
        ),
    ];
    if (candidates.isEmpty) return null;
    _probing.addAll(candidates);
    final winner = Completer<PinnedServerApi?>();
    var remaining = candidates.length;
    for (final candidate in candidates) {
      unawaited(
        _verify(candidate).then((ok) {
          remaining--;
          if (winner.isCompleted) return;
          if (ok) {
            winner.complete(candidate);
          } else if (remaining == 0) {
            winner.complete(null);
          }
        }),
      );
    }
    final chosen = await winner.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () => null,
    );
    for (final candidate in candidates) {
      if (!identical(candidate, chosen)) {
        _probing.remove(candidate);
        candidate.close();
      }
    }
    return chosen;
  }

  static bool _usableOrigin(Uri value) {
    if (value.scheme != 'https' ||
        value.host.isEmpty ||
        value.userInfo.isNotEmpty ||
        value.hasQuery ||
        value.hasFragment ||
        (value.path.isNotEmpty && value.path != '/') ||
        value.host.toLowerCase().replaceFirst(RegExp(r'\.$'), '') ==
            'localhost') {
      return false;
    }
    final address = InternetAddress.tryParse(value.host);
    return address == null ||
        !(address.isLoopback ||
            address.isLinkLocal ||
            address.isMulticast ||
            address.rawAddress.every((byte) => byte == 0));
  }

  static Future<bool> _verify(PinnedServerApi api) async {
    try {
      final info = await api.request('GET', '/v1/host');
      return switch (info['p2p']) {
        {'v': 1} => true,
        _ => false,
      };
    } catch (_) {
      return false;
    }
  }

  bool drop() {
    final wasDirect = _active != null;
    _generation++;
    path = HostPath.relay;
    _relay?.useAlternate(null);
    _relay?.onAlternateFailure = null;
    _relay = null;
    _active?.close();
    _active = null;
    _closeProbes();
    _peer?.close();
    _peer = null;
    return wasDirect;
  }

  void reset() {
    drop();
    _attempted = false;
  }

  void _closeProbes() {
    for (final api in _probing) {
      api.close();
    }
    _probing.clear();
  }
}
