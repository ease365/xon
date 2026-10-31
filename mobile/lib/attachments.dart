import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'data.dart';

const attachmentLimit = 10 * 1024 * 1024;
const attachmentCount = 5;

Future<Json?> pickAttachment(String source) async {
  try {
    final result = await const MethodChannel('xon/device')
        .invokeMapMethod<String, dynamic>('pickAttachment', source);
    return result == null ? null : Map<String, dynamic>.from(result);
  } on PlatformException catch (error) {
    throw ApiFailure(error.code);
  } on MissingPluginException {
    throw ApiFailure('attachment_picker_unavailable');
  }
}

class AttachmentSources extends StatelessWidget {
  final ValueChanged<String> onSelected;
  final VoidCallback onClose;
  const AttachmentSources({
    super.key,
    required this.onSelected,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) onClose();
    },
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Row(
        children: [
          for (final item in const [
            ('camera', '拍照', Icons.photo_camera_outlined),
            ('gallery', '相册', Icons.photo_library_outlined),
            ('file', '文件', Icons.attach_file_rounded),
          ]) ...[
            if (item.$1 != 'camera') const SizedBox(width: 10),
            Expanded(
              child: Material(
                color: const Color(0xfff5f5f5),
                borderRadius: BorderRadius.circular(20),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: ValueKey('attachment-source:${item.$1}'),
                  onTap: () => onSelected(item.$1),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 104),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 18,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(item.$3, size: 27),
                          const SizedBox(height: 8),
                          Text(
                            item.$2,
                            style: const TextStyle(fontSize: 15, height: 1.2),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

String attachmentSize(int bytes) => bytes >= 1024 * 1024
    ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB'
    : '${(bytes / 1024).ceil()} KB';

class AttachmentLabel extends StatelessWidget {
  final Json attachment;
  final VoidCallback? onRemove;
  const AttachmentLabel({super.key, required this.attachment, this.onRemove});
  @override
  Widget build(BuildContext context) => InputChip(
    avatar: Icon(
      (attachment['mediaType'] as String? ?? '').startsWith('image/')
          ? Icons.image_outlined
          : Icons.insert_drive_file_outlined,
      size: 18,
    ),
    label: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 190),
      child: Text(
        '${attachment['name']} · ${attachmentSize(attachment['size'] as int? ?? 0)}',
        overflow: TextOverflow.ellipsis,
      ),
    ),
    onDeleted: onRemove,
    deleteButtonTooltipMessage: '移除附件',
  );
}
