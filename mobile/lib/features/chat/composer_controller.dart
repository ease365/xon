import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../data.dart';
import '../../attachments.dart';

// Scope calculation must not read send eligibility, which itself reads cache recovery.
String composerDraftKey(
  String prefix,
  String? conversationId,
  String? workspaceId,
) => '$prefix:draft:${conversationId ?? 'new:$workspaceId'}';

class ComposerContext {
  final ServerApi? api;
  final String prefix;
  final String? conversationId, workspaceId;
  final bool readyToSend,
      canRetry,
      attachmentsAvailable,
      conversationTitles,
      approvalModesAvailable,
      modelSelectionAvailable,
      tracing;
  final String approvalMode, selectedModel;
  final String provider;
  final String? voiceSessionId;
  final bool agentSelection;
  const ComposerContext({
    required this.api,
    required this.prefix,
    required this.conversationId,
    required this.workspaceId,
    required this.readyToSend,
    required this.canRetry,
    required this.attachmentsAvailable,
    required this.conversationTitles,
    required this.approvalModesAvailable,
    required this.modelSelectionAvailable,
    required this.tracing,
    required this.approvalMode,
    required this.selectedModel,
    this.provider = 'claude',
    this.agentSelection = false,
    this.voiceSessionId,
  });
  String get draftKey =>
      '$prefix:draft:${conversationId ?? 'new:$workspaceId'}';
}

class ComposerController {
  final LocalCache cache;
  final ComposerContext Function() readContext;
  final Future<void> Function(String, dynamic) saveLocal;
  final Future<void> Function(Json) onConversationCreated, onRunAccepted;
  final Future<void> Function() refreshAfterSubmit;
  final void Function(Object) onFailure;
  final void Function() notify, clearError;
  final void Function()? onAttachmentsReleased;
  ComposerController({
    required this.cache,
    required this.readContext,
    required this.saveLocal,
    required this.onConversationCreated,
    required this.onRunAccepted,
    required this.refreshAfterSubmit,
    required this.onFailure,
    required this.notify,
    required this.clearError,
    this.onAttachmentsReleased,
  });
  ComposerContext get context => readContext();
  String draft = '', source = 'text';
  List<Json> draftAttachments = [];
  Json? pending;
  bool sending = false;
  Timer? _draftTimer;
  String? _draftTimerKey;
  void cancelDraft() {
    _draftTimer?.cancel();
  }

  String get draftKey => context.draftKey;
  void cancelDraftForKey(String key) {
    if (_draftTimerKey == key) cancelDraft();
  }

