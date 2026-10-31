import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import 'controller.dart';
import 'data.dart';

class WorkspaceScreen extends StatefulWidget {
  final ChatController controller;
  const WorkspaceScreen({super.key, required this.controller});
  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends State<WorkspaceScreen> {
  final name = TextEditingController(), location = TextEditingController();
  final pathFocus = FocusNode();
  Timer? debounce;
  int generation = 0;
  late final Object? pairedIdentity;
  late final String? selectedAgent;
  Json? preview, directory, submission;
  String? error;
  bool loading = true, saving = false, named = false, editingPath = false;
  bool get locked => saving || submission != null;
  static const ink = Color(0xff242428),
      muted = Color(0xff77777d),
      soft = Color(0xfff5f5f6),
      line = Color(0xffeeeeef),
      newInk = Color(0xff9a5700),
      newBackground = Color(0xffffefd2);

  @override
  void initState() {
    super.initState();
    pairedIdentity = widget.controller.identity;
    selectedAgent = widget.controller.selectedAgent;
    unawaited(load());
  }

  @override
  void dispose() {
    generation++;
    debounce?.cancel();
    name.dispose();
    location.dispose();
    pathFocus.dispose();
    super.dispose();
  }

  Future<void> load([String? path, bool finishEditing = true]) async {
    debounce?.cancel();
    final current = ++generation;
    setState(() {
      loading = true;
      preview = null;
      error = null;
    });
    try {
      if ((!identical(pairedIdentity, widget.controller.identity) ||
          selectedAgent != widget.controller.selectedAgent)) {
        throw ApiFailure('connection_changed');
      }
      final result = await widget.controller.inspectWorkspacePath(path);
      if (!mounted || current != generation) return;
      setState(() {
        preview = result;
        directory = Map<String, dynamic>.from(result['directory'] as Map);
        if (finishEditing) {
          location.text = result['path'] as String;
          editingPath = false;
          pathFocus.unfocus();
        }
        if (!named) {
          name.text =
              (result['path'] as String)
                  .split('/')
                  .where((v) => v.isNotEmpty)
                  .lastOrNull ??
              '';
        }
      });
    } catch (failure) {
      if (mounted && current == generation) {
        setState(
          () => error = failure is ApiFailure
              ? failure.toString()
              : '无法核对电脑路径，请检查连接后重试。',
        );
      }
    } finally {
      if (mounted && current == generation) setState(() => loading = false);
    }
  }

  void changedPath(String path) {
    generation++; // Reject an earlier response as soon as the user edits.
    debounce?.cancel();
    setState(() {
      preview = null;
      loading = true;
      error = null;
    });
    debounce = Timer(
      const Duration(milliseconds: 350),
      () => load(path.trim(), false),
    );
  }

  Future<void> save() async {
    if (saving || (submission == null && (preview == null || loading))) return;
    if (submission == null) {
      final value = name.text.trim();
      if (value.isEmpty ||
          value.length > 80 ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
        setState(() => error = '请输入项目显示名称（最多 80 个字符）。');
        return;
      }
      submission = {
        'id': List.generate(
          16,
          (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join(),
        'name': value,
        'path': preview!['path'],
        'create': preview!['exists'] != true,
        'ensure': true,
        'planKey': preview!['planKey'],
      };
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if ((!identical(pairedIdentity, widget.controller.identity) ||
          selectedAgent != widget.controller.selectedAgent)) {
        throw ApiFailure('connection_changed');
      }
      await widget.controller.registerWorkspace(submission!);
      if (mounted) Navigator.pop(context);
    } catch (failure) {
      if (!mounted) return;
      if (failure is ApiFailure) {
        submission = null;
        if (failure.code == 'workspace_path_changed') {
          await load(location.text.trim(), false);
        }
        if (mounted) setState(() => error = failure.toString());
      } else {
        setState(() => error = '尚未确认保存结果，请点击重试；会使用原请求核对，不会重复创建。');
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget nameCard() => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: soft,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('项目名称', style: TextStyle(fontSize: 12, color: muted)),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('workspace-name'),
          controller: name,
          enabled: !locked,
          maxLength: 80,
          style: const TextStyle(fontSize: 16, height: 1.4, color: ink),
          decoration: const InputDecoration(
            hintText: '给项目起个名字',
            border: InputBorder.none,
            isDense: true,
            contentPadding: EdgeInsets.zero,
            counterText: '',
          ),
          onChanged: (_) => named = true,
        ),
        const SizedBox(height: 10),
        const Text(
          '仅作为 Xon 中的显示名称，不修改文件夹',
          style: TextStyle(fontSize: 11, height: 1.4, color: muted),
        ),
      ],
    ),
  );

  Widget pathPreview() {
    final plan = preview;
    final missing = plan == null
        ? <String>[]
        : (plan['missingSegments'] as List).cast<String>();
    final existing = plan?['existingPath'] as String?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (plan == null)
          Text(
            location.text.isEmpty ? '请选择或输入电脑上的完整路径' : location.text,
            style: const TextStyle(fontSize: 13, height: 1.6, color: muted),
          )
        else
          Text.rich(
            key: const ValueKey('workspace-path-preview'),
            TextSpan(
              children: [
                TextSpan(
                  text: missing.isEmpty
                      ? plan['path'] as String
                      : '$existing${existing!.endsWith('/') ? '' : '/'}',
                ),
                if (missing.isNotEmpty)
                  TextSpan(
                    text: missing.join('/'),
                    style: const TextStyle(
                      color: newInk,
                      backgroundColor: newBackground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
            style: const TextStyle(fontSize: 13, height: 1.6, color: ink),
          ),
        const SizedBox(height: 8),
        Text(
          loading
              ? '正在核对路径…'
              : plan == null
              ? '路径尚未确认，暂不能保存'
              : missing.isEmpty
              ? '将使用已有文件夹，原文件保持不变'
              : '高亮部分将新建（${missing.length} 级文件夹）',
          key: const ValueKey('workspace-path-status'),
          style: TextStyle(
            fontSize: 11,
            height: 1.5,
            color: missing.isEmpty ? muted : newInk,
          ),
        ),
      ],
    );
  }

  Widget locationCard() {
    void edit() {
      setState(() => editingPath = true);
      pathFocus.requestFocus();
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
      decoration: BoxDecoration(
        color: soft,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '项目文件夹',
                  style: TextStyle(fontSize: 12, color: muted),
                ),
              ),
              if (editingPath)
                TextButton(
                  onPressed: locked
                      ? null
                      : () {
                          pathFocus.unfocus();
                          setState(() => editingPath = false);
                        },
                  child: const Text('收起编辑', style: TextStyle(fontSize: 12)),
                )
              else
                IconButton(
                  tooltip: '输入路径',
                  onPressed: locked ? null : edit,
                  icon: const Icon(Icons.edit_outlined, size: 18, color: muted),
                ),
            ],
          ),
          if (editingPath) ...[
            TextField(
              key: const ValueKey('workspace-path'),
              controller: location,
              focusNode: pathFocus,
              enabled: !locked,
              keyboardType: TextInputType.url,
              autocorrect: false,
              textInputAction: TextInputAction.go,
              style: const TextStyle(fontSize: 14, height: 1.5),
              decoration: InputDecoration(
                hintText: '输入电脑上的绝对路径',
                border: InputBorder.none,
                suffixIcon: IconButton(
                  tooltip: '核对路径',
                  onPressed: locked ? null : () => load(location.text.trim()),
                  icon: const Icon(Icons.arrow_forward_rounded, size: 20),
                ),
              ),
              onChanged: changedPath,
              onSubmitted: (path) => load(path.trim()),
            ),
            const SizedBox(height: 10),
          ],
          pathPreview(),
        ],
      ),
    );
  }

  Widget directoryRow(String title, String path, {bool parent = false}) =>
      Material(
        color: Colors.white,
        child: InkWell(
          key: ValueKey('workspace-folder:$path'),
          onTap: locked || loading ? null : () => load(path),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 2),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: soft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    parent ? Icons.arrow_upward_rounded : Icons.folder_outlined,
                    size: 20,
                    color: muted,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, height: 1.4),
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, size: 20, color: muted),
              ],
            ),
          ),
        ),
      );

  Widget footer() => Container(
    key: const ValueKey('workspace-footer'),
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
    decoration: const BoxDecoration(
      color: Colors.white,
      border: Border(top: BorderSide(color: line)),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null) ...[
          Text(
            error!,
            key: const ValueKey('workspace-error'),
            style: const TextStyle(
              fontSize: 12,
              height: 1.4,
              color: Color(0xffa34232),
            ),
          ),
          const SizedBox(height: 10),
        ],
        FilledButton(
          key: const ValueKey('workspace-save'),
          style: FilledButton.styleFrom(
            backgroundColor: ink,
            minimumSize: const Size.fromHeight(50),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          onPressed:
              saving || (submission == null && (loading || preview == null))
              ? null
              : save,
          child: Text(
            saving
                ? '正在保存…'
                : submission != null
                ? '重试并核对结果'
                : '确认并开始聊天',
            textAlign: TextAlign.center,
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final folders = directory?['directories'] as List? ?? [];
    final parent = directory?['parent'] as String?;
    return PopScope(
      canPop: !locked,
      child: Scaffold(
        appBar: AppBar(
          title: const Text(
            '新建项目',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                  children: [
                    const Text(
                      '选择已有文件夹，或输入新文件夹路径。',
                      style: TextStyle(fontSize: 12, height: 1.6, color: muted),
                    ),
                    const SizedBox(height: 20),
                    nameCard(),
                    const SizedBox(height: 16),
                    locationCard(),
                    const SizedBox(height: 24),
                    const Text(
                      '选择文件夹',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (directory != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6, bottom: 8),
                        child: Text(
                          '当前浏览：${directory!['path']}',
                          style: const TextStyle(
                            fontSize: 11,
                            height: 1.5,
                            color: muted,
                          ),
                        ),
                      ),
                    if (loading) const LinearProgressIndicator(minHeight: 2),
                    if (directory == null && !loading)
                      TextButton.icon(
                        onPressed: () => load(
                          location.text.isEmpty ? null : location.text.trim(),
                        ),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('重新核对路径'),
                      ),
                    if (parent != null)
                      directoryRow('上一级', parent, parent: true),
                    for (final item in folders) ...[
                      directoryRow(
                        item['name'] as String,
                        item['path'] as String,
                      ),
                      const Padding(
                        padding: EdgeInsets.only(left: 50),
                        child: Divider(height: 1, color: line),
                      ),
                    ],
                    if (directory != null && folders.isEmpty && !loading)
                      const Padding(
                        padding: EdgeInsets.all(20),
                        child: Text(
                          '没有可显示的子文件夹，可修改上方项目文件夹路径。',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.6,
                            color: muted,
                          ),
                        ),
                      ),
                    if (directory?['truncated'] == true)
                      const Text(
                        '仅显示前 1000 个文件夹，可输入完整路径。',
                        style: TextStyle(fontSize: 11, color: muted),
                      ),
                  ],
                ),
              ),
              footer(),
            ],
          ),
        ),
      ),
    );
  }
}
