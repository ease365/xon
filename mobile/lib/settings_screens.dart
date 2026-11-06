import 'action_menu.dart';

import 'package:flutter/material.dart';

import 'controller.dart';
import 'features/chat/presentation/agent_logo.dart';

const _muted = Color(0xff77777d), _soft = Color(0xfff3f3f5);

enum ConnectionAction { reconnect, diagnostics, pair, forget, agent }

class ComputerConnectionSheet extends StatelessWidget {
  final ChatController controller;
  const ComputerConnectionSheet({super.key, required this.controller});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .82,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '电脑连接',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭电脑连接',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded, size: 21),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: _soft,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 3),
                        child: Icon(Icons.computer_rounded, size: 27),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              c.computerLabel,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              c.online ? '已连接' : c.connectionStatus,
                              style: TextStyle(
                                fontSize: 13,
                                color: c.online
                                    ? const Color(0xff147d64)
                                    : _muted,
                              ),
                            ),
                            if (c.identity != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                c.identity!.url.origin,
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 1.5,
                                  color: _muted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                if (c.agentSelectionAvailable)
                  _action(
                    context,
                    'Agent：${c.selectedAgent == null ? '请选择' : c.agentName}',
                    Icons.smart_toy_outlined,
                    ConnectionAction.agent,
                    leadingWidget: c.selectedAgent == null
                        ? null
                        : AgentLogo(provider: c.selectedAgent!, size: 26),
                    enabled: c.online && !c.sending && c.pending == null,
                  ),
                _action(
                  context,
                  '重新连接',
                  Icons.refresh_rounded,
                  ConnectionAction.reconnect,
                  enabled: c.identity != null && !c.connecting,
                ),
                _action(
                  context,
                  '连接诊断',
                  Icons.troubleshoot_rounded,
                  ConnectionAction.diagnostics,
                ),
                const Divider(height: 24),
                _action(
                  context,
                  c.identity == null ? '配对电脑' : '配对其他电脑',
                  Icons.add_to_queue_rounded,
                  ConnectionAction.pair,
                ),
                if (c.identity != null)
                  _action(
                    context,
                    '清除本机配对和缓存',
                    Icons.link_off_rounded,
                    ConnectionAction.forget,
                    destructive: true,
                    subtitle: '电脑上的执行任务会继续',
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _action(
    BuildContext context,
    String label,
    IconData icon,
    ConnectionAction action, {
    bool enabled = true,
    bool destructive = false,
    String? subtitle,
    Widget? leadingWidget,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    enabled: enabled,
    leading:
        leadingWidget ??
        Icon(icon, size: 22, color: destructive ? destructiveColor : null),
    title: Text(
      label,
      style: TextStyle(
        fontSize: 14,
        color: destructive ? destructiveColor : null,
      ),
    ),
    subtitle: subtitle == null
        ? null
        : Text(subtitle, style: const TextStyle(fontSize: 11, color: _muted)),
    trailing: const Icon(Icons.chevron_right_rounded, size: 18, color: _muted),
    onTap: enabled ? () => Navigator.pop(context, action) : null,
  );
}

class AppSettingsScreen extends StatelessWidget {
  final ChatController controller;
  const AppSettingsScreen({super.key, required this.controller});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text(
        '设置',
        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
      ),
    ),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
          children: [
            _heading('语音'),
            _group([
              ListTile(
                title: const Text('连续语音', style: TextStyle(fontSize: 14)),
                subtitle: Text(
                  controller.livekitAvailable
                      ? 'LiveKit · 电脑已就绪'
                      : 'LiveKit · 电脑暂不可用',
                ),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              SwitchListTile(
                title: const Text('自动播报新回复和问题', style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  '手动开启后生效',
                  style: TextStyle(fontSize: 12, color: _muted),
                ),
                value: controller.autoRead,
                onChanged: controller.voiceConfigured
                    ? controller.setAutoRead
                    : null,
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              ListTile(
                title: const Text('语音服务', style: TextStyle(fontSize: 14)),
                subtitle: Text(
                  controller.voiceConfigured
                      ? '火山引擎 · 电脑已配置\n录音将发送到火山引擎'
                      : '请在电脑上配置豆包语音 API Key',
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: _muted,
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 28),
            _heading('关于'),
            _group([
              ListTile(
                title: const Text('Xon 版本', style: TextStyle(fontSize: 14)),
                trailing: Text(
                  controller.diagnostics.appVersion ?? '版本未知',
                  style: const TextStyle(fontSize: 13, color: _muted),
                ),
              ),
            ]),
          ],
        ),
      ),
    ),
  );

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 12),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: _muted,
      ),
    ),
  );
  Widget _group(List<Widget> children) => Container(
    decoration: BoxDecoration(
      border: Border.all(color: const Color(0xffe7e7eb)),
      borderRadius: BorderRadius.circular(16),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(children: children),
  );
}
