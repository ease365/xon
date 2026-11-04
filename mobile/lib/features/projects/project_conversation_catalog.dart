import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data.dart';

class CatalogContext {
  final ServerApi? api;
  final ServerIdentity? identity;
  final String prefix;
  final String? conversationId;
  final int selectionGeneration;
  final String provider;
  final bool agentWorkspaces;
  final bool online,
      disposed,
      sending,
      hasActiveRun,
      hasPending,
      conversationTitles,
      titleSuggestions,
      conversationDeletion,
      workspacePathPlanning,
      workspaceRenaming,
      workspaceDeletion;
  const CatalogContext({
    required this.api,
    required this.identity,
    required this.prefix,
    required this.conversationId,
    required this.selectionGeneration,
    required this.online,
    required this.disposed,
    required this.sending,
    required this.hasActiveRun,
    required this.hasPending,
    required this.conversationTitles,
    required this.titleSuggestions,
    required this.conversationDeletion,
    required this.workspacePathPlanning,
    required this.workspaceRenaming,
    required this.workspaceDeletion,
    this.provider = 'claude',
    this.agentWorkspaces = false,
  });
}

class ProjectConversationCatalog {
  final CatalogContext Function() readContext;
  final LocalCache cache;
  final Future<void> Function(String, dynamic) saveLocal;
  final Future<void> Function(String) removeLocalConversation;
  final Future<void> Function(String?) newConversation;
  final void Function(String) cancelDraftForKey;
  final void Function() cacheCurrent, notify;
  CatalogContext get context => readContext();
  ProjectConversationCatalog({
    required this.readContext,
    required this.cache,
    required this.saveLocal,
    required this.removeLocalConversation,
    required this.newConversation,
    required this.cancelDraftForKey,
    required this.cacheCurrent,
    required this.notify,
  });
  String workspaceRoute([String? id]) => Uri(
    path: id == null
        ? '/v1/workspaces'
        : '/v1/workspaces/${Uri.encodeComponent(id)}',
    queryParameters: context.agentWorkspaces
        ? {'provider': context.provider}
        : null,
  ).toString();
  List<Json> conversations = [], workspaces = [];
  String? workspaceId,
      renamingWorkspaceId,
      deletingWorkspaceId,
      renamingConversationId,
      deletingConversationId;
  int workspaceGeneration = 0;
  final deletedWorkspaceIds = <String>{};
  void mergeProviderSession(Json value) {
    final id = value['providerSessionId'];
    if (id is! String || id.isEmpty) return;
    final conversation = conversations
        .where((c) => c['id'] == value['id'])
        .firstOrNull;
    if (conversation == null || conversation['providerSessionId'] == id) return;
    conversation['providerSessionId'] = id;
    unawaited(saveLocal('${context.prefix}:conversations', conversations));
  }

  bool mergeTitle(Json value) {
    if (value['title'] is! String) return false;
    final existing = conversations
        .where((c) => c['id'] == value['id'])
        .firstOrNull;
    if (existing == null) return false;
    final revision = value['titleRevision'] as int? ?? 0;
    if (revision < (existing['titleRevision'] as int? ?? 0)) return false;
    if (existing['title'] == value['title'] &&
        existing['titleRevision'] == revision &&
        (value['titleSource'] == null ||
            existing['titleSource'] == value['titleSource'])) {
      return false;
    }
    existing['title'] = value['title'];
    existing['titleRevision'] = revision;
    if (value['titleSource'] != null) {
      existing['titleSource'] = value['titleSource'];
    }
    unawaited(saveLocal('${context.prefix}:conversations', conversations));
    return true;
  }

  Future<void> refreshConversationTitles() async {
    if (!context.online || !context.conversationTitles || context.api == null) {
      return;
    }
    final api = context.api!;
    try {
      final result = await api.request('GET', '/v1/conversations');
      if (context.disposed || !identical(api, context.api)) return;
      var changed = false;
      for (final value in jsonRecords(result['conversations'])) {
        changed = mergeTitle(value) || changed;
      }
      if (changed) notify();
    } catch (_) {
      /* Keep cached titles; this is not a connection probe. */
    }
  }

  Future<void> refreshHistoryConversations() async {
    final c = context, api = context.api;
    if (!c.online || api == null) return;
    final generation = ++_historyGeneration;
    final result = await api.request('GET', '/v1/conversations');
    if (context.disposed ||
        !identical(api, context.api) ||
        c.provider != context.provider ||
        generation != _historyGeneration) {
      return;
    }
    conversations = jsonRecords(result['conversations'])
        .where(
          (item) =>
              (item['provider'] ?? 'claude') == c.provider &&
              !deletedWorkspaceIds.contains(item['workspaceId']),
        )
        .toList();
    await saveLocal('${c.prefix}:conversations', conversations);
    notify();
  }

