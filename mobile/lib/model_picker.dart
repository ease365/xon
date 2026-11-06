import 'dart:async';

import 'package:flutter/material.dart';

import 'controller.dart';
import 'features/chat/presentation/chat_palette.dart' show muted;

Future<void> showModelPicker(BuildContext context, ChatController controller) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => ModelPicker(controller: controller),
    );

class ModelPicker extends StatefulWidget {
  final ChatController controller;
  const ModelPicker({super.key, required this.controller});
  @override
  State<ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<ModelPicker> {
  bool loading = true, closing = false;
  String? error;
  Route<void>? detailRoute;
  late final String? conversation;
  late final Object? identity;
  ChatController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    conversation = c.conversationId;
    identity = c.identity;
    c.addListener(changed);
    unawaited(load());
  }

  void changed() {
    if (!mounted || closing) return;
    if (c.conversationId != conversation || !identical(c.identity, identity)) {
      closing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final navigator = Navigator.of(context);
        final pickerRoute = ModalRoute.of(context);
        // Close only these sheets, including an open detail sheet, when the
        // conversation or paired computer changes underneath them.
        if (detailRoute?.isActive == true) navigator.removeRoute(detailRoute!);
        if (pickerRoute?.isActive == true) navigator.removeRoute(pickerRoute!);
      });
    } else {
      setState(() {});
    }
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await c.loadModels();
    } catch (_) {
      if (mounted) error = '暂时无法获取模型列表，请检查电脑连接后重试。';
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> select(String value) async {
    try {
      await c.setModel(value);
      if (mounted && !closing) Navigator.pop(context);
    } catch (_) {
      if (mounted) setState(() => error = '未确认切换结果，请重试或重新连接同步。');
    }
  }

  void details(Map<String, dynamic> model) {
    final value = model['value'] as String;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      showDragHandle: true,
      builder: (context) {
        detailRoute = ModalRoute.of<void>(context);
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .7,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 0, 16, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          c.modelName(value),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭详情',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded, size: 20),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    [
                      value == 'default' ? '跟随电脑配置（选项：default）' : '选项：$value',
                      if (model['description'] is String &&
                          (model['description'] as String).trim().isNotEmpty)
                        model['description'] as String,
                    ].join('\n\n'),
                    style: const TextStyle(
                      fontSize: 14,
                      height: 1.6,
                      color: Color(0xff606069),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ).whenComplete(() => detailRoute = null);
  }

  Widget choice(Map<String, dynamic> model) {
    final value = model['value'] as String;
    final selected = c.selectedModel == value;
    final enabled =
        c.online && !c.changingModel && !c.sending && c.pending == null;
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? const Color(0xfff3f3f5) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: ValueKey('model-option:$value'),
          borderRadius: BorderRadius.circular(16),
          onTap: enabled ? () => select(value) : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
            child: Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? const Color(0xff242428)
                        : Colors.transparent,
                    border: selected
                        ? null
                        : Border.all(
                            color: const Color(0xffd8d8de),
                            width: 1.5,
                          ),
                  ),
                  child: selected
                      ? const Icon(
                          Icons.check_rounded,
                          size: 15,
                          color: Colors.white,
                        )
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.modelName(value),
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.4,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: enabled
                              ? const Color(0xff242428)
                              : const Color(0xff8e8e95),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        value == 'default' ? '跟随电脑配置' : '选择项：$value',
                        style: const TextStyle(
                          fontSize: 11,
                          height: 1.4,
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  key: ValueKey('model-info:$value'),
                  tooltip: '模型详情',
                  onPressed: () => details(model),
                  icon: const Icon(
                    Icons.info_outline_rounded,
                    size: 18,
                    color: muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    c.removeListener(changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final catalog = c.models;
    final choices = [
      {
        ...?catalog.where((m) => m['value'] == 'default').firstOrNull,
        'value': 'default',
      },
      ...catalog.where((m) => m['value'] != 'default'),
      if (c.selectedModel != 'default' &&
          !catalog.any((m) => m['value'] == c.selectedModel))
        {
          'value': c.selectedModel,
          'displayName': c.selectedModel,
          'description': '当前选择，暂未在电脑返回的列表中找到',
        },
    ];
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 34,
                height: 4,
                margin: const EdgeInsets.only(top: 10, bottom: 12),
                decoration: BoxDecoration(
                  color: const Color(0xffdedee3),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 12, 4),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '选择模型',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (loading)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else
                    IconButton(
                      tooltip: '刷新模型列表',
                      onPressed: c.changingModel ? null : load,
                      icon: const Icon(
                        Icons.refresh_rounded,
                        size: 21,
                        color: muted,
                      ),
                    ),
                  IconButton(
                    tooltip: '关闭模型选择',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 21,
                      color: muted,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: Text(
                c.activeRun == null ? '选择本对话下一次提问使用的模型' : '下一次提问生效，当前任务继续使用原模型',
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: muted,
                ),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xfffff3f1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    error!,
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: Color(0xffa34232),
                    ),
                  ),
                ),
              ),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                itemCount: choices.length,
                separatorBuilder: (_, _) => const SizedBox(height: 4),
                itemBuilder: (_, index) => choice(choices[index]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
