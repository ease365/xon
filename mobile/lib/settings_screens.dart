import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'controller.dart';
import 'data.dart';
import 'features/assistant/assistant_standby_settings.dart';
import 'features/chat/presentation/agent_logo.dart';
import 'features/chat/presentation/chat_palette.dart' show dangerText, muted;
import 'xon_bottom_sheet.dart';

const _soft = Color(0xfff3f3f5);

enum ConnectionAction { reconnect, diagnostics, pair, agent }

class ComputerConnectionSheet extends StatelessWidget {
  final ChatController controller;
  const ComputerConnectionSheet({super.key, required this.controller});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      final active = c.identity;
      final saved = c.savedComputers.where(
        (computer) => computer.fingerprint != active?.fingerprint,
      );
      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .82,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const XonSheetHeader(title: '主机连接', closeTooltip: '关闭主机连接'),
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
                                    : muted,
                              ),
                            ),
                            if (c.identity != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                c.identity!.usingRelay
                                    ? c.identity!.relay!.url.origin
                                    : c.identity!.url.origin,
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 1.5,
                                  color: muted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (active != null) _computerMenu(context, active),
                    ],
                  ),
                ),
                if (active != null) ...[
                  const SizedBox(height: 12),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: 'lan',
                        label: Text('局域网'),
                        icon: Icon(Icons.wifi_rounded),
                      ),
                      ButtonSegment(
                        value: 'relay',
                        label: Text('Xon 中继'),
                        icon: Icon(Icons.cloud_outlined),
                      ),
                    ],
                    selected: {active.transport},
                    onSelectionChanged:
                        c.changingComputer || c.sending || c.pending != null
                        ? null
                        : (selection) => _runComputerAction(
                            context,
                            () => c.selectTransport(selection.single),
                          ),
                  ),
                  if (active.usingRelay)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        '普通听写和播报可用；连续语音与接听待命暂仅支持局域网。',
                        style: TextStyle(fontSize: 12, color: muted),
                      ),
                    ),
                ],
                if (saved.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Text(
                    '已保存的主机',
                    style: TextStyle(color: muted, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  for (final computer in saved)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Material(
                        color: _soft,
                        borderRadius: BorderRadius.circular(12),
                        child: Row(
                          children: [
                            Expanded(
                              child: ListTile(
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                leading: const Icon(Icons.computer_rounded),
                                title: Text(c.savedComputerLabel(computer)),
                                subtitle:
                                    c.savedComputerLabel(computer) ==
                                        computer.url.host
                                    ? null
                                    : Text(
                                        computer.url.authority,
                                        style: const TextStyle(color: muted),
                                      ),
                                trailing: const Icon(
                                  Icons.chevron_right_rounded,
                                ),
                                onTap: c.changingComputer
                                    ? null
                                    : () => _runComputerAction(
                                        context,
                                        () => c.switchComputer(
                                          computer.fingerprint,
                                        ),
                                      ),
                              ),
                            ),
                            _computerMenu(context, computer),
                          ],
                        ),
                      ),
                    ),
                ],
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
                    enabled:
                        c.online &&
                        !c.changingComputer &&
                        !c.sending &&
                        c.pending == null,
                  ),
                _action(
                  context,
                  '重新连接',
                  Icons.refresh_rounded,
                  ConnectionAction.reconnect,
                  enabled:
                      c.identity != null &&
                      !c.connecting &&
                      !c.changingComputer,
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
                  '添加开发主机',
                  Icons.add_to_queue_rounded,
                  ConnectionAction.pair,
                  enabled: !c.changingComputer,
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _computerMenu(BuildContext context, ServerIdentity computer) =>
      PopupMenuButton<String>(
        tooltip: '管理${controller.savedComputerLabel(computer)}',
        enabled: !controller.changingComputer,
        onSelected: (_) => _confirmRemove(context, computer),
        itemBuilder: (_) => const [
          PopupMenuItem(
            value: 'remove',
            child: Text('移除此主机', style: TextStyle(color: dangerText)),
          ),
        ],
      );

  Future<void> _confirmRemove(
    BuildContext context,
    ServerIdentity computer,
  ) async {
    final label = controller.savedComputerLabel(computer);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除这台主机？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label),
            const SizedBox(height: 8),
            const Text('清除手机上的配对和缓存。开发主机上的任务会继续。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: dangerText),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (context.mounted && confirmed == true) {
      await _runComputerAction(
        context,
        () => controller.removeComputer(computer.fingerprint),
      );
    }
  }

  Future<void> _runComputerAction(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (failure) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failure is ApiFailure ? failure.toString() : '无法保存手机上的主机连接，请重试。',
          ),
        ),
      );
    }
  }

  Widget _action(
    BuildContext context,
    String label,
    IconData icon,
    ConnectionAction action, {
    bool enabled = true,
    Widget? leadingWidget,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    enabled: enabled,
    leading: leadingWidget ?? Icon(icon, size: 22),
    title: Text(label, style: const TextStyle(fontSize: 14)),
    trailing: const Icon(Icons.chevron_right_rounded, size: 18, color: muted),
    onTap: enabled ? () => Navigator.pop(context, action) : null,
  );
}

class AppSettingsScreen extends StatelessWidget {
  final ChatController controller;
  const AppSettingsScreen({super.key, required this.controller});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('设置')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
          children: [
            _heading('语音'),
            _group([
              if (controller.hasAssistant &&
                  defaultTargetPlatform == TargetPlatform.android)
                AssistantStandbySettings(controller: controller),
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
                  style: TextStyle(fontSize: 12, color: muted),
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
                      ? '${controller.voiceProviderLabel} · 电脑已配置\n录音将发送到${controller.voiceProviderLabel}'
                      : '请在电脑上配置语音服务 API Key',
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: muted,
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
                  style: const TextStyle(fontSize: 13, color: muted),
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
        color: muted,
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
