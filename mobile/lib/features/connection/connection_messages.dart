import 'dart:async';
import 'dart:io';

import '../../data.dart';

bool isReachabilityFailure(Object? failure) =>
    failure is TimeoutException ||
    failure is SocketException ||
    (failure is EventConnectionFailure &&
        const ['events_closed', 'events_socket_error'].contains(failure.kind) &&
        const [null, 1002, 1006].contains(failure.closeCode));

String connectionNetworkHint(ServerIdentity? target) {
  if (target?.usingRelay == true) {
    return '请检查手机网络、Xon 中继，以及开发主机的中继连接是否正常。';
  }
  if (target?.localNetwork == true) {
    return '当前地址是内网地址。请确认手机与开发主机处于同一局域网，或已通过 VPN 接入该内网；'
        '跨网络使用可在主机启用 Xon 中继，并选择“Xon 中继”重新扫码。'
        '若内网已连通，请检查 Xon 服务是否启动及防火墙是否放行。';
  }
  return '请检查开发主机的地址、Xon 服务，以及防火墙或云服务器安全组是否放行。';
}

String pairingFailureMessage(Object failure, ServerIdentity? target) {
  if (failure is ApiFailure) return failure.toString();
  if (failure is TlsException) {
    return '无法验证开发主机的安全连接，请核对配对信息与主机证书后重试。';
  }
  if (isReachabilityFailure(failure)) {
    return '${failure is TimeoutException ? '连接超时，开发主机尚未响应。' : '暂时无法访问开发主机。'}'
        '\n${connectionNetworkHint(target)}';
  }
  if (failure is StorageFailure) {
    return '无法读取或保存手机上的配对信息，请检查本机存储后重试。';
  }
  if (failure is FormatException || failure is TypeError) {
    return '配对信息或主机响应格式不正确，请在开发主机重新生成配对信息，并检查服务版本。';
  }
  return '配对未完成，请核对配对信息、主机证书和所选连接方式后重试。';
}