  int _historyGeneration = 0;

  Future<String> suggestConversationTitle(
    String id,
    String requestId,
    int revision,
    String model,
  ) async {
    if (!context.online || context.api == null) {
      throw ApiFailure('connection_required');
    }
    if (!context.titleSuggestions) {
      throw ApiFailure('title_suggestions_unavailable');
    }
    final api = context.api!,
        selected = context.conversationId,
        generation = context.selectionGeneration;
    final result = await api.request(
      'POST',
      '/v1/conversations/$id/title-suggestion',
      {'clientRequestId': requestId, 'revision': revision, 'model': model},
    );
    if (context.disposed ||
        !identical(api, context.api) ||
        selected != context.conversationId ||
        generation != context.selectionGeneration) {
      throw ApiFailure('connection_changed');
    }
    final target = conversations.where((item) => item['id'] == id).firstOrNull;
    if (target == null) throw ApiFailure('conversation_not_found');
    if ((target['titleRevision'] as int? ?? 0) != revision ||
        result['revision'] != revision) {
      throw ApiFailure('conversation_title_changed');
    }
    final title = result['title'];
    if (title is! String || title.trim().isEmpty || title.runes.length > 32) {
      throw ApiFailure('title_suggestion_failed');
    }
    return title;
  }

  Future<void> renameConversation(String id, String title, int revision) async {
    if (!context.online || context.api == null) {
      throw ApiFailure('connection_required');
    }
    if (!context.conversationTitles) {
      throw ApiFailure('conversation_titles_unavailable');
    }
    if (renamingConversationId != null || deletingConversationId == id) {
      throw ApiFailure('conversation_renaming');
    }
    title = title.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (title.isEmpty || title.runes.length > 80) {
      throw ApiFailure('invalid_conversation_title');
    }
    final api = context.api!;
    final identityAtStart = context.identity;
    renamingConversationId = id;
    notify();
    try {
      final result = await api.request('PATCH', '/v1/conversations/$id/title', {
        'title': title,
        'revision': revision,
      });
      if (context.disposed ||
          !identical(api, context.api) ||
          !identical(identityAtStart, context.identity)) {
        throw ApiFailure('connection_changed');
      }
      mergeTitle(result);
      if (context.conversationId == id) cacheCurrent();
    } catch (failure) {
      if (failure is ApiFailure &&
          failure.code == 'conversation_title_changed') {
        final result = await api.request('GET', '/v1/conversations');
        if (!context.disposed &&
            identical(api, context.api) &&
            identical(identityAtStart, context.identity)) {
          for (final value in jsonRecords(result['conversations'])) {
            mergeTitle(value);
          }
        }
      }
      rethrow;
    } finally {
      renamingConversationId = null;
      notify();
    }
  }

  Future<void> deleteConversation(String id) async {
    if (!context.online || context.api == null) {
      throw ApiFailure('connection_required');
    }
    if (!context.conversationDeletion) {
      throw ApiFailure('conversation_deletion_unavailable');
    }
    if (deletingConversationId != null) {
      throw ApiFailure('conversation_deleting');
    }
    if (context.sending ||
        (context.conversationId == id &&
            (context.hasActiveRun || context.hasPending))) {
      throw ApiFailure('conversation_busy');
    }
    final api = context.api!;
    deletingConversationId = id;
    _historyGeneration++;
    notify();
    try {
      await api.request('DELETE', '/v1/conversations/$id');
      if (identical(api, context.api) && !context.disposed) {
        await removeLocalConversation(id);
      }
    } finally {
      deletingConversationId = null;
      notify();
    }
  }

  Future<Json> browseDirectories([String? path]) async {
    if (!context.online || context.api == null) {
      throw ApiFailure('connection_required');
    }
    return context.api!.request(
      'GET',
      Uri(
        path: '/v1/directories',
        queryParameters: path == null ? null : {'path': path},
      ).toString(),
    );
  }

  Future<Json> inspectWorkspacePath([String? path]) async {
    if (!context.online || context.api == null) {
      throw ApiFailure('connection_required');
    }
    if (!context.workspacePathPlanning) {
      throw ApiFailure('workspace_path_planning_unavailable');
    }
    final api = context.api!;
    final result = await api.request(
      'GET',
      Uri(
        path: '/v1/workspace-path',
        queryParameters: path == null ? null : {'path': path},
      ).toString(),
    );
    if (context.disposed || !identical(api, context.api)) {
      throw ApiFailure('connection_changed');
    }
    return result;
  }

