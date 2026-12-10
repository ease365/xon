import 'features/assistant/assistant_feed.dart';
import 'features/assistant/assistant_standby.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'connection_diagnostics.dart';
import 'data.dart';
import 'speech.dart';
import 'core/attachments/attachment_files.dart';
import 'core/storage/conversation_cache.dart';
import 'features/connection/connection_controller.dart';
import 'features/connection/connection_messages.dart';
import 'features/connection/automatic_host_path.dart';
import 'features/chat/conversation_sync.dart';
import 'features/chat/composer_controller.dart';
import 'features/projects/project_conversation_catalog.dart';
import 'features/voice/voice_conversation_controller.dart';
import 'features/voice/livekit_speech.dart';
import 'features/projects/history_sync_controller.dart';
import 'features/chat/conversation_runs.dart';

class ChatController extends ChangeNotifier {
  final LocalCache cache;
  final IdentityStore identities;
  late final ConnectionController connection;
  final conversationSync = ConversationSync();
  final _conversationRuns = ConversationRuns();
  late final ConversationCache conversationCache;
  late final ServerApi Function(ServerIdentity) apiFactory;
  final ConnectionDiagnostics diagnostics;
  late final SpeechController voice;
  late final ComposerController composer;
  late final ProjectConversationCatalog catalog;
  late final HistorySyncController historySync;
  late final VoiceConversationController voiceConversation;
  late final AttachmentFiles _attachmentFiles;
  ChatController({
    required this.cache,
    required this.identities,
    ServerApi Function(ServerIdentity)? apiFactory,
    SpeechController? voice,
    LiveKitSpeech? livekitVoice,
    ConnectionDiagnostics? diagnostics,
    AttachmentFiles? attachmentFiles,
  }) : diagnostics = diagnostics ?? ConnectionDiagnostics() {
    _attachmentFiles = attachmentFiles ?? AttachmentFiles();
    this.voice =
        voice ??
        SpeechController(
          transport: PinnedSpeechTransport(
            makeApi: (identity) {
              final api = _api;
              return api is PinnedServerApi && identical(api.identity, identity)
                  ? api.forkActivePath()
                  : PinnedServerApi(identity);
            },
          ),
        );
    this.apiFactory =
        apiFactory ??
        (identity) => PinnedServerApi(identity, diagnostics: this.diagnostics);
    connection = ConnectionController(
      onRetry: () => _connect(retry: true),
      onRetryScheduled: (delay) =>
          _connectionLog('retry_scheduled', delayMs: delay),
    );
    conversationCache = ConversationCache(
      cache,
      onBackgroundFailure: _cacheFailure,
    );
    catalog = ProjectConversationCatalog(
      cache: cache,
      readContext: () => CatalogContext(
        api: _api,
        identity: identity,
        prefix: _prefix,
        conversationId: conversationId,
        selectionGeneration: _generation,
        online: online,
        disposed: _disposed,
        sending: sending,
        hasActiveRun: activeRun != null,
        hasPending: pending != null,
        conversationTitles: conversationTitles,
        titleSuggestions: titleSuggestions,
        conversationDeletion: conversationDeletion,
        workspaceRenaming: workspaceRenaming,
        workspaceDeletion: workspaceDeletion,
        provider: selectedAgent ?? 'claude',
        agentWorkspaces: agentWorkspacesAvailable,
      ),
      saveLocal: _saveLocal,
      removeLocalConversation: _removeConversationLocally,
      newConversation: (workspace) => newConversation(workspace),
      cancelDraftForKey: (key) => composer.cancelDraftForKey(key),
      cacheCurrent: _cacheCurrent,
      notify: _notify,
    );
    historySync = HistorySyncController(
      cache: cache,
      readContext: () => HistorySyncContext(
        _api,
        identity,
        _serverPrefix,
        selectedAgent ?? 'claude',
        online,
        _foreground,
        connectionEpoch: _historyConnectionEpoch,
      ),
      refresh: _refreshAfterHistorySync,
    );
    composer = ComposerController(
      cache: cache,
      readContext: () => ComposerContext(
        api: _api,
        prefix: _prefix,
        conversationId: conversationId,
        workspaceId: workspaceId,
        readyToSend:
            online &&
            !agentSelectionRequired &&
            !changingAgent &&
            !changingComputer &&
            deletingConversationId == null &&
            !changingApprovalMode &&
            !changingModel &&
            activeRun == null &&
            !localRecoveryBlocked &&
            workspaceId != null,
        canRetry: online && !changingComputer && !localRecoveryBlocked,
        attachmentsAvailable: attachmentsAvailable,
        conversationTitles: conversationTitles,
        approvalModesAvailable: approvalModesAvailable,
        modelSelectionAvailable: modelSelectionAvailable,
        tracing: tracing,
        approvalMode: approvalMode,
        selectedModel: selectedModel,
        provider: selectedAgent ?? 'claude',
        agentSelection: agentSelectionAvailable,
        voiceSessionId: dialogueActive
            ? voiceConversation.livekit.voiceSessionId
            : null,
      ),
      saveLocal: _saveLocal,
      notify: _notify,
      clearError: () => error = null,
      onFailure: _failed,
      onConversationCreated: (conversation) async {
        final approval = conversation['approval'];
        if (approval is Map) {
          approvalRevision = approval['revision'] as int? ?? 0;
        }
        conversationId = conversation['id'] as String;
        _stayInNewConversation = false;
        conversations.insert(0, conversation);
        await _saveLocal('$_prefix:conversations', conversations);
      },
      onRunAccepted: (run) async {
        if (run['voiceSessionId'] != null) {
          voiceConversation.livekit.expectNarration(run['id'] as String);
        }
        _conversationRuns.accept(run);
        final conversation = conversations
            .where((c) => c['id'] == conversationId)
            .firstOrNull;
        if (conversation != null) {
          conversation['updatedAt'] =
              run['createdAt'] ?? DateTime.now().toUtc().toIso8601String();
          await _saveLocal('$_prefix:conversations', conversations);
        }
      },
      refreshAfterSubmit: () => select(conversationId!, afterSubmit: true),
      onAttachmentsReleased: _pruneAttachments,
    );
    voiceConversation = VoiceConversationController(
      voice: this.voice,
      livekit: livekitVoice,
      readContext: () => VoiceConversationContext(
        conversationId: conversationId,
        workspaceId: workspaceId,
        agent: selectedAgent,
        selectionGeneration: _generation,
        api: _api,
        identity: identity,
        draft: draft,
        online: online,
        configured: voiceConfigured,
        foreground: _foreground,
        disposed: _disposed,
        tracing: tracing,
        hasWorkspace: workspaceId != null,
        pending: pending != null,
        sending: sending,
        recoveryBlocked: localRecoveryBlocked,
        hasDraft: draft.trim().isNotEmpty || draftAttachments.isNotEmpty,
        activeRun: activeRun,
        messages: messages,
        interactions: interactions,
      ),
      notify: _notify,
      setVoiceDraft: (text) => setDraft(text, source: 'voice_conversation'),
      sendVoiceDraft: send,
      respondToQuestion: (interaction, answers) =>
          _respond(interaction, true, answers),
      saveAutoRead: (value) => _saveLocal('voice:autoRead', value),
    );
  }
  ServerIdentity? identity;
  ComputerPairings? _pairings;
  final _computerLabels = <String, String>{};
  List<ServerIdentity> get savedComputers => _pairings?.computers ?? const [];
  bool changingComputer = false;
  String savedComputerLabel(ServerIdentity computer) =>
      _computerLabels[computer.fingerprint] ?? computer.url.host;
  String? selectedAgent;
  bool agentSelectionAvailable = false;
  bool agentWorkspacesAvailable = false;
  bool changingAgent = false;
  List<Json> agents = [];
  bool get agentSelectionRequired =>
      agentSelectionAvailable && selectedAgent == null;
  String get agentName => switch (selectedAgent) {
    'codex' => 'Codex',
    'opencode' => 'OpenCode',
    'pi' => 'Pi',
    'trae' => 'TRAE',
    _ => 'Claude Code',
  };
  Json? get selectedAgentInfo =>
      agents.where((a) => a['id'] == selectedAgent).firstOrNull;
  bool get historySyncAvailable =>
      (selectedAgentInfo?['capabilities'] as Map?)?['historySync'] == true;
  bool agentCapability(String key) =>
      (selectedAgentInfo?['capabilities'] as Map?)?[key] != false;

  Future<void> selectAgent(String provider) async {
    if (!online || _api == null) throw ApiFailure('connection_required');
    if (!agents.any((a) => a['id'] == provider && a['available'] == true)) {
      throw ApiFailure('agent_unavailable');
    }
    if (sending ||
        pending != null ||
        changingModel ||
        changingApprovalMode ||
        changingAgent ||
        changingComputer) {
      throw ApiFailure('message_sending');
    }
    if (provider == selectedAgent) return;
    final target = identity, api = _api;
    void check() {
      if (_disposed || !identical(identity, target) || !identical(_api, api)) {
        throw ApiFailure('connection_changed');
      }
    }

    changingAgent = true;
    _notify();
    try {
      await endVoiceConversation();
      check();
      await cache.write(_draftKey, draft);
      check();
      composer.cancelDraft();
      _invalidateConnection();
      connection.goOffline();
      conversationSync.invalidate();
      await conversationSync.cancel();
      check();
      await cache.write('$_serverPrefix:agent', provider);
      check();
      unawaited(_flushCachedSnapshot().catchError(_cacheFailure));
      selectedAgent = provider;
      conversations = [];
      models = [];
      workspaceId = null;
      await newConversation();
      check();
      api?.close();
      _api = apiFactory(target!);
      await reconnect();
    } finally {
      changingAgent = false;
      _notify();
    }
  }

  ServerApi? _api;
  late final _hostPath = AutomaticHostPath(_directTransportLost);
  Object? _p2pPolicy;
  StreamSubscription<Object?>? _networkChanges;
  Timer? _networkDebounce;

  String get connectedPathLabel => identity?.usingRelay != true
      ? '已直连'
      : switch (_hostPath.path) {
          HostPath.relay => 'Xon 中继已连接',
          HostPath.direct => '已直连',
          HostPath.p2p => 'P2P 已连接',
        };

  Uri? get currentConnectionAddress {
    final target = identity;
    if (target?.usingRelay != true) return target?.url;
    return switch (_hostPath.path) {
      HostPath.relay => target?.relay?.url,
      HostPath.direct => _hostPath.directOrigin,
      HostPath.p2p => null,
    };
  }

  void watchDefaultNetwork(Stream<Object?> changes) {
    unawaited(_networkChanges?.cancel());
    _networkChanges = changes.listen((_) {
      if (_disposed ||
          !_foreground ||
          changingComputer ||
          identity?.usingRelay != true) {
        return;
      }
      _networkDebounce?.cancel();
      final api = _api;
      _networkDebounce = Timer(const Duration(milliseconds: 500), () {
        if (_disposed ||
            !_foreground ||
            changingComputer ||
            !identical(api, _api)) {
          return;
        }
        _invalidateConnection();
        connection.goOffline();
        connection.resetCycle();
        unawaited(_connect());
      });
    }, onError: (Object _) {});
  }

