import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import 'controller.dart';
import 'data.dart';
import 'features/chat/presentation/chat_palette.dart' show muted;

class WorkspaceScreen extends StatefulWidget {
  final ChatController controller;
  const WorkspaceScreen({super.key, required this.controller});
  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends State<WorkspaceScreen> {
  final name = TextEditingController();
  late final Object? pairedIdentity;
  late final String? selectedAgent;
  Json? directory, submission;
  String? selectedPath, error;
  bool loading = false, saving = false, named = false;
  bool get locked => saving || submission != null;
  static const ink = Color(0xff242428),
      soft = Color(0xfff5f5f6),
      line = Color(0xffeeeeef);

  @override
  void initState() {
    super.initState();
    pairedIdentity = widget.controller.identity;
    selectedAgent = widget.controller.selectedAgent;
    unawaited(browse());
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void requireCurrentConnection() {
    if (!identical(pairedIdentity, widget.controller.identity) ||
        selectedAgent != widget.controller.selectedAgent) {
      throw ApiFailure('connection_changed');
    }
  }

  void selectFolder(String path) {
    selectedPath = path;
    if (!named) {
      name.text =
          path.split('/').where((part) => part.isNotEmpty).lastOrNull ?? '';
    }
  }

  Future<void> browse([String? path, bool select = true]) async {
    if (loading || locked) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      requireCurrentConnection();
      final result = await widget.controller.browseDirectories(path);
      if (!mounted) return;
      requireCurrentConnection();
      setState(() {
        directory = result;
        if (select) selectFolder(result['path'] as String);
      });
    } catch (failure) {
      if (mounted) {
        setState(
          () => error = failure is ApiFailure
              ? failure.toString()
              : '无法读取电脑文件夹，请检查连接后重试。',
        );
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> createFolder(String parent) async {
    FocusManager.instance.primaryFocus?.unfocus();
    var refreshAfterDialog = false;
    final result = await showDialog<Json>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CreateFolderDialog(
        parent: parent,
        create: (value) async {
          requireCurrentConnection();
          try {
            final result = await widget.controller.createDirectory(
              parent,
              value,
            );
            requireCurrentConnection();
            return result;
          } on ApiFailure catch (failure) {
            refreshAfterDialog |= failure.code == 'directory_exists';
            rethrow;
          } catch (_) {
            refreshAfterDialog = true;
            rethrow;
          }
        },
      ),
    );
    if (!mounted) return;
    if (result == null) {
      if (refreshAfterDialog) await browse(parent, false);
      return;
    }
    try {
      requireCurrentConnection();
      final path = result['path'] as String;
      setState(() {
        directory = {
          ...directory!,
          'directories': [
            result,
            ...(directory!['directories'] as List).where(
              (item) => item['path'] != path,
            ),
          ],
        };
        selectFolder(path);
        error = null;
      });
    } on ApiFailure catch (failure) {
      setState(() => error = failure.toString());
    }
  }

  Future<void> save() async {
    if (saving || (submission == null && (selectedPath == null || loading))) {
      return;
    }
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
        'path': selectedPath,
        'create': false,
      };
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      requireCurrentConnection();
      await widget.controller.registerWorkspace(submission!);
      if (mounted) Navigator.pop(context);
    } catch (failure) {
      if (!mounted) return;
      if (failure is ApiFailure) {
        setState(() {
          submission = null;
          error = failure.toString();
        });
      } else {
        setState(() => error = '尚未确认保存结果，请点击重试并核对原请求。');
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

  Widget locationCard() => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: soft,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('项目文件夹', style: TextStyle(fontSize: 12, color: muted)),
        const SizedBox(height: 8),
        Text(
          selectedPath ?? '请选择文件夹',
          key: const ValueKey('workspace-selected-folder'),
          style: const TextStyle(fontSize: 13, height: 1.6, color: ink),
        ),
      ],
    ),
  );

  Widget directoryRow(String title, String path, {bool parent = false}) =>
      Material(
        color: Colors.white,
        child: InkWell(
          key: ValueKey('workspace-folder:$path'),
          onTap: locked || loading ? null : () => browse(path),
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
              saving ||
                  (submission == null && (loading || selectedPath == null))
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
    final browsingPath = directory?['path'] as String?;
    return PopScope(
      canPop: !locked,
      child: Scaffold(
        appBar: AppBar(title: const Text('新建项目')),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                  children: [
                    nameCard(),
                    const SizedBox(height: 16),
                    locationCard(),
                    const SizedBox(height: 24),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text(
                          '选择文件夹',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (browsingPath != null &&
                            widget.controller.directoryCreation)
                          TextButton.icon(
                            key: const ValueKey('workspace-new-folder'),
                            onPressed: locked || loading
                                ? null
                                : () => createFolder(browsingPath),
                            icon: const Icon(
                              Icons.create_new_folder_outlined,
                              size: 19,
                            ),
                            label: const Text('新建文件夹'),
                          ),
                      ],
                    ),
                    if (browsingPath != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6, bottom: 8),
                        child: Text(
                          '当前浏览：$browsingPath',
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
                        onPressed: browse,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('重新读取文件夹'),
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
                          '暂无子文件夹',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.6,
                            color: muted,
                          ),
                        ),
                      ),
                    if (directory?['truncated'] == true)
                      const Text(
                        '仅显示前 1000 个文件夹。',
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

class _CreateFolderDialog extends StatefulWidget {
  final String parent;
  final Future<Json> Function(String) create;
  const _CreateFolderDialog({required this.parent, required this.create});

  @override
  State<_CreateFolderDialog> createState() => _CreateFolderDialogState();
}

class _CreateFolderDialogState extends State<_CreateFolderDialog> {
  final input = TextEditingController();
  bool creating = false;
  String? error;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (creating) return;
    final value = input.text.trim();
    if (value.isEmpty) {
      setState(() => error = '请输入文件夹名称。');
      return;
    }
    setState(() {
      creating = true;
      error = null;
    });
    try {
      final result = await widget.create(value);
      if (mounted) Navigator.pop(context, result);
    } catch (failure) {
      if (mounted) {
        setState(() {
          creating = false;
          error = failure is ApiFailure
              ? failure.toString()
              : '尚未确认创建结果，关闭弹窗后可在列表中核对。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !creating,
    child: AlertDialog(
      title: const Text('新建文件夹'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('新建位置', style: TextStyle(fontSize: 12, color: muted)),
          Text(widget.parent),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('workspace-folder-name'),
            controller: input,
            autofocus: true,
            enabled: !creating,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => submit(),
            onChanged: (_) {
              if (error != null) setState(() => error = null);
            },
            decoration: InputDecoration(
              labelText: '文件夹名称',
              errorText: error,
              errorMaxLines: 3,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: creating ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('workspace-confirm-folder'),
          onPressed: creating ? null : submit,
          child: Text(creating ? '创建中…' : '创建'),
        ),
      ],
    ),
  );
}