  Future<void> registerWorkspace(Json input) async {
    if (!context.online || context.api == null) {
      throw ApiFailure('connection_required');
    }
    if (context.sending) throw ApiFailure('message_sending');
    final api = context.api!;
    final result = await api.request('POST', '/v1/workspaces', {
      ...input,
      if (context.agentWorkspaces) 'provider': context.provider,
    });
    if (context.disposed || !identical(api, context.api)) {
      throw ApiFailure('connection_changed');
    }
    workspaceGeneration++;
    final workspace = result['workspace'] as Json;
    workspaces = [
      ...workspaces.where((w) => w['id'] != workspace['id']),
      workspace,
    ];
    await saveLocal('${context.prefix}:workspaces', workspaces);
    await newConversation(workspace['id'] as String);
  }

  Future<void> renameWorkspace(
    String id,
    String name,
    String previousName,
  ) async {
    if (!context.online || context.api == null) {
      throw ApiFailure('connection_required');
    }
    if (!context.workspaceRenaming) {
      throw ApiFailure('workspace_renaming_unavailable');
    }
    if (renamingWorkspaceId != null || deletingWorkspaceId != null) {
      throw ApiFailure('workspace_busy');
    }
    final api = context.api!;
    renamingWorkspaceId = id;
    workspaceGeneration++;
    notify();
    try {
      final result = await api.request('PATCH', workspaceRoute(id), {
        'name': name,
        'previousName': previousName,
      });
      if (context.disposed || !identical(api, context.api)) {
        throw ApiFailure('connection_changed');
      }
      workspaceGeneration++;
      final workspace = result['workspace'] as Json;
      workspaces = [
        for (final item in workspaces) item['id'] == id ? workspace : item,
      ];
      await saveLocal('${context.prefix}:workspaces', workspaces);
    } catch (failure) {
      if (failure is ApiFailure &&
          failure.code == 'workspace_name_changed' &&
          identical(api, context.api)) {
        await refreshWorkspaces();
      }
      rethrow;
    } finally {
      if (identical(api, context.api)) {
        renamingWorkspaceId = null;
        notify();
      }
    }
  }

  Future<void> deleteWorkspace(String id) async {
    if (!context.online || context.api == null) {
      throw ApiFailure('connection_required');
    }
    if (!context.workspaceDeletion) {
      throw ApiFailure('workspace_deletion_unavailable');
    }
    if (deletingWorkspaceId != null ||
        context.sending ||
        (workspaceId == id && (context.hasActiveRun || context.hasPending))) {
      throw ApiFailure('workspace_busy');
    }
    final api = context.api!;
    deletingWorkspaceId = id;
    _historyGeneration++;
    notify();
    try {
      final result = await api.request('DELETE', workspaceRoute(id));
      if (context.disposed || !identical(api, context.api)) return;
      workspaceGeneration++;
      deletedWorkspaceIds.add(id);
      final newDraft = '${context.prefix}:draft:new:$id';
      cancelDraftForKey(newDraft);
      await cache.write(newDraft, null);
      await cache.write('attachments:$newDraft', null);
      final ids = {
        ...conversations
            .where((c) => c['workspaceId'] == id)
            .map((c) => c['id'] as String),
        ...((result['conversationIds'] as List?)?.cast<String>() ?? <String>[]),
      };
      for (final conversation in ids) {
        if (context.disposed || !identical(api, context.api)) return;
        await removeLocalConversation(conversation);
      }
      if (context.disposed || !identical(api, context.api)) return;
      workspaces = workspaces.where((w) => w['id'] != id).toList();
      await saveLocal('${context.prefix}:workspaces', workspaces);
      if (workspaceId == id) {
        workspaceId = workspaces.firstOrNull?['id'] as String?;
        await newConversation(null);
      }
    } finally {
      if (identical(api, context.api)) {
        deletingWorkspaceId = null;
        notify();
      }
    }
  }

  Future<void> refreshWorkspaces() async {
    if (!context.online || context.api == null) return;
    final api = context.api!;
    final generation = ++workspaceGeneration;
    final result = await api.request('GET', workspaceRoute());
    if (context.disposed ||
        !identical(api, context.api) ||
        generation != workspaceGeneration) {
      return;
    }
    final latest = jsonRecords(result['workspaces'])
        .where(
          (w) =>
              !deletedWorkspaceIds.contains(w['id']) &&
              (!context.agentWorkspaces ||
                  (w['provider'] ?? 'claude') == context.provider),
        )
        .toList();
    if (latest.length == workspaces.length &&
        List.generate(
          latest.length,
          (i) => mapEquals(latest[i], workspaces[i]),
        ).every((same) => same)) {
      return;
    }
    workspaces = latest;
    await saveLocal('${context.prefix}:workspaces', workspaces);
    notify();
  }
}