  bool get sending => composer.sending;
  set sending(bool value) => composer.sending = value;
  bool get online => connection.online;
  bool get connecting => connection.connecting;
  bool get _eventsReady => conversationSync.ready;
  set _eventsReady(bool value) => conversationSync.ready = value;
  bool get taskStateConfirmed => online && _eventsReady;
  Duration _serverOffset = Duration.zero;
  DateTime get serverNow => DateTime.now().toUtc().add(_serverOffset);
  bool get connectionFailed => connection.failed;
  bool get _recovering => connection.recovering;
  int get _retry => connection.retryCount;
  static const _maxRetries = ConnectionController.maxRetries;
  bool _mobileNetworkFailure = false;
  bool _reachabilityFailure = false;
  int _networkNoticeGeneration = 0;
  void _clearNetworkNotice() {
    _networkNoticeGeneration++;
    _mobileNetworkFailure = false;
    _reachabilityFailure = false;
  }

  Future<void> _checkFailureNetwork(int id, Object? failure) async {
    final generation = ++_networkNoticeGeneration;
    _mobileNetworkFailure = false;
    final target = identity;
    final network = await diagnostics.captureNetwork(id);
    if (_disposed ||
        !_foreground ||
        generation != _networkNoticeGeneration ||
        !identical(target, identity)) {
      return;
    }
    final networkFailure = isReachabilityFailure(failure);
    if (networkFailure &&
        target?.localNetwork == true &&
        network?['transport'] == 'cellular') {
      _mobileNetworkFailure = true;
      _notify();
    }
  }

  String _connectionStage = 'idle';
  Stopwatch? _connectionWatch;
  void _connectionLog(String event, {Object? failure, int? delayMs}) {
    final cause = failure is EventConnectionFailure ? failure.cause : failure;
    final id = diagnostics.record(
      event,
      origin: identity?.url.origin,
      stage: _connectionStage,
      attempt: _retry,
      foreground: _foreground,
      delayMs: delayMs,
      elapsedMs: _connectionWatch?.elapsedMilliseconds,
      source: failure == null ? null : failureSource(failure).name,
      error: failure == null
          ? null
          : failure is EventConnectionFailure
          ? failure.kind
          : failure is ApiFailure
          ? (failure.code == 'unauthorized' ? 'unauthorized' : 'api_error')
          : connectionErrorKind(failure),
      errno: cause == null ? null : connectionErrno(cause),
      closeCode: failure is EventConnectionFailure ? failure.closeCode : null,
    );
    if (event == 'connect_failed') {
      unawaited(_checkFailureNetwork(id, failure));
    } else if (event == 'attempt_start' || event == 'foreground') {
      unawaited(diagnostics.captureNetwork(id));
    }
  }

  String get connectionFailureSummary => '自动重试 $_maxRetries 次仍无法连接开发主机。';

  String? get connectionNotice {
    final base = connectionFailed
        ? '连接失败：$connectionFailureSummary'
        : error ?? cacheNotice;
    if (_mobileNetworkFailure && (connectionFailed || _recovering)) {
      return '${base ?? '与开发主机的连接已中断。'}'
          '\n失败时检测到手机默认使用移动网络，可能因此无法访问内网地址。可临时关闭移动数据，'
          '确认已连接开发主机所在的 Wi-Fi 后点击“重试”。\n${connectionNetworkHint(identity)}';
    }
    if (_reachabilityFailure && (connectionFailed || _recovering)) {
      return '$base\n${connectionNetworkHint(identity)}';
    }
    return connectionFailed ? '$base 请检查网络和主机上的 Xon 服务后点击“重试”。' : base;
  }

  String get connectionStatus => connecting
      ? (_retry > 0 ? '正在重试 $_retry/$_maxRetries' : '正在连接')
      : connectionFailed
      ? '连接失败'
      : online
      ? projectName
      : _recovering
      ? '等待重试 ${_retry + 1}/$_maxRetries'
      : '离线';
  String get connectionLabel => connecting
      ? '连接中'
      : connectionFailed
      ? '连接失败'
      : online
      ? '已连接'
      : identity == null
      ? '尚未配对'
      : '离线';
  String voiceProvider = 'volcengine';
  String get voiceProviderLabel => switch (voiceProvider) {
    'mimo' => '小米 MiMo',
    'volcengine' => '火山引擎',
    _ => '电脑配置的语音服务',
  };
  bool voiceConfigured = false;
  final assistantFeed = AssistantFeed();
  Set<String> _assistantProviders = {};
  bool get hasAssistant => _assistantProviders.isNotEmpty;
  bool get assistantAvailable =>
      identity?.usingRelay != true &&
      _assistantProviders.contains(selectedAgent ?? 'claude');
  Future<Json> assistantSnapshot({String? conversation}) async {
    if (!online || _api == null) throw ApiFailure('connection_required');
    return _api!.request(
      'GET',
      conversation == null
          ? '/v1/assistant/snapshot'
          : '/v1/assistant/snapshot?conversationId=$conversation',
    );
  }

  Future<void> adoptAssistantRun(String conversation) async {
    if (!online || _api == null || conversation != conversationId) {
      throw ApiFailure('connection_required');
    }
    await _api!.request(
      'POST',
      '/v1/assistant/conversations/$conversation/adopt',
    );
  }

  Future<void> assistantTaskAction(
    String id,
    String action, {
    String? requestId,
  }) async {
    if (!online || _api == null) throw ApiFailure('connection_required');
    if (action == 'cancel') {
      await _api!.request('DELETE', '/v1/assistant/tasks/$id');
    } else {
      await _api!.request('POST', '/v1/assistant/tasks/$id/resume', {
        'clientRequestId': requestId,
      });
    }
  }

  Future<void> assistantCallAction(String id, {required bool accept}) async {
    if (!online || _api == null || !_foreground) {
      throw ApiFailure('connection_required');
    }
    if (accept &&
        (sending || pending != null || dialogueActive || voiceStarting)) {
      throw ApiFailure('message_sending');
    }
    final identityAtStart = identity, api = _api!;
    final response = await api.request('POST', '/v1/assistant/calls/$id', {
      'action': accept ? 'accept' : 'decline',
    });
    if (!accept || identityAtStart != identity || !_foreground || _disposed) {
      return;
    }
    final call = Map<String, dynamic>.from(response['call'] as Map);
    final provider = response['provider'] as String;
    final target = call['conversationId'] as String;
    if (selectedAgent != provider && agentSelectionAvailable) {
      await selectAgent(provider);
    }
    if (identityAtStart != identity || !_foreground || _disposed) return;
    if (conversationId != target) {
      await cache.write(_draftKey, draft);
      if (identityAtStart != identity || !_foreground || _disposed) return;
      await select(target);
    }
    if (conversationId != target || !canStartDialogue) {
      throw ApiFailure('connection_required');
    }
    await _startVoiceConversation(callId: id);
  }

  bool get livekitAvailable => voiceConversation.livekitAvailable;
  SpeechController get dialogueSpeech => voiceConversation.speech;
  bool get queuedVoiceDraft => voiceConversation.queued;
  void cancelQueuedVoice() => voiceConversation.cancelQueued();

  bool get autoRead => voiceConversation.autoRead;
  set autoRead(bool value) => voiceConversation.autoRead = value;
  bool workspaceManagement = false;
  bool directoryCreation = false;
  bool workspaceDeletion = false;
  bool workspaceRenaming = false;
  String? get renamingWorkspaceId => catalog.renamingWorkspaceId;
  set renamingWorkspaceId(String? value) => catalog.renamingWorkspaceId = value;
  int get _workspaceGeneration => catalog.workspaceGeneration;
  set _workspaceGeneration(int value) => catalog.workspaceGeneration = value;
  String? get deletingWorkspaceId => catalog.deletingWorkspaceId;
  set deletingWorkspaceId(String? value) => catalog.deletingWorkspaceId = value;
  Set<String> get _deletedWorkspaceIds => catalog.deletedWorkspaceIds;
  bool conversationDeletion = false;
  bool conversationTitles = false;
  bool titleSuggestions = false;
  String? computerAccountName, computerSystemName;
  String get computerName =>
      identity == null ? '尚未配对主机' : computerAccountName ?? '开发主机';
  String get computerLabel {
    if (identity == null) return computerName;
    final parts = [?computerAccountName, ?computerSystemName];
    return parts.isEmpty ? '开发主机' : parts.join(' · ');
  }

  String? get renamingConversationId => catalog.renamingConversationId;
  set renamingConversationId(String? value) =>
      catalog.renamingConversationId = value;
  String? get deletingConversationId => catalog.deletingConversationId;
  set deletingConversationId(String? value) =>
      catalog.deletingConversationId = value;
  bool tracing = false;
  bool permissionRules = false;
  bool approvalModesAvailable = false, changingApprovalMode = false;
  bool modelSelectionAvailable = false, changingModel = false;
  bool attachmentsAvailable = false;
  List<Json> get draftAttachments => composer.draftAttachments;
  set draftAttachments(List<Json> value) => composer.draftAttachments = value;
  bool _stayInNewConversation = false;
  String selectedModel = 'default';
  List<Json> models = [];
  Map<String, List<Json>> executionEvents = {};
  final executionLoading = <String>{};
  final executionLoaded = <String>{};
  final executionErrors = <String, String>{};
  Map<String, Json> executionSummaries = {};
  final _executionRequests = <String, Object>{};
  String? _cacheNotice;
  final _unreadLocalKeys = <String>{};
  final _localReadTokens = <String, Object>{};
  int? _localRecoveryGeneration;
  bool get localRecoveryBlocked =>
      _localRecoveryGeneration == _generation || _localReadFailed;
  bool get _localReadFailed => [
    '$_prefix:pending:$conversationId',
    _draftKey,
    'attachments:$_draftKey',
  ].any(_unreadLocalKeys.contains);
  String? get cacheNotice =>
      _localReadFailed ? '本地草稿或待确认发送记录无法读取，已暂停发送以免重复提交。请点击重试。' : _cacheNotice;

  Future<T> _readLocal<T>(
    String key,
    Future<T> Function() read,
    T fallback, {
    bool protectsSend = false,
  }) async {
    final token = Object();
    _localReadTokens[key] = token;
    try {
      final value = await read();
      if (identical(_localReadTokens[key], token)) _unreadLocalKeys.remove(key);
      return value;
    } catch (_) {
      if (identical(_localReadTokens[key], token)) {
        if (protectsSend) _unreadLocalKeys.add(key);
        _cacheFailure(
          const StorageFailure(FailureSource.cache, StorageOperation.read),
        );
      }
      return fallback;
    } finally {
      if (identical(_localReadTokens[key], token)) _localReadTokens.remove(key);
    }
  }

