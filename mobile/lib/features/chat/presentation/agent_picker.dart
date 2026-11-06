import 'package:flutter/material.dart';

import '../../../controller.dart';
import '../../../data.dart';
import 'agent_logo.dart';
import 'chat_palette.dart' show dangerText, muted;

class AgentPicker extends StatefulWidget {
  final ChatController controller;
  final bool closeOnSelect;
  const AgentPicker({
    super.key,
    required this.controller,
    this.closeOnSelect = false,
  });
  @override
  State<AgentPicker> createState() => _AgentPickerState();
}

class _AgentPickerState extends State<AgentPicker> {
  bool busy = false;
  String? error;
  Future<void> choose(String id) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.controller.selectAgent(id);
      if (mounted && widget.closeOnSelect) Navigator.pop(context);
    } catch (failure) {
      if (mounted) {
        setState(
          () => error = failure is ApiFailure
              ? failure.toString()
              : 'Agent 切换未完成，请重试。',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      return SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '选择 Agent',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            Text(
              c.online
                  ? '已连接 ${c.computerLabel}。选择后即可创建项目和对话。'
                  : c.connecting
                  ? '正在连接 ${c.computerLabel}，连接后即可选择 Agent。'
                  : '${c.connectionLabel}，请恢复与电脑的连接后再选择 Agent。',
              style: const TextStyle(color: muted, height: 1.5),
            ),
            const SizedBox(height: 20),
            for (final agent in c.agents)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Card(
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 8,
                    ),
                    leading: AgentLogo(provider: agent['id'] as String),
                    title: Text(agent['name'] as String),
                    subtitle: Text(
                      agent['available'] == true
                          ? agent['id'] == 'pi'
                                ? '使用电脑上的配置，工具执行需你确认'
                                : '使用电脑上的登录和配置'
                          : '电脑上不可用，请检查安装',
                    ),
                    trailing: c.selectedAgent == agent['id']
                        ? const Icon(Icons.check_rounded)
                        : const Icon(Icons.chevron_right_rounded),
                    enabled: !busy && c.online && agent['available'] == true,
                    onTap: () => choose(agent['id'] as String),
                  ),
                ),
              ),
            if (busy)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: CircularProgressIndicator(),
                ),
              ),
            if (error != null)
              Text(error!, style: const TextStyle(color: dangerText)),
          ],
        ),
      );
    },
  );
}
