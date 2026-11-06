import 'action_menu.dart';

import 'package:flutter/material.dart';

import 'data.dart';
import 'features/chat/presentation/chat_palette.dart' show muted;

String fileChangesLabel(Json changes) {
  final total = changes['total'] as int? ?? 0;
  return switch (changes['state']) {
    'available' => total == 0 ? '未检测到文件变化' : '$total 个文件变化',
    'partial' => total == 0 ? '文件变化未完整核对' : '至少 $total 个文件变化 · 核对不完整',
    _ => '无法核对文件变化',
  };
}

class FileChangesSummary extends StatelessWidget {
  final Json changes;
  final VoidCallback onTap;
  const FileChangesSummary({
    super.key,
    required this.changes,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final total = changes['total'] as int? ?? 0;
    final counts = total > 0 && changes['state'] != 'unavailable';
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xffe8e8eb)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              const Icon(
                Icons.description_outlined,
                size: 19,
                color: muted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fileChangesLabel(changes),
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      counts
                          ? '新增 ${changes['added'] ?? 0} · 修改 ${changes['modified'] ?? 0} · 删除 ${changes['deleted'] ?? 0}'
                          : changes['state'] == 'available'
                          ? '查看核对范围'
                          : '查看核对说明',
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
              const Icon(
                Icons.chevron_right_rounded,
                size: 19,
                color: muted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class FileChangesDetails extends StatelessWidget {
  final Json changes;
  final String storageId;
  const FileChangesDetails({
    super.key,
    required this.changes,
    this.storageId = '',
  });
  @override
  Widget build(BuildContext context) {
    final files = (changes['files'] as List? ?? []).cast<Map>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '新增 ${changes['added'] ?? 0} · 修改 ${changes['modified'] ?? 0} · 删除 ${changes['deleted'] ?? 0}',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (changes['state'] != 'available') ...[
          const SizedBox(height: 10),
          const Text(
            '文件过多、目录无法访问或核对超时，结果可能不完整，不能据此判断没有改动。',
            style: TextStyle(fontSize: 12, color: Color(0xff9a6600)),
          ),
        ],
        if (changes['state'] == 'available' && files.isEmpty) ...[
          const SizedBox(height: 12),
          const Text('本轮未检测到项目文件变化。'),
        ],
        for (final file in files)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  switch (file['kind']) {
                    'added' => '新增',
                    'deleted' => '删除',
                    _ => '修改',
                  },
                  style: TextStyle(
                    fontSize: 12,
                    color: switch (file['kind']) {
                      'added' => const Color(0xff147d64),
                      'deleted' => destructiveColor,
                      _ => const Color(0xff4569a2),
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SelectableText(
                    key: PageStorageKey(
                      'file-change-text:$storageId:${file['path']}',
                    ),
                    file['path'] as String? ?? '',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        if (changes['truncated'] == true) ...[
          const SizedBox(height: 12),
          Text(
            '仅展示前 ${files.length} 个路径，共检测到 ${changes['total']} 个文件变化。',
            style: const TextStyle(fontSize: 12),
          ),
        ],
        const SizedBox(height: 16),
        const Text(
          '按执行前后的文件大小、修改时间及权限等信息核对，包含时间或权限变化；可能计入同时运行的其他程序改动。忽略常见依赖、缓存和构建目录，不跟随符号链接目标；不读取文件内容或生成代码差异。',
          style: TextStyle(fontSize: 11, height: 1.5, color: muted),
        ),
      ],
    );
  }
}