  Future<void> _saveLocal(String key, dynamic value) async {
    // A failed read must never become an empty overwrite of an unread draft.
    if (_unreadLocalKeys.contains(key)) return;
    try {
      await cache.write(key, value);
    } catch (_) {
      _cacheFailure(
        const StorageFailure(FailureSource.cache, StorageOperation.write),
      );
    }
  }

  void _cacheFailure(Object failure) {
    _cacheNotice = '本地聊天缓存读写失败，在线连接不受影响，离线记录可能未保存。可点击重试。';
    diagnostics.record(
      'chat_cache_failed',
      source: failureSource(failure).name,
    );
    _notify();
  }

  List<Json> _mergeExecution(String runId, List<Json> saved) {
    final merged = <int, Json>{};
    final legacy = <Json>[];
    for (final event in [...saved, ...?executionEvents[runId]]) {
      final seq = event['seq'];
      if (seq is int) {
        merged[seq] = event;
      } else {
        legacy.add(event);
      }
    }
    return [
      ...legacy,
      ...(merged.values.toList()
        ..sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int))),
    ];
  }

  Future<String> loadFileDiff(
    String conversation,
    String runId,
    int index,
  ) async {
    if (_disposed || conversationId != conversation) {
      throw ApiFailure('file_diff_unavailable');
    }
    final api = _api, generation = _generation;
    if (!online || api == null) throw ApiFailure('file_diff_offline');
    final value = await api.request(
      'GET',
      '/v1/conversations/$conversation/runs/$runId/file-diffs/$index',
    );
    if (_disposed || conversationId != conversation) {
      throw ApiFailure('file_diff_unavailable');
    }
    if (!online || generation != _generation || !identical(api, _api)) {
      throw ApiFailure('file_diff_offline');
    }
    final patch = value['patch'];
    if (patch is! String || patch.isEmpty || patch.length > 128 * 1024) {
      throw const FormatException('Invalid file diff');
    }
    return patch;
  }

  Future<void> loadExecution(String runId) async {
    if (executionLoading.contains(runId) || conversationId == null) return;
    final conversation = conversationId!,
        scope = '$_prefix:snapshot:$conversationId';
    final api = _api, generation = _generation, request = Object();
    _executionRequests[runId] = request;
    bool current() =>
        !_disposed &&
        generation == _generation &&
        identical(_executionRequests[runId], request) &&
        identical(api, _api) &&
        conversationId == conversation;
    executionLoading.add(runId);
    executionErrors.remove(runId);
    executionEvents.putIfAbsent(runId, () => []);
    _notify();
    try {
      try {
        final saved = await conversationCache.readExecution(scope, runId);
        if (!current()) return;
        if (saved != null) {
          executionEvents[runId] = _mergeExecution(runId, saved.events);
          if (saved.complete) executionLoaded.add(runId);
          _notify();
        }
      } catch (failure) {
        if (!current()) return;
        _cacheFailure(failure);
        executionErrors[runId] = '暂时无法读取本地执行过程，可重试；已有内容仍保留。';
      }
      if (!current() || !online || api == null || !tracing) return;
      final trace = await api.request(
        'GET',
        Uri(
          path: '/v1/traces',
          queryParameters: {'sessionId': conversation, 'traceId': runId},
        ).toString(),
      );
      if (!current()) return;
      final events = _list(trace['events'])
          .where((e) => e['runId'] == runId && e['seq'] is int)
          .toList();
      executionEvents[runId] = _mergeExecution(runId, events);
      executionLoaded.add(runId);
      executionErrors.remove(runId);
      try {
        final summary = await conversationCache.saveExecution(
          scope,
          runId,
          executionEvents[runId]!,
          complete: true,
        );
        if (current()) executionSummaries[runId] = summary;
      } catch (failure) {
        if (current()) {
          _cacheFailure(failure);
          executionErrors[runId] = '本次执行过程暂未缓存，可重试；当前已接收内容仍保留。';
        }
      }
    } catch (_) {
      if (current()) executionErrors[runId] = '暂时无法同步完整执行过程，可重试；当前保留已接收内容。';
    } finally {
      if (identical(_executionRequests[runId], request)) {
        _executionRequests.remove(runId);
        executionLoading.remove(runId);
        if (current() ||
            (!_disposed &&
                conversationId == conversation &&
                generation == _generation)) {
          _notify();
        }
      }
    }
  }

  String get modelLabel => modelName(selectedModel);
  String modelName(String value) {
    final model = models.where((m) => m['value'] == value).firstOrNull;
    final resolved = model?['resolvedModel'] as String?;
    if (resolved != null && resolved.trim().isNotEmpty) return resolved;
    if (value == 'default') return '模型待确认';
    final name = model?['displayName'] as String?;
    return name != null && name.trim().isNotEmpty ? name : value;
  }

  String approvalMode = 'assist';
  int approvalRevision = 0;
  String? effectiveApprovalMode, approvalModeNote;
  String get draftSource => composer.source;
  set draftSource(String value) => composer.source = value;
  final _connectionReports = <Json>[];
  bool get dialogueActive => voiceConversation.dialogueActive;
  set dialogueActive(bool value) => voiceConversation.dialogueActive = value;
  String get dialoguePhase => voiceConversation.dialoguePhase;
  set dialoguePhase(String value) => voiceConversation.dialoguePhase = value;
  String get dialogueNote => voiceConversation.dialogueNote;
  set dialogueNote(String value) => voiceConversation.dialogueNote = value;
  Map<String, String> get dialogueAnswers => voiceConversation.dialogueAnswers;
  Map<String, String> spokenAnswersFor(Json interaction) =>
      voiceConversation.spokenAnswersFor(interaction);
  bool get voiceStarting => voiceConversation.voiceStarting;
  VoiceStartupStage? get voiceStartupStage => voiceConversation.startupStage;
  bool get canStartDialogue => voiceConversation.canStartDialogue;
  String? error;
  String? get workspaceId => catalog.workspaceId;
  set workspaceId(String? value) => catalog.workspaceId = value;
  String? get conversationId => conversationSync.conversationId;
  set conversationId(String? value) => conversationSync.conversationId = value;
  String get draft => composer.draft;
  set draft(String value) => composer.draft = value;
  List<Json> get conversations => catalog.conversations;
  set conversations(List<Json> value) => catalog.conversations = value;
  List<Json> get workspaces => catalog.workspaces;
  set workspaces(List<Json> value) => catalog.workspaces = value;
  List<Json> messages = [], narrations = [], reasoning = [], tools = [];
  List<Json> get runs => _conversationRuns.runs;
  List<Json> get interactions => _conversationRuns.interactions;
  Json? get activeRun => _conversationRuns.active;
  @visibleForTesting
  set runs(List<Json> value) =>
      _conversationRuns.restore(value.toList(), interactions.toList());
  Json backgroundTasks = {'count': 0, 'state': 'none'};
  Json? get pending => composer.pending;
  set pending(Json? value) => composer.pending = value;
  int get _generation => conversationSync.generation;
  bool get _foreground => connection.foreground;
  bool _disposed = false;
  Timer? _cacheTimer;
  String? _dirtySnapshot;
  String? get _snapshotScope =>
      conversationId == null ? null : '$_prefix:snapshot:$conversationId';
  String get _serverPrefix => identity?.fingerprint ?? 'unpaired';
  String get _prefix => selectedAgent == null || selectedAgent == 'claude'
      ? _serverPrefix
      : '$_serverPrefix:agent:$selectedAgent';
  String get _draftKey =>
      composerDraftKey(_prefix, conversationId, workspaceId);
  String get projectName =>
      workspaces.where((w) => w['id'] == workspaceId).firstOrNull?['name']
          as String? ??
      '选择项目';
  String get title =>
      conversations
              .where((c) => c['id'] == conversationId)
              .firstOrNull?['title']
          as String? ??
      '新对话';
  void _notify() {
    voiceConversation.assistantAvailable = assistantAvailable;
    voiceConversation.contextChanged();
    if (!_disposed) notifyListeners();
  }

  Future<void> startVoiceConversation() =>
      changingComputer ? Future.value() : _startVoiceConversation();
  Future<void> retryVoiceConversation() =>
      _startVoiceConversation(callId: voiceConversation.retryCallId);

  Future<void> _startVoiceConversation({String? callId}) =>
      voiceConversation.connectVoice(
        callId: callId,
        ensureConversation: () => composer.ensureConversation('语音讨论'),
        refreshConversation: (id) => select(id, afterSubmit: true),
        onUnavailable: (message) => error = message,
        diagnostics: diagnostics,
      );

  Future<void> endVoiceConversation([
    String note = '',
    bool preservePage = false,
  ]) => voiceConversation.endVoiceConversation(note, preservePage);

  Future<void> restore() async {
    if (changingComputer) return;
    changingComputer = true;
    try {
      final pairings = _pairings ??= await identities.read();
      autoRead = await _readLocal(
        'voice:autoRead',
        () async => await cache.read('voice:autoRead') == true,
        false,
      );
      for (final computer in pairings.computers) {
        final key = '${computer.fingerprint}:computerLabel';
        final label = await _readLocal(
          key,
          () async => await cache.read(key) as String?,
          null,
        );
        if (label != null) _computerLabels[computer.fingerprint] = label;
      }
      identity = pairings.active;
      await _restoreComputer();
    } catch (failure) {
      diagnostics.record(
        'local_restore_failed',
        source: failureSource(failure).name,
      );
      error = '无法读取本地连接信息，请稍后重试。已保存的配对信息没有被清除。';
      return;
    } finally {
      changingComputer = false;
      _notify();
    }
    if (identity != null) await reconnect();
    _pruneAttachments();
  }

  Future<void> _restoreComputer() async {
    final target = identity;
    if (target == null || _disposed) return;
    final agentKey = '$_serverPrefix:agent';
    selectedAgent = await _readLocal(
      agentKey,
      () async => await cache.read(agentKey) as String?,
      null,
    );
    if (!const [
      'claude',
      'codex',
      'opencode',
      'pi',
      'trae',
    ].contains(selectedAgent)) {
      selectedAgent = null;
    }
    computerAccountName = await _readLocal(
      '$_prefix:computerAccountName',
      () async =>
          computerText(await cache.read('$_prefix:computerAccountName')),
      null,
    );
    computerSystemName = await _readLocal(
      '$_prefix:computerSystemName',
      () async => computerText(await cache.read('$_prefix:computerSystemName')),
      null,
    );
    if (computerAccountName != null || computerSystemName != null) {
      _computerLabels[target.fingerprint] = computerLabel;
    }
    conversations = await _readLocal(
      '$_prefix:conversations',
      () async => _list(await cache.read('$_prefix:conversations')),
      <Json>[],
    );
    models = await _readLocal(
      '$_prefix:models',
      () async => _list(await cache.read('$_prefix:models')),
      <Json>[],
    );
    workspaces = await _readLocal(
      '$_prefix:workspaces',
      () async => _list(await cache.read('$_prefix:workspaces')),
      <Json>[],
    );
    workspaces = workspaces
        .where(
          (w) => (w['provider'] ?? 'claude') == (selectedAgent ?? 'claude'),
        )
        .toList();
    final view = await _readLocal(
      '$_prefix:lastView',
      () async => await cache.read('$_prefix:lastView') as Json?,
      null,
    );
    final savedWorkspace = view?['workspaceId'];
    workspaceId = workspaces.any((w) => w['id'] == savedWorkspace)
        ? savedWorkspace as String
        : workspaces.firstOrNull?['id'] as String?;
    if (_disposed) return;
    _api = apiFactory(target);
    final savedConversation = view?['conversationId'];
    if (view?['newConversation'] == true && workspaceId != null) {
      await _newConversation(workspaceId);
    } else if (conversations.isNotEmpty) {
      final id = conversations.any((c) => c['id'] == savedConversation)
          ? savedConversation as String
          : conversations.first['id'] as String;
      await _select(id);
    }
  }

  static List<Json> _list(dynamic value) => value is List
      ? value.map((e) => Map<String, dynamic>.from(e as Map)).toList()
      : [];
  Future<void> pair(String text) => _changeComputer((pairings) async {
    final payload = jsonDecode(text) as Json;
    if (payload['type'] != 'xon-pair' ||
        payload['protocolVersion'] != 1 ||
        payload['secret'] is! String) {
      throw const FormatException('请使用开发主机生成的 Xon 配对信息');
    }
    final target = ServerIdentity.fromJson(payload);
    await _saveComputerView();
    final existing = pairings.computers
        .where((computer) => computer.fingerprint == target.fingerprint)
        .firstOrNull;
    if (existing != null && target.relay != null) {
      final linking = ServerIdentity(
        target.url,
        target.fingerprint,
        token: existing.token,
        deviceId: existing.deviceId,
        relay: target.relay,
        transport: target.transport,
      );
      final linkingApi = apiFactory(linking);
      try {
        final relay = RelayIdentity.fromJson(
          await linkingApi.request('GET', '/v1/relay'),
        );
        final computer = linking.withTransport(linking.transport, relay: relay);
        await _activateComputer(
          ComputerPairings([
            for (final saved in pairings.computers)
              if (saved.fingerprint == computer.fingerprint)
                computer
              else
                saved,
          ], computer.fingerprint),
        );
      } finally {
        linkingApi.close();
      }
      return true;
    }
    final pairingApi = apiFactory(target);
    Json paired;
    try {
      paired = await pairingApi.request('POST', '/v1/pair', {
        'secret': payload['secret'],
        'name': 'Xon phone',
      });
    } finally {
      pairingApi.close();
    }
    if (target.usingRelay && paired['relay'] == null) {
      throw const FormatException('电脑未返回设备中继信息，请更新电脑端服务。');
    }
    final computer = ServerIdentity(
      target.url,
      target.fingerprint,
      token: paired['token'] as String,
      deviceId: paired['deviceId'] as String,
      relay: paired['relay'] == null
          ? null
          : RelayIdentity.fromJson(
              Map<String, dynamic>.from(paired['relay'] as Map),
            ),
      transport: target.transport,
    );
    await _activateComputer(
      ComputerPairings([
        for (final saved in pairings.computers)
          if (saved.fingerprint != computer.fingerprint) saved,
        computer,
      ], computer.fingerprint),
    );
    return true;
  });

  Future<void> selectTransport(String transport) => _changeComputer((
    pairings,
  ) async {
    final current = identity;
    if (current == null) throw ApiFailure('connection_required');
    if (current.transport == transport) return false;
    var relay = current.relay;
    if (transport == 'relay' && relay == null) {
      if (!online || _api == null) throw ApiFailure('relay_unavailable');
      relay = RelayIdentity.fromJson(await _api!.request('GET', '/v1/relay'));
    }
    final computer = current.withTransport(transport, relay: relay);
    await _saveComputerView();
    await _activateComputer(
      ComputerPairings([
        for (final saved in pairings.computers)
          if (saved.fingerprint == current.fingerprint) computer else saved,
      ], current.fingerprint),
    );
    return true;
  });

  Future<void> switchComputer(String fingerprint) => _changeComputer((
    pairings,
  ) async {
    if (identity?.fingerprint == fingerprint) return false;
    if (!pairings.computers.any(
      (computer) => computer.fingerprint == fingerprint,
    )) {
      throw ApiFailure('computer_not_saved');
    }
    await _saveComputerView();
    await _activateComputer(ComputerPairings(pairings.computers, fingerprint));
    return true;
  });

  Future<void> _changeComputer(
    Future<bool> Function(ComputerPairings pairings) change,
  ) async {
    if (changingComputer ||
        changingAgent ||
        changingModel ||
        changingApprovalMode ||
        sending ||
        pending != null ||
        (identity != null && localRecoveryBlocked)) {
      throw ApiFailure('computer_switch_busy');
    }
    changingComputer = true;
    _notify();
    final previousApi = _api;
    var reconnectNeeded = false;
    try {
      reconnectNeeded = await change(_pairings ??= await identities.read());
    } finally {
      changingComputer = false;
      _notify();
      if (!reconnectNeeded &&
          !identical(previousApi, _api) &&
          identity != null) {
        unawaited(reconnect());
      }
    }
    if (reconnectNeeded && identity != null) await reconnect();
  }

  Json get _computerView => {
    'workspaceId': workspaceId,
    'conversationId': conversationId,
    'newConversation': _stayInNewConversation,
  };

  Future<void> _saveComputerView() async {
    if (identity == null) return;
    if (localRecoveryBlocked ||
        pending != null ||
        await cache.hasPendingSends(_serverPrefix)) {
      throw ApiFailure('computer_switch_busy');
    }
    final key = _draftKey;
    final attachments = draftAttachments;
    final prefix = _prefix;
    final view = _computerView;
    composer.cancelDraft();
    await cache.write(key, draft);
    await cache.write('attachments:$key', attachments);
    await cache.write('$prefix:lastView', view);
  }

  Future<void> _activateComputer(ComputerPairings pairings) async {
    if (_disposed) throw ApiFailure('connection_changed');
    await AssistantStandby.stop();
    await identities.write(pairings);
    _pairings = pairings;
    if (_disposed) return;
    await _detachComputer();
    identity = pairings.active;
    await _restoreComputer();
  }

  Future<void> _detachComputer({bool removing = false}) async {
    _invalidateConnection();
    connection.reset();
    conversationSync.invalidate();
    final cancellation = conversationSync.cancel();
    // End the phone's audio using the previous computer's context.
    await Future.wait([endVoiceConversation(), voice.cancel()])
        .catchError((Object _) => <void>[]);
    _api?.close();
    _api = null;
    await cancellation;
    composer.cancelDraft();
    if (removing) {
      _discardCachedSnapshot();
    } else {
      await _flushCachedSnapshot().catchError(_cacheFailure);
    }
    _resetComputerState();
    identity = null;
  }

  Future<void> reconnect() async {
    if (connecting || changingComputer || !_foreground || _disposed) return;
    if (_api == null) {
      await restore();
      return;
    }
    _connectionLog('connect_cycle');
    _cacheNotice = null;
    _hostPath.reset();
    connection.resetCycle();
    await _connect();
  }

  Future<void> _connect({bool retry = false}) async {
    if (_api == null || changingComputer || !connection.canBegin) return;
    if (retry && connection.exhausted) {
      _stopRetrying();
      return;
    }
    final attempt = connection.begin(_api!, retry: retry);
    if (attempt == null) return;
    final api = _api!;
    bool current() => connection.current(attempt, _api);
    _eventsReady = false;
    _clearNetworkNotice();
    _connectionWatch = Stopwatch()..start();
    _connectionStage = 'cancel_previous';
    _connectionLog('attempt_start');
    error = null;
    _notify();
    try {
      // A failed socket from the previous network must not affect this attempt.
      conversationSync.invalidate();
      await conversationSync.cancel();
      if (!current()) return;
      await _flushCachedSnapshot().catchError(_cacheFailure);
      if (!current()) return;
      _connectionStage = 'host';
      final host = await api.request('GET', '/v1/host');
      final server = ServerInfo.fromJson(host);
      if (!current()) return;
      _p2pPolicy = host['p2p'];
      agentSelectionAvailable = server.agentSelection;
      agents = server.agents;
      agentWorkspacesAvailable = server.capabilities.agentWorkspaces;
      if (!agentSelectionAvailable) selectedAgent = 'claude';
      if (agentSelectionAvailable &&
          !agents.any(
            (a) => a['id'] == selectedAgent && a['available'] == true,
          )) {
        selectedAgent = null;
      }
      if (agentSelectionAvailable &&
          selectedAgent != null &&
          selectedAgent != 'claude' &&
          !agentWorkspacesAvailable) {
        throw ApiFailure('agent_workspaces_unavailable');
      }
      tracing = server.capabilities.tracing;
      conversationDeletion = server.capabilities.conversationDeletion;
      conversationTitles = server.capabilities.conversationTitles;
      titleSuggestions =
          server.capabilities.titleSuggestions &&
          agentCapability('titleSuggestions');
      computerAccountName = server.accountName;
      computerSystemName = server.systemName;
      final fingerprint = identity!.fingerprint;
      final label = computerAccountName == null && computerSystemName == null
          ? null
          : computerLabel;
      if (label == null) {
        _computerLabels.remove(fingerprint);
      } else {
        _computerLabels[fingerprint] = label;
      }
      await _saveLocal('$fingerprint:computerLabel', label);
      if (!current()) return;
      final computerPrefix = _prefix;
      await _saveLocal(
        '$computerPrefix:computerAccountName',
        computerAccountName,
      );
      if (!current()) return;
      await _saveLocal(
        '$computerPrefix:computerSystemName',
        computerSystemName,
      );
      if (!current()) return;
      permissionRules =
          server.capabilities.permissionRules &&
          agentCapability('permissionRules');
      approvalModesAvailable =
          server.capabilities.approvalModes && agentCapability('approvalModes');
      modelSelectionAvailable =
          server.capabilities.modelSelection &&
          agentCapability('modelSelection');
      attachmentsAvailable = server.capabilities.attachments;
      if (!approvalModesAvailable) approvalMode = 'ask';
      workspaceManagement =
          server.capabilities.workspaceManagement && !agentSelectionRequired;
      directoryCreation = server.capabilities.directoryCreation;
      workspaceDeletion = server.capabilities.workspaceDeletion;
      workspaceRenaming = server.capabilities.workspaceRenaming;
      voiceProvider = server.speechProvider;
      voiceConfigured = server.speechConfigured;
      voiceConversation.livekitAvailable =
          server.livekitAvailable && identity?.usingRelay != true;
      voiceConversation.narrationAvailable =
          server.xonNarrationAvailable && identity?.usingRelay != true;
      _assistantProviders = server.assistantProviders;
      if (agentSelectionRequired) {
        conversations = [];
        workspaces = [];
        models = [];
        workspaceId = null;
        await newConversation();
        if (!current()) return;
        connection.hostReachable();
        _connected();
        return;
      }
      _connectionStage = 'workspaces';
      final projects = await api.request('GET', catalog.workspaceRoute());
      if (!current()) return;
      _connectionStage = 'conversations';
      final chats = await api.request('GET', '/v1/conversations');
      if (!current()) return;
      final previousIds = conversations.map((c) => c['id'] as String).toSet();
      if (conversationId != null) previousIds.add(conversationId!);
      workspaces = WorkspaceRecord.list(projects['workspaces'])
          .where(
            (w) =>
                !_deletedWorkspaceIds.contains(w.id) &&
                (!agentWorkspacesAvailable ||
                    w.provider == (selectedAgent ?? 'claude')),
          )
          .map((w) => w.toJson())
          .toList();
      conversations = ConversationRecord.list(chats['conversations'])
          .where(
            (c) =>
                !_deletedWorkspaceIds.contains(c.workspaceId) &&
                (c.field<String>('provider') ?? 'claude') ==
                    (selectedAgent ?? 'claude'),
          )
          .map((c) => c.toJson())
          .toList();
      final existingIds = conversations.map((c) => c['id'] as String).toSet();
      for (final id in previousIds.difference(existingIds)) {
        try {
          await _removeConversationLocally(id);
        } on StorageFailure catch (failure) {
          _cacheFailure(failure);
        }
        if (!current()) return;
      }
      _connectionStage = 'local_cache';
      await _saveLocal('$_prefix:workspaces', workspaces);
      if (!current()) return;
      await _saveLocal('$_prefix:conversations', conversations);
      if (!current()) return;
      workspaceId ??= workspaces.firstOrNull?['id'] as String?;
      connection.hostReachable();
      _connectionStage = 'snapshot_or_events';
      if (conversationId != null) {
        final id = conversationId!;
        if (sending) {
          _subscribeConversation(api, id, _generation);
        } else if (localRecoveryBlocked) {
          await select(id);
        } else {
          await _syncSelectedConversation(id, _generation);
        }
      } else if (conversations.isNotEmpty && !_stayInNewConversation) {
        await select(conversations.first['id'] as String);
      } else {
        _connected();
      }
      if (!current()) return;
      if (online && modelSelectionAvailable) {
        // Resolve the composer label without delaying chat or failing its connection.
        unawaited(loadModels().catchError((Object _) => <Json>[]));
      }
      if (online && _connectionReports.isNotEmpty) {
        final reports = List<Json>.of(_connectionReports);
        _connectionReports.clear();
        for (final report in reports) {
          unawaited(
            api
                .request(
                  'POST',
                  '/v1/runs/${report['runId']}/speech-events',
                  report['body'] as Json,
                )
                .then<void>((_) {}, onError: (Object _) {}),
          );
        }
      }
    } catch (failure) {
      if (current()) _failed(failure);
    } finally {
      if (connection.finish(attempt)) _notify();
    }
  }

  void _invalidateConnection() {
    _networkDebounce?.cancel();
    _hostPath.reset();
    _p2pPolicy = null;
    assistantFeed.stop();
    _historyConnectionEpoch = Object();
    _eventsReady = false;
    _clearNetworkNotice();
    connection.invalidate();
  }

  void _connected() {
    _clearNetworkNotice();
    _connectionStage = 'ready';
    _connectionLog('connected');
    connection.ready();
    if (hasAssistant && _foreground) assistantFeed.connect(_api);
    final api = _api;
    if (_foreground && api is PinnedServerApi && api.identity.usingRelay) {
      unawaited(
        _hostPath.probe(api, _p2pPolicy, (candidate, commit) async {
          bool current() =>
              !_disposed &&
              _foreground &&
              !changingComputer &&
              !changingAgent &&
              identical(api, _api) &&
              online;
          if (!current()) return false;
          final switched = conversationId == null
              ? commit()
              : await conversationSync.handoff(
                  candidate,
                  commit: () => current() && commit(),
                  onEvent: _event,
                  onFailure: _failed,
                );
          if (switched && current() && _hostPath.path != HostPath.relay) {
            diagnostics.record(
              'direct_path_connected',
              stage: _hostPath.path.name,
            );
            assistantFeed.pathChanged();
            _notify();
          }
          return switched;
        }),
      );
    }
  }

  void _directTransportLost() {
    if (!_hostPath.drop() || _disposed || !_foreground || changingComputer) {
      return;
    }
    diagnostics.record('direct_path_fallback');
    assistantFeed.pathChanged();
    final api = _api, id = conversationId;
    if (api != null && id != null && _eventsReady && online && !connecting) {
      _eventsReady = false;
      _subscribeConversation(api, id, _generation);
      _notify();
    } else {
      connection.invalidate();
      unawaited(_connect());
    }
  }

  void _stopRetrying() {
    _connectionLog('retries_exhausted');
    connection.stop();
    conversationSync.invalidate();
    unawaited(conversationSync.cancel());
    _notify();
  }

  void _failed(Object failure) {
    if (failure is RoutedRequestFailure) {
      final api = _api, id = conversationId, generation = _generation;
      if (id != null && sending && pending != null) {
        scheduleMicrotask(() {
          if (!_disposed &&
              identical(api, _api) &&
              generation == _generation &&
              online &&
              !connecting &&
              !sending &&
              pending != null) {
            unawaited(_resyncSelectedConversation(id));
          }
        });
      }
      return;
    }
    if (_hostPath.path != HostPath.relay && isReachabilityFailure(failure)) {
      _directTransportLost();
      return;
    }
    if (failure is StorageFailure) {
      _cacheFailure(failure);
      return;
    }
    if (connectionFailed) return;
    _reachabilityFailure = isReachabilityFailure(failure);
    _connectionLog('connect_failed', failure: failure);
    final runId = voiceConversation.speechTrace?['runId'] ?? activeRun?['id'];
    if (dialogueActive &&
        tracing &&
        runId != null &&
        _connectionReports.length < 4) {
      _connectionReports.add({
        'runId': runId,
        'body': {
          'phase': 'failed',
          'purpose': 'status',
          'speechId': 'connection-${DateTime.now().microsecondsSinceEpoch}',
          'step': 1,
          'clientTime': DateTime.now().toUtc().toIso8601String(),
          'errorCode': failure is EventConnectionFailure
              ? failure.kind
              : failure is TimeoutException
              ? 'host_request_timeout'
              : 'host_connection_failed',
          if (failure is EventConnectionFailure && failure.closeCode != null)
            'connectionCode': failure.closeCode,
        },
      });
    }
    if (dialogueActive || voiceStarting) {
      unawaited(endVoiceConversation('连接异常，语音对话已暂停。', true));
    }
    if (failure is ApiFailure) {
      error = failure.toString();
      if (failure.code == 'conversation_not_found' && conversationId != null) {
        unawaited(
          _removeConversationLocally(conversationId!).catchError((Object _) {}),
        );
      }
      if (failure.code == 'unauthorized') {
        _eventsReady = false;
        connection.reject();
      }
      _notify();
      return;
    }
    _eventsReady = false;
    if (!connection.failure()) {
      _stopRetrying();
      return;
    }
    error = failure is TimeoutException
        ? '开发主机响应超时，将自动重试（${_retry + 1}/$_maxRetries）。'
        : '与开发主机的连接已中断，将自动重试（${_retry + 1}/$_maxRetries）。';
    _notify();
  }

  Future<void> select(
    String id, {
    bool afterSubmit = false,
    bool preserveDialogue = false,
  }) => changingComputer
      ? Future.value()
      : _select(
          id,
          afterSubmit: afterSubmit,
          preserveDialogue: preserveDialogue,
        );

  Future<void> _select(
    String id, {
    bool afterSubmit = false,
    bool preserveDialogue = false,
  }) async {
    if ((sending && !afterSubmit) || id == deletingConversationId) return;
    final target = identity, switching = changingComputer;
    if (!afterSubmit && !preserveDialogue) {
      if (dialogueActive || voiceStarting || voiceConversation.pageVisible) {
        await endVoiceConversation('会话已重新加载，语音对话已停止。');
      } else {
        await voice.cancel();
      }
    }
    if (_disposed ||
        !identical(target, identity) ||
        switching != changingComputer) {
      return;
    }
    final generation = conversationSync.invalidate();
    _localRecoveryGeneration = generation;
    _executionRequests.clear();
    executionLoading.clear();
    _eventsReady = false;
    await conversationSync.cancel();
    if (!conversationSync.current(generation)) return;
    final flushing = _flushCachedSnapshot().catchError(_cacheFailure);
    final changed = conversationId != id;
    if (changed) {
      pending = null;
      draft = '';
      draftAttachments = [];
      executionEvents = {};
      executionSummaries = {};
      _executionRequests.clear();
      executionLoaded.clear();
      executionLoading.clear();
      executionErrors.clear();
      selectedModel =
          conversations.where((c) => c['id'] == id).firstOrNull?['model']
              as String? ??
          'default';
      approvalMode = approvalModesAvailable ? 'assist' : 'ask';
      approvalRevision = 0;
      effectiveApprovalMode = null;
      approvalModeNote = null;
    }
    conversationId = id;
    _stayInNewConversation = false;
    final scope = '$_prefix:snapshot:$id';
    await flushing;
    if (!conversationSync.current(generation)) return;
    final local = await _readLocal(scope, () async {
      final saved = await conversationCache.read(scope);
      if (saved.snapshot != null) {
        ConversationSnapshot.fromJson(saved.snapshot!);
      }
      return saved;
    }, CachedConversation(null, {}));
    final cached = local.snapshot;
    if (generation != _generation) return;
    final restored =
        cached != null &&
        !(online && (afterSubmit || preserveDialogue)) &&
        _applySnapshot(ConversationSnapshot.fromJson(cached));
    if (changed && !restored) {
      messages = [];
      narrations = [];
      _conversationRuns.clear();
      backgroundTasks = {'count': 0, 'state': 'none'};
      tools = [];
      reasoning = [];
      executionEvents = {};
      executionSummaries = {};
      _executionRequests.clear();
      executionLoaded.clear();
      executionLoading.clear();
      executionErrors.clear();
    }
    executionSummaries = local.summaries;
    final pendingKey = '$_prefix:pending:$id', draftKey = _draftKey;
    final savedPending = await _readLocal(
      pendingKey,
      () async => (await cache.read(pendingKey)) as Json?,
      pending,
      protectsSend: true,
    );
    if (!conversationSync.current(generation)) return;
    final savedDraft = await _readLocal(
      draftKey,
      () async => await cache.read(draftKey) as String? ?? '',
      draft,
      protectsSend: true,
    );
    if (!conversationSync.current(generation)) return;
    final savedAttachments = await _readLocal(
      'attachments:$draftKey',
      () async => _list(await cache.read('attachments:$draftKey')),
      draftAttachments,
      protectsSend: true,
    );
    if (!conversationSync.current(generation)) return;
    pending = savedPending;
    draft = savedDraft;
    draftAttachments = savedAttachments;
    _localRecoveryGeneration = null;
    draftSource = 'unknown';
    if (identity != null) await _saveLocal('$_prefix:lastView', _computerView);
    if (!conversationSync.current(generation)) return;
    _notify();
    await _syncSelectedConversation(id, generation);
  }

  void _subscribeConversation(ServerApi api, String id, int generation) {
    conversationSync.subscribe(
      api,
      id,
      generation,
      onEvent: _event,
      onFailure: _failed,
      foreground: () => _foreground,
    );
  }

  Future<void> _resyncSelectedConversation(String id) async {
    if (_disposed || !_foreground || changingComputer || conversationId != id) {
      return;
    }
    final generation = conversationSync.invalidate();
    _eventsReady = false;
    await conversationSync.cancel();
    await _syncSelectedConversation(id, generation);
  }

  Future<void> _syncSelectedConversation(String id, int generation) async {
    final api = _api;
    if (!online || api == null || !conversationSync.current(generation)) return;
    final scope = '$_prefix:snapshot:$id';
    try {
      final snapshot = await api.request(
        'GET',
        '/v1/conversations/$id/snapshot',
      );
      if (generation != _generation) return;
      final decoded = ConversationSnapshot.fromJson(snapshot);
      if (!_applySnapshot(decoded)) {
        throw EventConnectionFailure('stale_snapshot');
      }
      final serverTime = decoded.serverTime;
      if (serverTime != null) {
        _serverOffset = serverTime.difference(DateTime.now().toUtc());
      }
      await _cacheSnapshot(scope, snapshot);
      if (!conversationSync.current(generation)) return;
      if (!sending &&
          pending != null &&
          decoded.runs.any(
            (run) => run.requestId == pending!['clientRequestId'],
          )) {
        final oldDraftKey = pending!['draftKey'] as String?;
        final pendingKey = '$_prefix:pending:$id', draftKey = _draftKey;
        final hadAttachments =
            draftAttachments.isNotEmpty ||
            _list(pending?['attachments']).isNotEmpty;
        pending = null;
        draft = '';
        draftAttachments = [];
        await _saveLocal(pendingKey, null);
        await _saveLocal('attachments:$draftKey', null);
        await _saveLocal(draftKey, '');
        if (oldDraftKey != null && oldDraftKey != draftKey) {
          await _saveLocal(oldDraftKey, '');
          await _saveLocal('attachments:$oldDraftKey', null);
        }
        if (hadAttachments) _pruneAttachments();
      }
      if (!conversationSync.current(generation)) return;
      _subscribeConversation(api, id, generation);
      for (final run in executionEvents.keys.toList()) {
        unawaited(loadExecution(run));
      }
      _notify();
    } catch (failure) {
      if (generation == _generation) _failed(failure);
    }
  }

  void _mergeProviderSession(Json value) => catalog.mergeProviderSession(value);

  Object _historyConnectionEpoch = Object();
  bool _applySnapshot(ConversationSnapshot decoded) {
    if (!conversationSync.acceptSnapshot(
      '$_prefix:snapshot:$conversationId',
      decoded,
    )) {
      return false;
    }
    final snapshot = decoded.toJson();
    final conversation = snapshot['conversation'];
    if (conversation is Map) {
      _mergeConversationTitle(Map<String, dynamic>.from(conversation));
      _mergeProviderSession(Map<String, dynamic>.from(conversation));
    }
    selectedModel =
        (snapshot['conversation'] as Map?)?['model'] as String? ?? 'default';
    final approval = snapshot['approval'];
    if ((approvalModesAvailable || !online) &&
        approval is Map &&
        approvalModes.contains(approval['mode'])) {
      approvalMode = approval['mode'] as String;
      approvalRevision = approval['revision'] as int? ?? 0;
      effectiveApprovalMode = approval['effectiveMode'] as String?;
      _approvalNote();
    }
    backgroundTasks = snapshot['background'] is Map
        ? Map<String, dynamic>.from(snapshot['background'] as Map)
        : {'count': 0, 'state': 'none'};
    messages = decoded.messages;
    narrations = decoded.narrations;
    reasoning = decoded.reasoning;
    tools = decoded.toolEvents;
    final previousRun = runs.lastOrNull;
    _conversationRuns.restore(
      decoded.runs.map((run) => run.toJson()),
      decoded.interactions,
    );
    if (runs.isNotEmpty &&
        (runs.last['status'] == 'failed' ||
            runs.last['status'] == 'interrupted')) {
      error =
          '上一次任务${runs.last['status'] == 'failed' ? '失败' : '中断'}，可以检查已有结果后继续对话。';
      if (dialogueActive &&
          (previousRun?['id'] != runs.last['id'] ||
              previousRun?['status'] != runs.last['status'])) {
        voiceConversation.taskFailure = {
          'runId': runs.last['id'],
          'text': '电脑任务未正常完成，屏幕上的文字可能不完整。请查看提示后重试。',
        };
        unawaited(voice.cancel());
      }
    }
    workspaceId = decoded.conversation.workspaceId!;
    return true;
  }

  void _event(Json event) {
    final type = event['type'];
    if (type == 'conversation.title_notice') {
      final conversation = event['conversation'];
      if (conversation is Map &&
          _mergeConversationTitle(Map<String, dynamic>.from(conversation))) {
        _notify();
      }
      return;
    }
    switch (conversationSync.accept(event)) {
      case SyncEventAction.subscribed:
        connection.hostReachable();
        _connected();
        _notify();
        return;
      case SyncEventAction.resync:
        final id = conversationId;
        if (id != null) unawaited(_resyncSelectedConversation(id));
        return;
      case SyncEventAction.ignore:
        return;
      case SyncEventAction.apply:
        break;
    }
    final process = executionEvents[event['runId']];
    if (process != null) {
      process.add(Map<String, dynamic>.from(event));
      conversationCache.append(
        '$_prefix:snapshot:$conversationId',
        event['runId'] as String,
        event,
      );
    }
    final payload = event['payload'] as Json;
    _conversationRuns.apply(event);
    if (type == 'session.background') {
      backgroundTasks = Map<String, dynamic>.from(payload);
    } else if (type == 'session.bound') {
      _mergeProviderSession({
        'id': conversationId,
        'providerSessionId': payload['sessionId'],
      });
    } else if (type == 'conversation.title_changed') {
      _mergeConversationTitle({'id': conversationId, ...payload});
    } else if (type == 'approval.mode' &&
        (payload['deviceId'] == null ||
            payload['deviceId'] == identity?.deviceId)) {
      effectiveApprovalMode = payload['mode'] as String?;
      _approvalNote();
    } else if (type == 'approval.mode_changed' &&
        payload['deviceId'] == identity?.deviceId) {
      approvalMode = payload['mode'] as String;
      approvalRevision = payload['revision'] as int;
      _approvalNote();
    } else if (type == 'reasoning.delta' || type == 'reasoning.completed') {
      final id =
          '${event['runId']}:${payload['messageId']}:${payload['blockIndex']}';
      var block = reasoning.where((b) => b['id'] == id).firstOrNull;
      if (block == null) {
        block = {
          'id': id,
          'runId': event['runId'],
          'messageId': payload['messageId'],
          'blockIndex': payload['blockIndex'],
          'text': '',
        };
        reasoning.add(block);
      }
      block['text'] = type == 'reasoning.completed'
          ? payload['text']
          : '${block['text']}${payload['text']}';
      block['complete'] = type == 'reasoning.completed' ? 1 : 0;
    } else if (type is String && type.startsWith('narration.')) {
      final id = payload['narrationId'];
      var narration = narrations.where((n) => n['id'] == id).firstOrNull;
      if (narration == null) {
        narration = {'id': id, 'runId': event['runId'], 'text': ''};
        narrations.add(narration);
      }
      if (type == 'narration.delta') {
        narration['text'] = '${narration['text']}${payload['text'] ?? ''}';
      }
      narration['status'] = type == 'narration.delta'
          ? 'streaming'
          : type.substring(10);
      narration['sourceStartSeq'] = payload['sourceStartSeq'];
      narration['sourceEndSeq'] = payload['sourceEndSeq'];
      if (type == 'narration.failed' &&
          dialogueActive &&
          voiceConversation.livekit.managedRuns.contains(event['runId'])) {
        unawaited(endVoiceConversation('Xon 讲解暂时不可用，请查看执行原文。', true));
      }
    } else if (type == 'message.delta' || type == 'message.completed') {
      final id = '${event['runId']}:${payload['messageId']}';
      var message = messages.where((m) => m['id'] == id).firstOrNull;
      if (message == null) {
        message = {
          'id': id,
          'role': 'assistant',
          'text': '',
          'runId': event['runId'],
        };
        messages.add(message);
      }
      message['text'] = type == 'message.completed'
          ? payload['text']
          : '${message['text']}${payload['text']}';
      message['complete'] = type == 'message.completed' ? 1 : 0;
      if (type == 'message.completed') {
        final run = _conversationRuns.forId(event['runId']);
        if (run?['voiceSessionId'] == null) {
          _read(message['text'] as String, event['runId'] as String?);
        }
      }
    } else if (type == 'question.requested') {
      final interaction = payload['interaction'] as Json;
      final questions = (interaction['input'] as Json)['questions'] as List;
      _read(
        questions.map((q) => q['question'] as String).join('。'),
        event['runId'] as String?,
      );
    } else if (type == 'interaction.resolved') {
      _approvalNote();
    } else if (type == 'tool.started' || type == 'tool.completed') {
      tools.add(event);
    } else if (type is String &&
        type.startsWith('run.') &&
        terminalStatuses.contains(type.substring(4))) {
      if (type != 'run.completed' && dialogueActive) {
        voiceConversation.taskFailure = {
          'runId': event['runId'],
          'text': type == 'run.failed'
              ? '电脑任务未正常完成，屏幕上的文字可能不完整。请查看提示后重试。'
              : '电脑任务已停止，屏幕上的文字可能不完整。',
        };
        unawaited(dialogueSpeech.cancel());
      }
      if (type == 'run.failed' || type == 'run.interrupted') {
        error = '任务${type == 'run.failed' ? '失败' : '中断'}，当前文字可能不完整，可以检查后继续对话。';
      }
    } else if (type == 'run.queued') {
      effectiveApprovalMode = null;
      approvalModeNote = null;
      if (payload['voiceSessionId'] != null && dialogueActive) {
        voiceConversation.livekit.expectNarration(event['runId'] as String);
      }
    }
    _cacheCurrent();
    _notify();
  }

  void _cacheCurrent() {
    final scope = _snapshotScope;
    if (scope == null) return;
    _dirtySnapshot = scope;
    _cacheTimer ??= Timer(
      const Duration(milliseconds: 200),
      () => unawaited(_flushCachedSnapshot().catchError(_cacheFailure)),
    );
  }

  Json _currentSnapshot(String scope) {
    final historyRevision = conversationSync.historyRevision(scope);
    return {
      'conversation': {
        ...?conversations.where((c) => c['id'] == conversationId).firstOrNull,
        'id': conversationId,
        'workspaceId': workspaceId,
        'model': selectedModel,
      },
      'approval': {
        'mode': approvalMode,
        'revision': approvalRevision,
        'effectiveMode': effectiveApprovalMode,
      },
      'background': Map<String, dynamic>.from(backgroundTasks),
      'seq': conversationSync.seq,
      if (historyRevision > 0)
        'history': {'origin': 'native_history', 'revision': historyRevision},
      'messages': messages.map((m) => Map<String, dynamic>.from(m)).toList(),
      'narrations': narrations
          .map((n) => Map<String, dynamic>.from(n))
          .toList(),
      'reasoning': reasoning.map((b) => Map<String, dynamic>.from(b)).toList(),
      'runs': runs.map((r) => Map<String, dynamic>.from(r)).toList(),
      'interactions': interactions.toList(),
      'toolEvents': tools.toList(),
    };
  }

  Future<void> _flushCachedSnapshot() async {
    final scope = _dirtySnapshot;
    _discardCachedSnapshot();
    if (scope != null && scope == _snapshotScope) {
      return conversationCache.writeSnapshot(scope, _currentSnapshot(scope));
    }
    return conversationCache.flush();
  }

  void _discardCachedSnapshot() {
    _cacheTimer?.cancel();
    _cacheTimer = null;
    _dirtySnapshot = null;
  }

  bool _mergeConversationTitle(Json value) => catalog.mergeTitle(value);
  Future<void> _cacheSnapshot(String scope, Json snapshot) {
    if (_dirtySnapshot == scope) _discardCachedSnapshot();
    return conversationCache
        .writeSnapshot(scope, snapshot)
        .catchError(_cacheFailure);
  }

  Future<void> _refreshAfterHistorySync() async {
    final api = _api,
        target = identity,
        provider = selectedAgent,
        epoch = _historyConnectionEpoch,
        id = conversationId;
    if (!online || api == null) return;
    await catalog.refreshHistoryConversations();
    bool current() =>
        !_disposed &&
        identical(api, _api) &&
        identical(target, identity) &&
        selectedAgent == provider &&
        identical(epoch, _historyConnectionEpoch);
    if (!current()) return;
    bool idle() => activeRun == null && !sending && pending == null;
    if (id != null && id == conversationId && idle()) {
      final generation = _generation;
      final scope = '$_prefix:snapshot:$id';
      for (var attempt = 0; attempt < 2; attempt++) {
        final snapshot = await api.request(
          'GET',
          '/v1/conversations/$id/snapshot',
        );
        if (!current() ||
            generation != _generation ||
            id != conversationId ||
            !idle()) {
          break;
        }
        final decoded = ConversationSnapshot.fromJson(snapshot);
        if (_applySnapshot(decoded)) {
          await _cacheSnapshot(scope, snapshot);
          break;
        }
        // A new import and newer live messages may arrive in either order.
        // Re-read once to pick up both without rewinding the live cursor.
        if (decoded.historyRevision <=
            conversationSync.historyRevision(scope)) {
          break;
        }
      }
    }
    _notify();
  }

  Future<void> refreshConversationTitles() =>
      catalog.refreshConversationTitles();
  Future<String> suggestConversationTitle(
    String id,
    String requestId,
    int revision,
    String model,
  ) => catalog.suggestConversationTitle(id, requestId, revision, model);
  Future<void> renameConversation(String id, String title, int revision) =>
      catalog.renameConversation(id, title, revision);
  Future<void> deleteConversation(String id) => catalog.deleteConversation(id);

  Future<void> _removeConversationLocally(String id) async {
    final prefix = _prefix;
    final remaining = conversations.where((c) => c['id'] != id).toList();
    final scope = '$prefix:snapshot:$id';
    if (_dirtySnapshot == scope) _discardCachedSnapshot();
    composer.cancelDraftForKey('$prefix:draft:$id');
    await conversationCache.remove(
      scope,
      related: {
        '$prefix:conversations': remaining,
        '$prefix:pending:$id': null,
        '$prefix:draft:$id': null,
        'attachments:$prefix:draft:$id': null,
      },
    );
    if (_prefix != prefix || _disposed) return;
    conversations = conversations.where((c) => c['id'] != id).toList();
    if (conversationId == id) {
      conversationSync.invalidate();
      unawaited(conversationSync.cancel());
      if (_dirtySnapshot == scope) _discardCachedSnapshot();
      conversationId = null;
      selectedModel = 'default';
      messages = [];
      narrations = [];
      _conversationRuns.clear();
      backgroundTasks = {'count': 0, 'state': 'none'};
      reasoning = [];
      executionEvents = {};
      executionSummaries = {};
      _executionRequests.clear();
      executionLoaded.clear();
      executionLoading.clear();
      executionErrors.clear();
      tools = [];
      pending = null;
      draft = '';
      draftAttachments = [];
      draftSource = 'text';
      approvalMode = approvalModesAvailable ? 'assist' : 'ask';
      approvalRevision = 0;
      effectiveApprovalMode = approvalModeNote = null;
      error = null;
      unawaited(endVoiceConversation());
    }
    _pruneAttachments();
    _notify();
  }

  Future<void> newConversation([String? workspace]) =>
      changingComputer ? Future.value() : _newConversation(workspace);

  Future<void> _newConversation([String? workspace]) async {
    if (sending || changingModel) return;
    final target = identity, switching = changingComputer;
    await endVoiceConversation();
    if (_disposed ||
        !identical(target, identity) ||
        switching != changingComputer) {
      return;
    }
    final generation = conversationSync.invalidate();
    await conversationSync.cancel();
    if (!conversationSync.current(generation)) return;
    unawaited(_flushCachedSnapshot().catchError(_cacheFailure));
    workspaceId = workspace ?? workspaceId;
    conversationId = null;
    _stayInNewConversation = true;
    selectedModel = 'default';
    messages = [];
    narrations = [];
    _conversationRuns.clear();
    backgroundTasks = {'count': 0, 'state': 'none'};
    tools = [];
    reasoning = [];
    executionEvents = {};
    executionSummaries = {};
    _executionRequests.clear();
    executionLoaded.clear();
    executionLoading.clear();
    executionErrors.clear();
    pending = null;
    approvalMode = identity == null || approvalModesAvailable
        ? 'assist'
        : 'ask';
    approvalRevision = 0;
    effectiveApprovalMode = null;
    approvalModeNote = null;
    final key = _draftKey;
    _localRecoveryGeneration = generation;
    final savedDraft = await _readLocal(
      key,
      () async => await cache.read(key) as String? ?? '',
      '',
      protectsSend: true,
    );
    if (!conversationSync.current(generation)) return;
    final savedAttachments = await _readLocal(
      'attachments:$key',
      () async => _list(await cache.read('attachments:$key')),
      <Json>[],
      protectsSend: true,
    );
    if (!conversationSync.current(generation)) return;
    draft = savedDraft;
    draftAttachments = savedAttachments;
    _localRecoveryGeneration = null;
    draftSource = 'unknown';
    error = null;
    if (identity != null) await _saveLocal('$_prefix:lastView', _computerView);
    if (!conversationSync.current(generation)) return;
    _notify();
  }

  Future<Json> browseDirectories([String? path]) =>
      catalog.browseDirectories(path);
  Future<Json> createDirectory(String parent, String name) {
    if (!directoryCreation) throw ApiFailure('directory_creation_unavailable');
    return catalog.createDirectory(parent, name);
  }

  Future<List<Json>> loadModels() async {
    if (!online || _api == null) throw ApiFailure('connection_required');
    if (!modelSelectionAvailable) throw ApiFailure('models_unavailable');
    final api = _api!;
    final prefix = _prefix;
    final result = await api.request(
      'GET',
      selectedAgent == null || selectedAgent == 'claude'
          ? '/v1/models'
          : '/v1/models?provider=$selectedAgent',
    );
    if (_disposed || !identical(api, _api) || prefix != _prefix) {
      throw ApiFailure('connection_changed');
    }
    models = _list(result['models']);
    await _saveLocal('$prefix:models', models);
    _notify();
    return models;
  }

  Future<void> setModel(String model) async {
    if (!online || _api == null || !modelSelectionAvailable) {
      throw ApiFailure('connection_required');
    }
    if (sending || changingModel || changingComputer || pending != null) {
      throw ApiFailure('message_sending');
    }
    if (model != 'default' && !models.any((m) => m['value'] == model)) {
      throw ApiFailure('models_unavailable');
    }
    final api = _api!, conversation = conversationId;
    changingModel = true;
    _notify();
    try {
      if (conversation != null) {
        await api.request('PUT', '/v1/conversations/$conversation/model', {
          'model': model,
        });
      }
      if (_disposed ||
          !identical(api, _api) ||
          conversationId != conversation) {
        return;
      }
      selectedModel = model;
      final item = conversations
          .where((c) => c['id'] == conversation)
          .firstOrNull;
      if (item != null) item['model'] = model;
      await _saveLocal('$_prefix:conversations', conversations);
      if (conversation != null) _cacheCurrent();
    } finally {
      changingModel = false;
      _notify();
    }
  }

  Future<void> registerWorkspace(Json input) {
    if (agentSelectionRequired) throw ApiFailure('agent_selection_required');
    return catalog.registerWorkspace(input);
  }

  Future<void> renameWorkspace(String id, String name, String previousName) =>
      catalog.renameWorkspace(id, name, previousName);
  Future<void> deleteWorkspace(String id) => catalog.deleteWorkspace(id);
  Future<void> refreshWorkspaces() async {
    if (agentSelectionRequired) return;
    await catalog.refreshWorkspaces();
  }

  void setDraft(String text, {String source = 'text'}) {
    if (changingComputer) return;
    if (source == 'text') {
      if (voiceConversation.queuedVoice) voiceConversation.hidePresentation();
      voiceConversation.userEditedDraft();
    }
    composer.setDraft(text, source: source);
  }

  Future<void> addAttachment(Json value) async {
    if (changingComputer) throw ApiFailure('computer_switch_busy');
    await composer.addAttachment(value);
  }

  Future<void> chooseAttachment(String source, bool Function() visible) async {
    final target = identity, id = conversationId, workspace = workspaceId;
    final prefix = _prefix;
    await _attachmentFiles.choose(source, (attachment) async {
      if (_disposed ||
          !visible() ||
          !identical(target, identity) ||
          id != conversationId ||
          workspace != workspaceId ||
          prefix != _prefix) {
        return;
      }
      await addAttachment(attachment);
    }, _liveAttachmentPaths);
  }

  Set<String> _liveAttachmentPaths() => {
    for (final value in [
      ...draftAttachments,
      ..._list(pending?['attachments']),
    ])
      if (value['path'] case final String path) path,
  };

  void _pruneAttachments() =>
      unawaited(_attachmentFiles.prune(_liveAttachmentPaths));

  Future<void> removeAttachment(String id) async {
    if (!changingComputer) await composer.removeAttachment(id);
  }

  void setAutoRead(bool value) => voiceConversation.setAutoRead(value);
  void _read(String text, [String? runId]) =>
      voiceConversation.readAutomatically(text, runId);
  Future<void> readMessage(Json message) =>
      voiceConversation.readMessage(message);
  Future<bool> send() => composer.send();
  Future<void> retryPending() => composer.retryPending();

  Future<void> stop() async {
    final api = _api, id = conversationId, run = activeRun?['id'];
    if (api == null || id == null || run == null || changingComputer) return;
    await endVoiceConversation();
    if (!identical(api, _api) || id != conversationId || changingComputer) {
      return;
    }
    try {
      await api.request('POST', '/v1/runs/$run/cancel');
      if (identical(api, _api) && id == conversationId) await select(id);
    } catch (failure) {
      if (identical(api, _api)) _failed(failure);
    }
  }

  Future<void> respond(
    Json interaction,
    bool allow, [
    Map<String, String>? answers,
  ]) async {
    final api = _api;
    if (dialogueActive &&
        voiceConversation.answering(interaction['id'] as String)) {
      // The manual answer wins over a pending automatic question recording.
      await endVoiceConversation('已改为手动回答，点击语音对话可继续。');
    }
    if (identical(api, _api)) await _respond(interaction, allow, answers);
  }

  Future<bool> _respond(
    Json interaction,
    bool allow, [
    Map<String, String>? answers,
    String? remember,
  ]) async {
    final api = _api, id = conversationId;
    if (api == null || changingComputer) return false;
    try {
      await api.request(
        'POST',
        '/v1/interactions/${interaction['id']}/response',
        {
          'digest': interaction['digest'],
          'allow': allow,
          'answers': ?answers,
          'remember': ?remember,
        },
      );
      if (!identical(api, _api)) return false;
      if (id != null && conversationId == id) {
        await select(id, preserveDialogue: true);
      }
      return true;
    } catch (failure) {
      if (!identical(api, _api)) return false;
      error = failure is ApiFailure ? failure.toString() : '回答未确认，请恢复连接后重试。';
      _notify();
      return false;
    }
  }

  Future<void> foreground(bool value) async {
    if (value == _foreground && online) return;
    connection.setForeground(value);
    _connectionLog('foreground');
    if (value) {
      if (!connectionFailed) {
        await _connect(retry: _recovering);
      }
    } else {
      final target = identity;
      _invalidateConnection();
      conversationSync.invalidate();
      final cancellation = conversationSync.cancel();
      connection.goOffline();
      final flushing = _flushCachedSnapshot().catchError(_cacheFailure);
      await endVoiceConversation('App 已进入后台，语音对话已停止。');
      await cancellation;
      await flushing;
      if (_disposed || !identical(target, identity) || changingComputer) return;
      await _saveLocal(_draftKey, draft);
      _notify();
    }
  }

  Future<void> rememberApproval(Json interaction, String optionId) async {
    await _respond(interaction, true, null, optionId);
  }

  void _approvalNote() {
    approvalModeNote =
        effectiveApprovalMode != null && effectiveApprovalMode != approvalMode
        ? '本轮实际模式：${approvalModeLabel(effectiveApprovalMode!)}。电脑未采用所选模式。'
        : null;
  }

  Future<void> setApprovalMode(String mode) async {
    if (!approvalModes.contains(mode) ||
        changingApprovalMode ||
        changingComputer ||
        sending ||
        pending != null) {
      return;
    }
    if (conversationId == null) {
      if (identity != null && !approvalModesAvailable) {
        error = '请连接支持权限模式的电脑端后切换。';
        _notify();
        return;
      }
      approvalMode = mode;
      effectiveApprovalMode = null;
      approvalModeNote = null;
      _notify();
      return;
    }
    if (!online || !approvalModesAvailable || _api == null) {
      error = '请连接支持权限模式的电脑端后切换。';
      _notify();
      return;
    }
    final id = conversationId!, api = _api!;
    final previousRevision = approvalRevision;
    changingApprovalMode = true;
    error = null;
    _notify();
    try {
      Json value;
      try {
        value = await api.request(
          'PUT',
          '/v1/conversations/$id/approval-mode',
          {'mode': mode, 'revision': approvalRevision},
        );
      } on ApiFailure catch (failure) {
        if (failure.code != 'approval_mode_changed') {
          rethrow;
        }
        final latest = await api.request(
          'GET',
          '/v1/conversations/$id/approval-mode',
        );
        if (latest['mode'] == mode) {
          value = latest;
        } else {
          value = await api.request(
            'PUT',
            '/v1/conversations/$id/approval-mode',
            {'mode': mode, 'revision': latest['revision']},
          );
        }
      }
      if (_disposed || conversationId != id || !identical(api, _api)) {
        return;
      }
      approvalMode = value['mode'] as String;
      approvalRevision = value['revision'] as int;
      if (activeRun == null) {
        effectiveApprovalMode = null;
      } else if (value['live'] == true) {
        effectiveApprovalMode =
            value['effectiveMode'] as String? ?? approvalMode;
      }
      _approvalNote();
      if (interactions.any((i) => i['kind'] == 'approval') &&
          approvalModeNote == null) {
        approvalModeNote = '新模式已生效，已弹出的审批仍需确认。';
      }
      _cacheCurrent();
    } catch (failure) {
      if (!_disposed && conversationId == id && identical(api, _api)) {
        error = failure is ApiFailure
            ? failure.toString()
            : '权限模式尚未确认，请重新连接后核对。';
        try {
          final latest = await api.request(
            'GET',
            '/v1/conversations/$id/approval-mode',
          );
          if (!_disposed && conversationId == id && identical(api, _api)) {
            approvalMode = latest['mode'] as String;
            approvalRevision = latest['revision'] as int;
            if (approvalMode == mode &&
                failure is! ApiFailure &&
                approvalRevision > previousRevision) {
              error = null;
            }
            _approvalNote();
          }
        } catch (_) {}
      }
    } finally {
      changingApprovalMode = false;
      _notify();
    }
  }

  Future<List<Json>> conversationPermissions() async {
    if (!online || !permissionRules || conversationId == null || _api == null) {
      return [];
    }
    return _list(
      (await _api!.request(
        'GET',
        '/v1/conversations/$conversationId/permissions',
      ))['permissions'],
    );
  }

  Future<void> clearConversationPermissions(String id) async {
    if (!online || !permissionRules || _api == null) {
      throw ApiFailure('connection_required');
    }
    await _api!.request('DELETE', '/v1/conversations/$id/permissions');
  }

  Future<void> removeComputer(String fingerprint) => _changeComputer((
    pairings,
  ) async {
    final remaining = pairings.computers
        .where((computer) => computer.fingerprint != fingerprint)
        .toList();
    if (remaining.length == pairings.computers.length) {
      throw ApiFailure('computer_not_saved');
    }
    if (await cache.hasPendingSends(fingerprint)) {
      throw ApiFailure('computer_switch_busy');
    }
    final removingActive = identity?.fingerprint == fingerprint;
    final next = ComputerPairings(
      remaining,
      removingActive
          ? remaining.firstOrNull?.fingerprint
          : pairings.activeFingerprint,
    );
    if (removingActive) {
      await AssistantStandby.stop();
      await _detachComputer(removing: true);
    }
    try {
      // Keep the saved pairing available for a retry if cache clearing fails.
      await conversationCache.clear(computer: fingerprint);
      _pruneAttachments();
      await identities.write(next);
      _pairings = next;
      _computerLabels.remove(fingerprint);
    } finally {
      if (removingActive && !_disposed) {
        identity = _pairings?.active;
        await _restoreComputer();
      }
    }
    return removingActive;
  });

  void _resetComputerState() {
    conversationSync.clearHistoryRevisions();
    selectedAgent = null;
    agents = [];
    agentSelectionAvailable = false;
    agentWorkspacesAvailable = false;
    _assistantProviders = {};
    _serverOffset = Duration.zero;
    voiceProvider = 'volcengine';
    voiceConfigured = false;
    tracing = false;
    permissionRules = false;
    approvalModesAvailable = false;
    modelSelectionAvailable = false;
    attachmentsAvailable = false;
    draftAttachments = [];
    _stayInNewConversation = false;
    selectedModel = 'default';
    models = [];
    approvalMode = 'assist';
    approvalRevision = 0;
    effectiveApprovalMode = null;
    approvalModeNote = null;
    _connectionReports.clear();
    workspaceManagement = false;
    directoryCreation = false;
    conversationDeletion = false;
    conversationTitles = false;
    deletingConversationId = null;
    renamingConversationId = null;
    conversations = [];
    workspaces = [];
    _deletedWorkspaceIds.clear();
    deletingWorkspaceId = null;
    workspaceDeletion = false;
    workspaceRenaming = false;
    computerAccountName = null;
    computerSystemName = null;
    titleSuggestions = false;
    renamingWorkspaceId = null;
    _workspaceGeneration++;
    messages = [];
    narrations = [];
    _conversationRuns.clear();
    backgroundTasks = {'count': 0, 'state': 'none'};
    tools = [];
    reasoning = [];
    executionEvents = {};
    executionSummaries = {};
    _executionRequests.clear();
    executionLoaded.clear();
    executionLoading.clear();
    executionErrors.clear();
    conversationId = null;
    workspaceId = null;
    draft = '';
    draftSource = 'unknown';
    pending = null;
    error = null;
    _cacheNotice = null;
    _localRecoveryGeneration = null;
    _unreadLocalKeys.clear();
    _localReadTokens.clear();
  }

  @override
  void dispose() {
    _connectionLog('dispose');
    _disposed = true;
    unawaited(_networkChanges?.cancel());
    historySync.dispose();
    _invalidateConnection();
    assistantFeed.dispose();
    voiceConversation.dispose();
    conversationSync.invalidate();
    composer.dispose();
    unawaited(_flushCachedSnapshot().catchError(_cacheFailure));
    conversationSync.dispose();
    connection.dispose();
    _api?.close();
    super.dispose();
  }
}
