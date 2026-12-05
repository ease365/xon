import 'package:flutter/material.dart';

import '../../../controller.dart';
import '../../../data.dart';
import '../../../xon_bottom_sheet.dart';
import 'agent_logo.dart';
import 'chat_palette.dart';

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
  String? _pendingAgent, _error;

  Future<void> _choose(String id) async {
    if (_pendingAgent != null) return;
    setState(() {
      _pendingAgent = id;
      _error = null;
    });
    try {
      await widget.controller.selectAgent(id);
      if (mounted &&
          widget.closeOnSelect &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (failure) {
      if (mounted) {
        setState(
          () => _error = failure is ApiFailure
              ? failure.toString()
              : 'Agent 切换未完成，请重试。',
        );
      }
    } finally {
      if (mounted) setState(() => _pendingAgent = null);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      final agents = c.agents;
      final switching = _pendingAgent != null || c.changingAgent;
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            widget.closeOnSelect ? 0 : 24,
            20,
            24,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.closeOnSelect)
                    const XonSheetHeader(
                      title: '选择 Agent',
                      closeTooltip: '关闭 Agent 选择',
                    )
                  else
                    const Text(
                      '选择 Agent',
                      style: TextStyle(
                        color: ink,
                        fontSize: 24,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  SizedBox(height: widget.closeOnSelect ? 4 : 12),
                  _ComputerStatus(
                    label: c.computerLabel,
                    status: switching ? '切换中' : c.connectionLabel,
                    online: c.online && !switching,
                  ),
                  const SizedBox(height: 18),
                  if (agents.isNotEmpty)
                    LayoutBuilder(
                      builder: (context, constraints) {
                        const gap = 10.0;
                        final grid =
                            agents.length > 1 &&
                            constraints.maxWidth >= 300 &&
                            MediaQuery.textScalerOf(context).scale(16) <= 21;
                        final width = grid
                            ? (constraints.maxWidth - gap) / 2
                            : constraints.maxWidth;
                        return Wrap(
                          spacing: gap,
                          runSpacing: gap,
                          children: [
                            for (final agent in agents)
                              SizedBox(
                                width: width,
                                child: _AgentChoice(
                                  key: ValueKey('agent-choice:${agent['id']}'),
                                  provider: agent['id'] as String,
                                  name: agent['name'] as String,
                                  grid: grid,
                                  selected: c.selectedAgent == agent['id'],
                                  available: agent['available'] == true,
                                  pending: _pendingAgent == agent['id'],
                                  onTap:
                                      !switching &&
                                          c.online &&
                                          agent['available'] == true
                                      ? () => _choose(agent['id'] as String)
                                      : null,
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: const TextStyle(color: dangerText),
                      ),
                    ),
                  ],
                  if (agents.isNotEmpty) const SizedBox(height: 14),
                  Text(
                    switching
                        ? '正在加载该 Agent 的项目和对话。'
                        : !c.online
                        ? '连接开发主机后即可选择 Agent。'
                        : agents.isEmpty
                        ? '电脑暂未提供可选择的 Agent。'
                        : '沿用电脑上的登录和配置。'
                              '${agents.any((agent) => agent['id'] == 'pi') ? 'Pi 的工具执行需逐次确认。' : ''}',
                    style: const TextStyle(
                      color: muted,
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _ComputerStatus extends StatelessWidget {
  final String label, status;
  final bool online;

  const _ComputerStatus({
    required this.label,
    required this.status,
    required this.online,
  });

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const Icon(Icons.computer_rounded, color: muted, size: 16),
      const SizedBox(width: 7),
      Flexible(
        child: Text(
          label,
          style: const TextStyle(color: muted, fontSize: 13, height: 1.35),
        ),
      ),
      const SizedBox(width: 9),
      DecoratedBox(
        decoration: BoxDecoration(
          color: online ? const Color(0xffedf7f2) : soft,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            status,
            style: TextStyle(
              color: online ? const Color(0xff11604d) : muted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    ],
  );
}

class _AgentChoice extends StatelessWidget {
  final String provider, name;
  final bool grid, selected, available, pending;
  final VoidCallback? onTap;

  const _AgentChoice({
    super.key,
    required this.provider,
    required this.name,
    required this.grid,
    required this.selected,
    required this.available,
    required this.pending,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(16);
    final logo = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: switch (provider) {
          'claude' => const Color(0xfff5ead9),
          'pi' => const Color(0xffeeedf5),
          'trae' => const Color(0xffe6f5ed),
          _ => Colors.white,
        },
        borderRadius: BorderRadius.circular(11),
      ),
      alignment: Alignment.center,
      child: Opacity(
        opacity: available ? 1 : .55,
        child: AgentLogo(provider: provider, size: 28),
      ),
    );
    final title = Text(
      name,
      style: TextStyle(
        color: available ? ink : muted,
        fontSize: 16,
        height: 1.2,
        fontWeight: FontWeight.w600,
      ),
    );
    final marker = pending
        ? const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: accent,
              semanticsLabel: '正在切换 Agent',
            ),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (selected)
                const Tooltip(
                  message: '当前 Agent',
                  excludeFromSemantics: true,
                  child: Icon(
                    Icons.check_circle_rounded,
                    color: accent,
                    size: 22,
                  ),
                ),
              if (!available)
                const Text('不可用', style: TextStyle(color: muted, fontSize: 11)),
            ],
          );
    return Semantics(
      selected: selected,
      button: true,
      enabled: onTap != null,
      child: Material(
        color: selected ? const Color(0xffeff8f4) : const Color(0xfff7f7f8),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? const Color(0xffa6cdbf) : const Color(0xffebebed),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
            child: grid
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [logo, marker],
                      ),
                      const SizedBox(height: 10),
                      title,
                    ],
                  )
                : Row(
                    children: [
                      logo,
                      const SizedBox(width: 12),
                      Expanded(child: title),
                      const SizedBox(width: 8),
                      marker,
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