  void dispose() => cancelDraft();
  void setDraft(String text, {String source = 'text'}) {
    draft = text;
    this.source = source;
    _draftTimer?.cancel();
    final key = context.draftKey;
    _draftTimerKey = key;
    _draftTimer = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(saveLocal(key, text)),
    );
    notify();
  }

  Future<void> addAttachment(Json value) async {
    if (sending || pending != null) throw ApiFailure('message_sending');
    if (draftAttachments.length >= attachmentCount) {
      throw ApiFailure('attachment_count_limit');
    }
    final size = value['size'] as int? ?? 0;
    if (size > attachmentLimit) throw ApiFailure('attachment_too_large');
    if (size <= 0) throw ApiFailure('attachment_empty');
    draftAttachments = [...draftAttachments, Map.of(value)];
    await saveLocal('attachments:${context.draftKey}', draftAttachments);
    notify();
  }

  Future<void> removeAttachment(String id) async {
    if (sending || pending != null) return;
    final remaining = draftAttachments.where((a) => a['id'] != id).toList();
    if (remaining.length == draftAttachments.length) return;
    draftAttachments = remaining;
    await saveLocal('attachments:${context.draftKey}', draftAttachments);
    onAttachmentsReleased?.call();
    notify();
  }

  Future<void> ensureConversation(String title) async {
    if (context.conversationId != null) return;
    final originalApi = context.api,
        prefix = context.prefix,
        workspace = context.workspaceId;
    final conversation = await context.api!.request(
      'POST',
      '/v1/conversations',
      {
        'workspaceId': context.workspaceId,
        if (context.agentSelection) 'provider': context.provider,
        'title': title,
        if (context.conversationTitles) 'autoTitle': true,
        if (context.approvalModesAvailable)
          'approvalMode': context.approvalMode,
        if (context.modelSelectionAvailable) 'model': context.selectedModel,
      },
    );
    if (context.api != originalApi ||
        context.prefix != prefix ||
        context.workspaceId != workspace ||
        context.conversationId != null) {
      throw ApiFailure('connection_changed');
    }
    await onConversationCreated(conversation);
  }

  Future<bool> send() async {
    if (!context.readyToSend ||
        sending ||
        pending != null ||
        (draft.trim().isEmpty && draftAttachments.isEmpty)) {
      return false;
    }
    final originalDraftKey = context.draftKey;
    sending = true;
    clearError();
    notify();
    try {
      if (draftAttachments.isNotEmpty && !context.attachmentsAvailable) {
        throw ApiFailure('attachments_unavailable');
      }
      await ensureConversation(
        String.fromCharCodes(
          (draft.trim().isEmpty
                  ? draftAttachments.first['name'] as String
                  : draft.trim())
              .runes
              .take(32),
        ),
      );
      await cache.write(context.draftKey, draft);
      await cache.write('attachments:${context.draftKey}', draftAttachments);
      final uploadApi = context.api!;
      for (final attachment in draftAttachments) {
        final file = File(attachment['path'] as String);
        if (!await file.exists()) throw ApiFailure('attachment_unavailable');
        if (await file.length() > attachmentLimit) {
          throw ApiFailure('attachment_too_large');
        }
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) throw ApiFailure('attachment_empty');
        if (bytes.length > attachmentLimit) {
          throw ApiFailure('attachment_too_large');
        }
        if (!identical(uploadApi, context.api)) {
          throw ApiFailure('connection_changed');
        }
        await uploadApi.request(
          'PUT',
          '/v1/conversations/${context.conversationId}/attachments/${attachment['id']}',
          {
            'name': attachment['name'],
            'mediaType': attachment['mediaType'],
            'base64': base64Encode(bytes),
          },
        );
        if (!identical(uploadApi, context.api)) {
          throw ApiFailure('connection_changed');
        }
      }
      final random = Random.secure();
      pending = {
        'clientRequestId': List.generate(
          16,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join(),
        'text': draft.trim(),
        if (draftAttachments.isNotEmpty)
          'attachments': draftAttachments.map(Json.of).toList(),
        'inputSource': source,
        if (source == 'voice_conversation' && context.voiceSessionId != null)
          'voiceSessionId': context.voiceSessionId,
        if (context.approvalModesAvailable)
          'approvalMode': context.approvalMode,
        if (context.modelSelectionAvailable) 'model': context.selectedModel,
        'draftKey': originalDraftKey,
      };
      await cache.write(
        '${context.prefix}:pending:${context.conversationId}',
        pending,
      );
      return await _submitPending();
    } catch (failure) {
      onFailure(failure);
      return false;
    } finally {
      sending = false;
      notify();
    }
  }

  Future<bool> _submitPending() async {
    final attachments = jsonRecords(pending!['attachments']);
    final response = await context.api!.request(
      'POST',
      '/v1/conversations/${context.conversationId}/runs',
      {
        'clientRequestId': pending!['clientRequestId'],
        'text': pending!['text'],
        if (attachments.isNotEmpty)
          'attachmentIds': attachments.map((a) => a['id']).toList(),
        if (context.tracing || pending!['voiceSessionId'] != null)
          'inputSource': pending!['inputSource'] ?? 'unknown',
        if (pending!['approvalMode'] != null)
          'approvalMode': pending!['approvalMode'],
        if (pending!['model'] != null) 'model': pending!['model'],
        if (pending!['voiceSessionId'] != null)
          'voiceSessionId': pending!['voiceSessionId'],
      },
    );
    final oldDraftKey = pending!['draftKey'] as String?;
    if (oldDraftKey != null) await saveLocal(oldDraftKey, '');
    if (oldDraftKey != null) {
      await saveLocal('attachments:$oldDraftKey', null);
    }
    await onRunAccepted(response['run'] as Json);
    pending = null;
    await saveLocal(
      '${context.prefix}:pending:${context.conversationId}',
      null,
    );
    draft = '';
    draftAttachments = [];
    await saveLocal('attachments:${context.draftKey}', null);
    _draftTimer?.cancel();
    await saveLocal(context.draftKey, '');
    if (attachments.isNotEmpty) onAttachmentsReleased?.call();
    await refreshAfterSubmit();
    return true;
  }

  Future<void> retryPending() async {
    if (pending == null || !context.canRetry || sending) return;
    sending = true;
    notify();
    try {
      // A previous pending write may have failed before any HTTP submission.
      await cache.write(
        '${context.prefix}:pending:${context.conversationId}',
        pending,
      );
      await _submitPending();
    } catch (failure) {
      onFailure(failure);
    } finally {
      sending = false;
      notify();
    }
  }
}
