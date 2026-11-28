import 'dart:io';

import '../json.dart';

class RelayIdentity {
  final Uri url;
  final String hostId;
  final String credential;
  RelayIdentity(this.url, this.hostId, this.credential);
  factory RelayIdentity.fromJson(Json value) {
    final url = Uri.parse(value['url'] as String);
    final loopback = const ['127.0.0.1', '::1', 'localhost'].contains(url.host);
    final hostId = value['hostId'] as String;
    final credential = value['credential'] as String;
    if ((url.scheme != 'https' && !(url.scheme == 'http' && loopback)) ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        (url.path.isNotEmpty && url.path != '/') ||
        url.hasQuery ||
        url.hasFragment ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hostId) ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(credential)) {
      throw const FormatException('无效的 Xon 中继信息');
    }
    return RelayIdentity(Uri.parse(url.origin), hostId, credential);
  }
  Json toJson() => {
    'url': url.origin,
    'hostId': hostId,
    'credential': credential,
  };
}

class ServerIdentity {
  final Uri url;
  final String fingerprint;
  final String token;
  final String deviceId;
  final RelayIdentity? relay;
  final String transport;
  ServerIdentity(
    this.url,
    this.fingerprint, {
    this.token = '',
    this.deviceId = '',
    this.relay,
    this.transport = 'lan',
  });
  bool get usingRelay => transport == 'relay';
  ServerIdentity withTransport(String value, {RelayIdentity? relay}) {
    if (!const ['lan', 'relay'].contains(value) ||
        (value == 'relay' && (relay ?? this.relay) == null)) {
      throw const FormatException('此开发主机尚未添加中继连接');
    }
    return ServerIdentity(
      url,
      fingerprint,
      token: token,
      deviceId: deviceId,
      relay: relay ?? this.relay,
      transport: value,
    );
  }

  bool get localNetwork {
    if (usingRelay) return false;
    final host = url.host.toLowerCase();
    if (host.endsWith('.local') ||
        host.endsWith('.lan') ||
        host.endsWith('.home.arpa')) {
      return true;
    }
    final address = InternetAddress.tryParse(host);
    if (address == null || address.isLoopback) return false;
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      return bytes[0] == 10 ||
          (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
          (bytes[0] == 192 && bytes[1] == 168) ||
          (bytes[0] == 169 && bytes[1] == 254);
    }
    return (bytes[0] & 0xfe) == 0xfc ||
        (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80);
  }

  factory ServerIdentity.fromJson(Json value) {
    final url = Uri.parse(value['url'] as String);
    final fingerprint = (value['fingerprint'] as String)
        .replaceAll(':', '')
        .toUpperCase();
    if (url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        (url.path.isNotEmpty && url.path != '/') ||
        url.hasQuery ||
        url.hasFragment ||
        !RegExp(r'^[A-F0-9]{64}$').hasMatch(fingerprint)) {
      throw const FormatException('无效的主机地址或证书指纹');
    }
    return ServerIdentity(
      url,
      fingerprint,
      token: value['token'] as String? ?? '',
      deviceId: value['deviceId'] as String? ?? '',
      relay: value['relay'] == null
          ? null
          : RelayIdentity.fromJson(
              Map<String, dynamic>.from(value['relay'] as Map),
            ),
      transport: _transport(value),
    );
  }
  Json toJson() => {
    'url': url.origin,
    'fingerprint': fingerprint,
    'token': token,
    'deviceId': deviceId,
    if (relay != null) 'relay': relay!.toJson(),
    if (transport != 'lan') 'transport': transport,
  };
  static String _transport(Json value) {
    final transport = value['transport'] ?? 'lan';
    if (!const ['lan', 'relay'].contains(transport) ||
        (transport == 'relay' && value['relay'] == null)) {
      throw const FormatException('无效的连接方式');
    }
    return transport as String;
  }
}
