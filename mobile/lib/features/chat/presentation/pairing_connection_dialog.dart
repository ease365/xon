import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../controller.dart';
import '../../../data.dart';
import '../../connection/connection_messages.dart';

/// Keeps pairing and the following connection/retry cycle visible until settled.
class PairingConnectionDialog extends StatefulWidget {
  final ChatController controller;
  final String payload;
  final String transport;
  const PairingConnectionDialog({
    super.key,
    required this.controller,
    required this.payload,
    required this.transport,
  });

  @override
  State<PairingConnectionDialog> createState() =>
      _PairingConnectionDialogState();
}

class _PairingConnectionDialogState extends State<PairingConnectionDialog> {
  ChatController get c => widget.controller;
  ServerIdentity? target;
  String? failure;
  bool pairing = true;
  int seconds = 0;
  Timer? clock;

  bool get awaitingEvents =>
      c.online && c.conversationId != null && !c.taskStateConfirmed;
  bool get waiting =>
      pairing ||
      c.connecting ||
      c.connection.recovering ||
      c.changingComputer ||
      awaitingEvents;
  bool get connected => !waiting && failure == null && c.online;

  @override
  void initState() {
    super.initState();
    c.addListener(changed);
    clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && waiting) setState(() => seconds++);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(pair());
    });
  }

  void changed() {
    if (mounted) setState(() {});
  }

  Future<void> pair() async {
    try {
      target = ServerIdentity.fromJson(
        Map<String, dynamic>.from(jsonDecode(widget.payload) as Map),
      ).withTransport(widget.transport);
      await c.pair(widget.payload, transport: widget.transport);
    } catch (error) {
      if (mounted) failure = pairingFailureMessage(error, target);
    } finally {
      if (mounted) setState(() => pairing = false);
    }
  }

  Future<void> retry() async {
    setState(() {
      failure = null;
      seconds = 0;
    });
    try {
      await c.reconnect();
    } catch (error) {
      if (mounted) {
        setState(() => failure = pairingFailureMessage(error, target));
      }
    }
  }

  @override
  void dispose() {
    clock?.cancel();
    c.removeListener(changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A failed new pairing must not inherit an older host's connection state.
    final busy = failure == null && waiting;
    final success = failure == null && connected;
    final title = busy
        ? '正在连接开发主机'
        : success
        ? '连接成功'
        : '连接未完成';
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (busy) ...[
                const LinearProgressIndicator(),
                const SizedBox(height: 16),
                Text(
                  pairing
                      ? '正在验证配对信息，已等待 $seconds 秒。'
                      : awaitingEvents
                      ? '正在确认会话连接，已等待 $seconds 秒。'
                      : '${c.connectionStatus}，已等待 $seconds 秒。',
                ),
                const SizedBox(height: 12),
                Text(
                  target?.usingRelay == true
                      ? '正在通过 Xon 中继连接开发主机。'
                      : target?.localNetwork == true
                      ? '此二维码使用内网地址，手机需要能访问开发主机所在的内网。'
                      : '正在连接运行 Xon 服务的云服务器或开发机。',
                ),
                if (seconds >= 8) ...[
                  const SizedBox(height: 12),
                  Text('仍在等待响应。${connectionNetworkHint(target)}'),
                ],
              ] else if (success)
                Text(
                  c.agentSelectionRequired
                      ? '已连接到开发主机，接下来请选择 Agent。'
                      : '已连接到开发主机，可以开始使用。',
                )
              else
                SelectableText(
                  failure ??
                      c.connectionNotice ??
                      '连接尚未完成，请检查网络与开发主机上的 Xon 服务后重试。',
                ),
            ],
          ),
        ),
        actions: busy
            ? null
            : [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(success ? '开始使用' : '关闭'),
                ),
                if (!success && failure == null)
                  FilledButton(onPressed: retry, child: const Text('重试连接')),
              ],
      ),
    );
  }
}
