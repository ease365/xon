import 'dart:io';

import '../json.dart';

class ServerIdentity {
  final Uri url;
  final String fingerprint;
  final String token;
  final String deviceId;
  ServerIdentity(
    this.url,
    this.fingerprint, {
    this.token = '',
    this.deviceId = '',
  });
  bool get localNetwork {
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
    );
  }
  Json toJson() => {
    'url': url.origin,
    'fingerprint': fingerprint,
    'token': token,
    'deviceId': deviceId,
  };
}
