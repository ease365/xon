import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'connection_diagnostics.dart';

class ConnectionDiagnosticsScreen extends StatefulWidget {
  final ConnectionDiagnostics diagnostics;
  const ConnectionDiagnosticsScreen({super.key, required this.diagnostics});

  @override
  State<ConnectionDiagnosticsScreen> createState() => _DiagnosticsState();
}

class _DiagnosticsState extends State<ConnectionDiagnosticsScreen> {
  @override
  Widget build(BuildContext context) {
    final entries = widget.diagnostics.entries.reversed.toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('连接诊断'),
        actions: [
          IconButton(
            tooltip: '刷新日志',
            icon: const Icon(Icons.refresh),
            onPressed: () => setState(() {}),
          ),
          IconButton(
            tooltip: '复制日志',
            icon: const Icon(Icons.copy),
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: widget.diagnostics.export()),
              );
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('连接日志已复制')));
            },
          ),
        ],
      ),
      body: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: entries.length + 1,
        itemBuilder: (_, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 20),
              child: Text(
                '最近 ${ConnectionDiagnostics.capacity} 条连接记录，最新在上方。'
                '仅保存在手机，断网时也可查看。不含聊天内容、密钥和 token。'
                '\n时间为 UTC，含主机地址和系统默认网络状态；默认网络不代表某个请求的实际路由。'
                '${widget.diagnostics.persistenceFailed ? '\n日志文件写入失败，当前记录仅保存在内存。' : ''}',
              ),
            );
          }
          final entry = entries[index - 1];
          return Padding(
            key: ValueKey(entry['id']),
            padding: const EdgeInsets.only(bottom: 16),
            child: SelectableText(
              '${entry['time']}  ${entry['event']}\n'
              '${jsonEncode(Map.of(entry)
                ..remove('time')
                ..remove('event'))}',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          );
        },
      ),
    );
  }
}
