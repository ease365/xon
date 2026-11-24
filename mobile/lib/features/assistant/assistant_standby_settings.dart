import 'dart:async';

import 'package:flutter/material.dart';

import '../../controller.dart';
import '../../data.dart';
import 'assistant_standby.dart';

class AssistantStandbySettings extends StatefulWidget {
  final ChatController controller;
  const AssistantStandbySettings({super.key, required this.controller});

  @override
  State<AssistantStandbySettings> createState() =>
      _AssistantStandbySettingsState();
}

class _AssistantStandbySettingsState extends State<AssistantStandbySettings>
    with WidgetsBindingObserver {
  Json status = {};
  String? note;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<void> refresh() async {
    final value = await AssistantStandby.state();
    if (mounted) setState(() => status = value);
  }

  Future<void> toggle(bool enabled) async {
    setState(() {
      busy = true;
      note = null;
    });
    try {
      if (enabled) {
        final identity = widget.controller.identity;
        if (identity == null || !await AssistantStandby.start(identity)) {
          if (mounted) setState(() => note = '开启待命需要允许 Xon 通知。');
        }
      } else {
        await AssistantStandby.stop();
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await refresh();
    } catch (_) {
      if (mounted) setState(() => note = '暂时无法切换待命，请稍后重试。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final running = status['running'] == true;
    return Column(
      children: [
        SwitchListTile(
          title: const Text('接听待命', style: TextStyle(fontSize: 14)),
          subtitle: Text(
            (widget.controller.identity?.usingRelay == true
                    ? '连续语音与接听待命暂仅支持局域网连接'
                    : note) ??
                (running
                    ? status['online'] == true
                          ? '已连接电脑'
                          : '电脑暂不可达，可关闭后重新开启'
                    : '开启后，小助手可以在后台和锁屏时来电'),
          ),
          value: running,
          onChanged:
              busy ||
                  (!running &&
                      (!widget.controller.online ||
                          widget.controller.identity?.usingRelay == true))
              ? null
              : toggle,
        ),
        ListTile(
          title: const Text('通知与锁屏来电', style: TextStyle(fontSize: 14)),
          subtitle: Text(
            [
              status['notifications'] == true ? '通知已允许' : '通知未允许',
              status['fullScreen'] == true ? '可显示全屏来电' : '在通知中接听',
              '小米手机可在系统设置中检查锁屏通知和 Xon 的后台运行限制。',
            ].join('\n'),
          ),
          trailing: const Icon(Icons.settings_outlined),
          onTap: () => AssistantStandby.platform.invokeMethod<void>('settings'),
        ),
      ],
    );
  }
}
