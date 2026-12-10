import 'package:flutter/services.dart';

import '../errors/api_failure.dart';
import '../json.dart';

/// Serializes the native picker and cleanup so an uncommitted selection cannot
/// be removed while the app is deciding whether to keep it.
class AttachmentFiles {
  final Future<Set<String>> Function()? readSavedPaths;
  final MethodChannel channel;
  final void Function()? onCleanupFailure;
  Future<void> _queue = Future.value();

  AttachmentFiles({
    this.readSavedPaths,
    this.channel = const MethodChannel('xon/device'),
    this.onCleanupFailure,
  });

  Future<void> _serialize(Future<void> Function() work) {
    final task = _queue.then((_) => work());
    _queue = task.catchError((Object _) {});
    return task;
  }

  Future<void> choose(
    String source,
    Future<void> Function(Json attachment) accept,
    Set<String> Function() livePaths,
  ) => _serialize(() async {
    try {
      final result = await channel.invokeMapMethod<String, dynamic>(
        'pickAttachment',
        source,
      );
      if (result != null) await accept(result);
    } on PlatformException catch (error) {
      throw ApiFailure(error.code);
    } on MissingPluginException {
      throw ApiFailure('attachment_picker_unavailable');
    } finally {
      await _prune(livePaths);
    }
  });

  Future<void> prune(Set<String> Function() livePaths) =>
      _serialize(() => _prune(livePaths));

  Future<void> _prune(Set<String> Function() livePaths) async {
    final read = readSavedPaths;
    if (read == null) return;
    try {
      final saved = await read();
      await channel.invokeMethod<void>(
        'pruneAttachments',
        {...saved, ...livePaths()}.toList(),
      );
    } on MissingPluginException {
      // Attachment picking and cleanup are provided by Android.
    } catch (_) {
      onCleanupFailure?.call();
    }
  }
}
