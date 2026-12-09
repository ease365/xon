import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'action_menu.dart';
import 'connection_diagnostics_screen.dart';
import 'controller.dart';
import 'data.dart';
import 'features/assistant/assistant_standby_settings.dart';
import 'features/chat/presentation/agent_logo.dart';
import 'features/chat/presentation/chat_palette.dart'
    show accent, dangerText, muted;
import 'xon_bottom_sheet.dart';

const _soft = Color(0xfff3f3f5);

enum ConnectionAction { pair, agent }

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
                _currentHostCard(context, active),
                if (saved.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Text(
                    '切换主机',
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
                                subtitle: Text(
                                  [
                                    _transportLabel(computer.usingRelay),
                                    if (computer.usingRelay ||
                                        c.savedComputerLabel(computer) !=
                                            computer.url.host)
                                      _connectionAddress(computer).authority,
                                  ].join(' · '),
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
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: c.changingComputer
                        ? null
                        : () => Navigator.pop(context, ConnectionAction.pair),
                    icon: const Icon(Icons.add),
                    label: const Text('添加开发主机'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  static String _transportLabel(bool usingRelay) =>
      usingRelay ? 'Xon 中继' : '局域网/VPN';

  static Uri _connectionAddress(ServerIdentity computer) =>
      computer.usingRelay ? computer.relay!.url : computer.url;

  Widget _currentHostCard(BuildContext context, ServerIdentity? active) {
    final c = controller;
    final usingRelay = active?.usingRelay == true;
    final transitioning = c.connecting || c.changingComputer;
    final connected = active != null && c.online && !transitioning;
    final failed = active != null && c.connectionFailed && !transitioning;
    final status = c.changingComputer
        ? '正在切换连接'
        : connected
        ? c.connectedPathLabel
        : failed
        ? (usingRelay ? 'Xon 中继连接失败' : '直连失败')
        : c.connectionStatus;
    final statusColor = connected ? accent : (failed ? dangerText : muted);

    return Material(
      color: _soft,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.computer_rounded, size: 22),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (active != null)
                        const Text(
                          '当前主机',
                          style: TextStyle(fontSize: 12, color: muted),
                        ),
                      Text(
                        c.computerLabel,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                if (active != null) _computerMenu(context, active),
              ],
            ),
            const SizedBox(height: 12),
            if (active != null) ...[
              Semantics(
                liveRegion: true,
                child: Row(
                  children: [
                    Icon(Icons.circle, size: 7, color: statusColor),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        status,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (failed)
                Text(
                  c.connectionFailureSummary,
                  style: const TextStyle(fontSize: 13, color: muted),
                ),
              if (c.currentConnectionAddress case final address?) ...[
                const SizedBox(height: 4),
                Text(
                  address.origin,
                  style: const TextStyle(fontSize: 12, color: muted),
                ),
              ],
              const SizedBox(height: 8),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (active != null)
                  FilledButton.icon(
                    onPressed: transitioning ? null : c.reconnect,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(
                      transitioning
                          ? '连接中…'
                          : (connected
                                ? '重新连接'
                                : '重试${usingRelay ? '中继' : '直连'}'),
                    ),
                  ),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => ConnectionDiagnosticsScreen(
                        diagnostics: c.diagnostics,
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.monitor_heart_outlined, size: 18),
                  label: const Text('连接诊断'),
                ),
              ],
            ),
            if (active != null) ...[
              const Divider(height: 24),
              const Text('连接方式', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'lan',
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(_transportLabel(false), maxLines: 1),
                    ),
                    icon: const Icon(Icons.wifi_rounded, size: 16),
                  ),
                  ButtonSegment(
                    value: 'relay',
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(_transportLabel(true), maxLines: 1),
                    ),
                    icon: const Icon(Icons.cloud_outlined, size: 16),
                  ),
                ],
                selected: {active.transport},
                showSelectedIcon: false,
                style: const ButtonStyle(
                  padding: WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 6),
                  ),
                ),
                onSelectionChanged:
                    c.changingComputer || c.sending || c.pending != null
                    ? null
                    : (selection) => _runComputerAction(
                        context,
                        () => c.selectTransport(selection.single),
                      ),
              ),
              if (usingRelay && connected && c.voiceConfigured)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    '普通听写和播报可用。连续语音与接听待命暂仅支持局域网。',
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                ),
              if (c.agentSelectionAvailable)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  enabled: connected && !c.sending && c.pending == null,
                  leading: c.selectedAgent == null
                      ? const Icon(Icons.smart_toy_outlined, size: 22)
                      : AgentLogo(provider: c.selectedAgent!, size: 26),
                  title: Text(
                    'Agent：${c.selectedAgent == null ? '请选择' : c.agentName}',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded, size: 18),
                  onTap: () => Navigator.pop(context, ConnectionAction.agent),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _computerMenu(BuildContext context, ServerIdentity computer) =>
      ActionMenuButton(
        tooltip: '管理${controller.savedComputerLabel(computer)}',
        enabled: !controller.changingComputer,
        onSelected: (_) => _confirmRemove(context, computer),
        items: () => [
          actionMenuItem(
            'remove',
            '移除此主机',
            Icons.delete_outline_rounded,
            destructive: true,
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
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: destructiveConfirmStyle,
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
