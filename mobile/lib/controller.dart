import 'features/assistant/assistant_feed.dart';
import 'features/assistant/assistant_standby.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'connection_diagnostics.dart';
import 'data.dart';
import 'speech.dart';
import 'core/storage/conversation_cache.dart';
import 'features/connection/connection_controller.dart';
import 'features/chat/conversation_sync.dart';
import 'features/chat/composer_controller.dart';
import 'features/projects/project_conversation_catalog.dart';
import 'features/voice/voice_conversation_controller.dart';
import 'features/voice/livekit_speech.dart';
import 'features/projects/history_sync_controller.dart';

const activeStatuses = {
  'queued',
  'starting',
  'running',
  'waiting_input',
  'waiting_approval',
  'cancelling',
};

class ChatController extends ChangeNotifier {
  final LocalCache cache;
  final IdentityStore identities;
  late final ConnectionController connection;
  final conversationSync = ConversationSync();
  late final ConversationCache conversationCache;
  late final ServerApi Function(ServerIdentity) apiFactory;
  final ConnectionDiagnostics diagnostics;
  final SpeechController voice;
  late final ComposerController composer;
  late final ProjectConversationCatalog catalog;
  late final HistorySyncController historySync;
  late final VoiceConversationController voiceConversation;
  ChatController({
    required this.cache,
    required this.identities,
    ServerApi Function(ServerIdentity)? apiFactory,
    SpeechController? voice,
    LiveKitSpeech? livekitVoice,
    ConnectionDiagnostics? diagnostics,
  }) : diagnostics = diagnostics ?? ConnectionDiagnostics(),
       voice = voice ?? SpeechController() {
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
        workspacePathPlanning: workspacePathPlanning,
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
            deletingConversationId == null &&
            !changingApprovalMode &&
            !changingModel &&
            activeRun == null &&
            !localRecoveryBlocked &&
            workspaceId != null,
        canRetry: online && !localRecoveryBlocked,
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
        activeRun = run;
        runs.removeWhere((r) => r['id'] == run['id']);
        runs.add(run);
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
    );
    voiceConversation = VoiceConversationController(
      voice: this.voice,
      livekit: livekitVoice,
      readContext: () => VoiceConversationContext(
        conversationId: conversationId,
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
        changingAgent) {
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
      await conversationCache.flush();
      check();
      await cache.write(_draftKey, draft);
      check();
      composer.cancelDraft();
      _invalidateConnection();
      online = false;
      conversationSync.invalidate();
      await conversationSync.cancel();
      check();
      await cache.write('$_serverPrefix:agent', provider);
      check();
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
  bool get sending => composer.sending;
  set sending(bool value) => composer.sending = value;
  bool get online => connection.online;
  set online(bool value) => connection.online = value;
  bool get connecting => connection.connecting;
  set connecting(bool value) => connection.connecting = value;
  bool get _eventsReady => conversationSync.ready;
  set _eventsReady(bool value) => conversationSync.ready = value;
  bool get taskStateConfirmed => online && _eventsReady;
  Duration _serverOffset = Duration.zero;
  DateTime get serverNow => DateTime.now().toUtc().add(_serverOffset);
  bool get connectionFailed => connection.failed;
  set connectionFailed(bool value) => connection.failed = value;
  bool get _recovering => connection.recovering;
  int get _retry => connection.retryCount;
  static const _maxRetries = ConnectionController.maxRetries;
  bool _mobileNetworkFailure = false;
  int _networkNoticeGeneration = 0;
  void _clearNetworkNotice() {
    _networkNoticeGeneration++;
    _mobileNetworkFailure = false;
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
    final networkFailure =
        failure is SocketException ||
        failure is TimeoutException ||
        (failure is EventConnectionFailure &&
            const [
              'events_closed',
              'events_socket_error',
            ].contains(failure.kind) &&
            const [null, 1002, 1006].contains(failure.closeCode));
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

  String? get connectionNotice {
    if (_mobileNetworkFailure && (connectionFailed || _recovering)) {
      return '${connectionFailed ? '连接失败：自动重试 3 次仍无法连接电脑。' : error ?? '与电脑的连接已中断。'}'
          '\n失败时检测到手机默认使用移动网络，可能因此无法访问局域网电脑。可临时关闭移动数据，'
          '确认已连接电脑所在的 Wi-Fi 后点击“重试”。';
    }
    return connectionFailed
        ? '连接失败：自动重试 3 次仍无法连接电脑。请检查网络和电脑端服务后点击“重试”。'
        : error ?? cacheNotice;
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
  bool voiceConfigured = false;
  final assistantFeed = AssistantFeed();
  Set<String> _assistantProviders = {};
  bool get hasAssistant => _assistantProviders.isNotEmpty;
  bool get assistantAvailable =>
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
  bool workspacePathPlanning = false;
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
      identity == null ? '尚未配对电脑' : computerAccountName ?? '电脑';
  String get computerLabel {
    if (identity == null) return computerName;
    final parts = [?computerAccountName, ?computerSystemName];
    return parts.isEmpty ? '电脑' : parts.join(' · ');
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
  bool _voiceStarting = false;
  bool _voiceStartCancelled = false;
  bool get voiceStarting => _voiceStarting && !_voiceStartCancelled;
  VoiceStartupStage? _voiceStartupStage;
  VoiceStartupStage? get voiceStartupStage => _voiceStartupStage;
  String? _voiceRetryCallId;
  int _voiceStartEpoch = 0;
  bool get canStartDialogue =>
      !_voiceStarting && voiceConversation.canStartDialogue;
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
  List<Json> messages = [],
      narrations = [],
      reasoning = [],
      runs = [],
      interactions = [],
      tools = [];
  Json? activeRun;
  Json backgroundTasks = {'count': 0, 'state': 'none'};
  Json? get pending => composer.pending;
  set pending(Json? value) => composer.pending = value;
  int get _generation => conversationSync.generation;
  bool get _foreground => connection.foreground;
  bool _disposed = false;
  Timer? _cacheTimer;
  String? _cacheTimerKey;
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

  Future<void> startVoiceConversation() => _startVoiceConversation();
  Future<void> retryVoiceConversation() =>
      _startVoiceConversation(callId: _voiceRetryCallId);

  Future<void> _startVoiceConversation({String? callId}) async {
    if (!canStartDialogue) return;
    final watch = Stopwatch()..start();
    final phases = <String, int>{};
    var previous = 0;
    void mark(String stage) {
      final elapsed = watch.elapsedMilliseconds;
      phases[stage] = elapsed - previous;
      previous = elapsed;
    }

    var result = 'cancelled';
    _voiceStarting = true;
    _voiceStartCancelled = false;
    _voiceStartupStage = VoiceStartupStage.conversation;
    _voiceRetryCallId = callId;
    final epoch = ++_voiceStartEpoch;
    dialogueNote = '';
    voiceConversation.openPresentation();
    _notify();
    final server = identity, workspace = workspaceId, agent = selectedAgent;
    bool current() =>
        epoch == _voiceStartEpoch &&
        identity == server &&
        workspaceId == workspace &&
        selectedAgent == agent &&
        online &&
        _foreground &&
        !_disposed;
    try {
      await voice.cancel();
      mark('cancel_dictation');
      if (!current()) return;
      if (!livekitAvailable) {
        _voiceStartupStage = null;
        result = 'failed';
        error = '连续语音暂不可用，请检查电脑上的 LiveKit 服务。';
        await endVoiceConversation(error!, true);
        _notify();
        return;
      }
      if (callId == null) await composer.ensureConversation('语音讨论');
      mark('ensure_conversation');
      if (!current()) return;
      final target = conversationId!;
      await select(target, afterSubmit: true);
      mark('conversation_snapshot');
      if (!current() || conversationId != target) return;
      final selection = _generation;
      _voiceStartupStage = VoiceStartupStage.room;
      _notify();
      await voiceConversation.prepareLiveKit(
        target,
        callId: callId,
        onStartupTiming: (stage, elapsed) => phases[stage] = elapsed,
        onStartupStage: (stage) {
          if (!current() ||
              conversationId != target ||
              _generation != selection) {
            return;
          }
          _voiceStartupStage = stage;
          _notify();
        },
      );
      if (!current() || conversationId != target || _generation != selection) {
        await voiceConversation.livekit.close();
        return;
      }
      await voiceConversation.startVoiceConversation();
      result = dialogueActive ? 'ready' : 'cancelled';
    } catch (failure) {
      if (current()) {
        result = 'failed';
        await endVoiceConversation(
          failure is ApiFailure ? failure.toString() : '连续语音连接失败，请检查连接后重试。',
          true,
        );
      }
    } finally {
      final relatedId = diagnostics.record(
        'voice_startup',
        stage: result,
        elapsedMs: watch.elapsedMilliseconds,
      );
      for (final phase in phases.entries) {
        diagnostics.record(
          'voice_startup_stage',
          relatedId: relatedId,
          stage: phase.key,
          elapsedMs: phase.value,
        );
      }
      if (!current() &&
          !dialogueActive &&
          voiceConversation.pageError == null) {
        voiceConversation.hidePresentation();
      }
      if (dialogueActive || voiceConversation.pageError == null) {
        _voiceStartupStage = null;
        _voiceRetryCallId = null;
      }
      _voiceStarting = false;
      _notify();
    }
  }

  Future<void> endVoiceConversation([
    String note = '',
    bool preservePage = false,
  ]) {
    if (!preservePage) {
      _voiceStartupStage = null;
      _voiceRetryCallId = null;
      voiceConversation.hidePresentation();
    }
    _voiceStartEpoch++;
    if (_voiceStarting) _voiceStartCancelled = true;
    return voiceConversation.endVoiceConversation(note);
  }

  Future<void> restore() async {
    try {
      identity = await identities.read();
      autoRead = await _readLocal(
        'voice:autoRead',
        () async => await cache.read('voice:autoRead') == true,
        false,
      );
      if (identity == null) {
        _notify();
        return;
      }
      selectedAgent = await _readLocal(
        '$_serverPrefix:agent',
        () async => await cache.read('$_serverPrefix:agent') as String?,
        null,
      );
      if (!const [
        'claude',
        'codex',
        'opencode',
        'pi',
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
        () async =>
            computerText(await cache.read('$_prefix:computerSystemName')),
        null,
      );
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
      workspaceId = workspaces.firstOrNull?['id'] as String?;
      _api = apiFactory(identity!);
      if (conversations.isNotEmpty) {
        await select(conversations.first['id'] as String);
      }
      await reconnect();
    } catch (failure) {
      diagnostics.record(
        'local_restore_failed',
        source: failureSource(failure).name,
      );
      error = '无法读取本地连接信息，请稍后重试。已保存的配对信息没有被清除。';
      _notify();
    }
  }

  static List<Json> _list(dynamic value) => value is List
      ? value.map((e) => Map<String, dynamic>.from(e as Map)).toList()
      : [];
  Future<void> pair(String text) async {
    await endVoiceConversation();
    final payload = jsonDecode(text) as Json;
    if (payload['type'] != 'xon-pair' ||
        payload['protocolVersion'] != 1 ||
        payload['secret'] is! String) {
      throw const FormatException('请使用电脑生成的 Xon 配对信息');
    }
    final target = ServerIdentity.fromJson(payload);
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
    await AssistantStandby.stop();
    _assistantProviders = {};
    _invalidateConnection();
    await conversationSync.cancel();
    conversationSync.invalidate();
    _api?.close();
    identity = ServerIdentity(
      target.url,
      target.fingerprint,
      token: paired['token'] as String,
      deviceId: paired['deviceId'] as String,
    );
    await identities.write(identity);
    selectedAgent = null;
    agentSelectionAvailable = false;
    agentWorkspacesAvailable = false;
    agents = [];
    _api = apiFactory(identity!);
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
    models = [];
    selectedModel = 'default';
    modelSelectionAvailable = false;
    attachmentsAvailable = false;
    draftAttachments = [];
    _stayInNewConversation = false;
    messages = [];
    narrations = [];
    runs = [];
    backgroundTasks = {'count': 0, 'state': 'none'};
    interactions = [];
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
    pending = null;
    activeRun = null;
    await reconnect();
  }

  Future<void> reconnect() async {
    if (connecting || !_foreground || _disposed) return;
    if (_api == null) {
      await restore();
      return;
    }
    _connectionLog('connect_cycle');
    _cacheNotice = null;
    connection.resetCycle();
    await _connect();
  }

  Future<void> _connect({bool retry = false}) async {
    if (_api == null || !connection.canBegin) return;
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
      _connectionStage = 'host';
      final server = ServerInfo.fromJson(await api.request('GET', '/v1/host'));
      if (!current()) return;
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
      modelSelectionAvailable = server.capabilities.modelSelection;
      attachmentsAvailable = server.capabilities.attachments;
      if (!approvalModesAvailable) approvalMode = 'ask';
      workspaceManagement =
          server.capabilities.workspaceManagement && !agentSelectionRequired;
      workspacePathPlanning = server.capabilities.workspacePathPlanning;
      workspaceDeletion = server.capabilities.workspaceDeletion;
      workspaceRenaming = server.capabilities.workspaceRenaming;
      voiceConfigured = server.speechConfigured;
      voiceConversation.livekitAvailable = server.livekitAvailable;
      voiceConversation.narrationAvailable = server.xonNarrationAvailable;
      _assistantProviders = server.assistantProviders;
      if (agentSelectionRequired) {
        conversations = [];
        workspaces = [];
        models = [];
        workspaceId = null;
        await newConversation();
        online = true;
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
      online = true;
      _connectionStage = 'snapshot_or_events';
      if (conversationId != null) {
        await select(conversationId!);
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
  }

  void _stopRetrying() {
    _connectionLog('retries_exhausted');
    connection.stop();
    conversationSync.invalidate();
    unawaited(conversationSync.cancel());
    _notify();
  }

  void _failed(Object failure) {
    if (failure is StorageFailure) {
      _cacheFailure(failure);
      return;
    }
    if (connectionFailed) return;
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
        ? '电脑响应超时，将自动重试（${_retry + 1}/$_maxRetries）。'
        : '与电脑的连接已中断，将自动重试（${_retry + 1}/$_maxRetries）。';
    _notify();
  }

  Future<void> select(
    String id, {
    bool afterSubmit = false,
    bool preserveDialogue = false,
  }) async {
    if ((sending && !afterSubmit) || id == deletingConversationId) return;
    if (!afterSubmit && !preserveDialogue) {
      if (dialogueActive || voiceStarting || voiceConversation.pageVisible) {
        await endVoiceConversation('会话已重新加载，语音对话已停止。');
      } else {
        await voice.cancel();
      }
    }
    final generation = conversationSync.invalidate();
    _localRecoveryGeneration = generation;
    _executionRequests.clear();
    executionLoading.clear();
    _eventsReady = false;
    await conversationSync.cancel();
    if (!conversationSync.current(generation)) return;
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
      runs = [];
      backgroundTasks = {'count': 0, 'state': 'none'};
      interactions = [];
      tools = [];
      reasoning = [];
      executionEvents = {};
      executionSummaries = {};
      _executionRequests.clear();
      executionLoaded.clear();
      executionLoading.clear();
      executionErrors.clear();
      activeRun = null;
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
    _notify();
    if (!online || _api == null) return;
    try {
      final snapshot = await _api!.request(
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
      if (pending != null &&
          decoded.runs.any(
            (run) => run.requestId == pending!['clientRequestId'],
          )) {
        final oldDraftKey = pending!['draftKey'] as String?;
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
      }
      if (!conversationSync.current(generation)) return;
      conversationSync.subscribe(
        _api!,
        id,
        generation,
        onEvent: _event,
        onFailure: _failed,
        foreground: () => _foreground,
      );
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
    interactions = decoded.interactions
        .where((i) => i['status'] == 'pending')
        .toList();
    tools = decoded.toolEvents;
    final previousRun = runs.lastOrNull;
    runs = decoded.runs.map((run) => run.toJson()).toList();
    activeRun = runs
        .where((r) => activeStatuses.contains(r['status']))
        .firstOrNull;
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
        online = true;
        _connected();
        _notify();
        return;
      case SyncEventAction.resync:
        unawaited(select(conversationId!, preserveDialogue: dialogueActive));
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
    _updateRun(event);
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
        final run = runs.where((r) => r['id'] == event['runId']).firstOrNull;
        if (run?['voiceSessionId'] == null) {
          _read(message['text'] as String, event['runId'] as String?);
        }
      }
    } else if (type == 'question.requested' || type == 'approval.requested') {
      interactions.add(payload['interaction'] as Json);
      final interaction = payload['interaction'] as Json;
      if (type == 'question.requested') {
        final questions = (interaction['input'] as Json)['questions'] as List;
        _read(
          questions.map((q) => q['question'] as String).join('。'),
          event['runId'] as String?,
        );
      }
    } else if (type == 'interaction.resolved') {
      interactions.removeWhere((i) => i['id'] == payload['id']);
      _approvalNote();
    } else if (type == 'tool.started' || type == 'tool.completed') {
      tools.add(event);
    } else if (type == 'files.summary') {
      final run = runs.where((r) => r['id'] == event['runId']).firstOrNull;
      if (run != null) run['fileChanges'] = payload;
    } else if (type == 'model.effective') {
      final run = runs.where((r) => r['id'] == event['runId']).firstOrNull;
      if (run != null) run['effectiveModel'] = payload['model'];
    } else if (type == 'run.completed' ||
        type == 'run.cancelled' ||
        type == 'run.failed' ||
        type == 'run.interrupted') {
      activeRun = null;
      interactions = [];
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
    } else if (type == 'run.queued' ||
        type == 'run.started' ||
        type == 'run.starting' ||
        type == 'run.cancelling') {
      if (type == 'run.queued') {
        effectiveApprovalMode = null;
        approvalModeNote = null;
      }
    }
    _cacheCurrent();
    _notify();
  }

  void _updateRun(Json event) {
    final type = event['type'] as String;
    var status = switch (type) {
      'run.started' => 'running',
      'run.queued' ||
      'run.starting' ||
      'run.cancelling' ||
      'run.completed' ||
      'run.failed' ||
      'run.cancelled' ||
      'run.interrupted' => type.substring(4),
      'question.requested' => 'waiting_input',
      'approval.requested' => 'waiting_approval',
      'interaction.resolved' => 'running',
      _ => null,
    };
    final progress =
        status != null ||
        const {
          'message.delta',
          'message.completed',
          'reasoning.delta',
          'reasoning.completed',
          'tool.started',
          'tool.completed',
          'run.progress',
        }.contains(type);
    final id = event['runId'];
    if (!progress || id is! String) return;
    var run = runs.where((r) => r['id'] == id).firstOrNull;
    if (run == null) {
      run = {'id': id, 'status': status ?? 'running'};
      runs.add(run);
    }
    if (type == 'interaction.resolved') {
      if (!activeStatuses.contains(run['status']) ||
          run['status'] == 'cancelling') {
        return;
      }
      final remaining = interactions.where(
        (i) => i['runId'] == id && i['id'] != (event['payload'] as Json)['id'],
      );
      status = remaining.any((i) => i['kind'] == 'question')
          ? 'waiting_input'
          : remaining.isNotEmpty
          ? 'waiting_approval'
          : 'running';
    }
    if (status != null) run['status'] = status;
    final at = event['createdAt'];
    if (type == 'run.queued' && at is String && run['createdAt'] == null) {
      run['createdAt'] = at;
    }
    if (type == 'run.queued') {
      run['model'] = (event['payload'] as Json)['model'];
      run['voiceSessionId'] = (event['payload'] as Json)['voiceSessionId'];
      if (run['voiceSessionId'] != null && dialogueActive) {
        voiceConversation.livekit.expectNarration(id);
      }
    }
    run['lastActivityType'] = type;
    if (type == 'run.progress') run['progress'] = event['payload'];
    if (at is String) run['lastActivityAt'] = at;
    if (const {
      'completed',
      'failed',
      'cancelled',
      'interrupted',
    }.contains(status)) {
      run['error'] = (event['payload'] as Json)['reason'];
      run['endedAt'] = run['error'] == 'host_restarted' ? null : at;
    }
    if (activeStatuses.contains(run['status'])) activeRun = run;
  }

  void _cacheCurrent() {
    _cacheTimer?.cancel();
    if (conversationId == null) return;
    final key = '$_prefix:snapshot:$conversationId';
    _cacheTimerKey = key;
    final historyRevision = conversationSync.historyRevision(key);
    final snapshot = {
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
    _cacheTimer = Timer(
      const Duration(milliseconds: 200),
      () => unawaited(
        conversationCache
            .writeSnapshot(key, snapshot)
            .catchError(_cacheFailure),
      ),
    );
  }

  bool _mergeConversationTitle(Json value) => catalog.mergeTitle(value);
  Future<void> _cacheSnapshot(String scope, Json snapshot) {
    if (_cacheTimerKey == scope) _cacheTimer?.cancel();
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
    if (_cacheTimerKey == '$prefix:snapshot:$id') _cacheTimer?.cancel();
    composer.cancelDraftForKey('$prefix:draft:$id');
    await conversationCache.remove(
      '$prefix:snapshot:$id',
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
      conversationId = null;
      selectedModel = 'default';
      messages = [];
      narrations = [];
      runs = [];
      backgroundTasks = {'count': 0, 'state': 'none'};
      reasoning = [];
      executionEvents = {};
      executionSummaries = {};
      _executionRequests.clear();
      executionLoaded.clear();
      executionLoading.clear();
      executionErrors.clear();
      tools = [];
      interactions = [];
      activeRun = pending = null;
      draft = '';
      draftAttachments = [];
      draftSource = 'text';
      approvalMode = approvalModesAvailable ? 'assist' : 'ask';
      approvalRevision = 0;
      effectiveApprovalMode = approvalModeNote = null;
      error = null;
      unawaited(endVoiceConversation());
    }
    _notify();
  }

  Future<void> newConversation([String? workspace]) async {
    if (sending || changingModel) return;
    await endVoiceConversation();
    conversationSync.invalidate();
    await conversationSync.cancel();
    workspaceId = workspace ?? workspaceId;
    conversationId = null;
    _stayInNewConversation = true;
    selectedModel = 'default';
    messages = [];
    narrations = [];
    runs = [];
    backgroundTasks = {'count': 0, 'state': 'none'};
    tools = [];
    reasoning = [];
    executionEvents = {};
    executionSummaries = {};
    _executionRequests.clear();
    executionLoaded.clear();
    executionLoading.clear();
    executionErrors.clear();
    interactions = [];
    activeRun = null;
    pending = null;
    approvalMode = identity == null || approvalModesAvailable
        ? 'assist'
        : 'ask';
    approvalRevision = 0;
    effectiveApprovalMode = null;
    approvalModeNote = null;
    final generation = _generation, key = _draftKey;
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
    _notify();
  }

  Future<Json> browseDirectories([String? path]) =>
      catalog.browseDirectories(path);
  Future<Json> inspectWorkspacePath([String? path]) =>
      catalog.inspectWorkspacePath(path);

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
    if (sending || changingModel || pending != null) {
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
    if (source == 'text') {
      if (voiceConversation.queuedVoice) voiceConversation.hidePresentation();
      voiceConversation.userEditedDraft();
    }
    composer.setDraft(text, source: source);
  }

  Future<void> addAttachment(Json value) => composer.addAttachment(value);
  Future<void> removeAttachment(String id) => composer.removeAttachment(id);
  void setAutoRead(bool value) => voiceConversation.setAutoRead(value);
  void _read(String text, [String? runId]) =>
      voiceConversation.readAutomatically(text, runId);
  Future<void> readMessage(Json message) =>
      voiceConversation.readMessage(message);
  Future<bool> send() => composer.send();
  Future<void> retryPending() => composer.retryPending();

  Future<void> stop() async {
    await endVoiceConversation();
    if (activeRun == null) return;
    try {
      await _api!.request('POST', '/v1/runs/${activeRun!['id']}/cancel');
      await select(conversationId!);
    } catch (failure) {
      _failed(failure);
    }
  }

  Future<void> respond(
    Json interaction,
    bool allow, [
    Map<String, String>? answers,
  ]) async {
    if (dialogueActive &&
        voiceConversation.answering(interaction['id'] as String)) {
      // The manual answer wins over a pending automatic question recording.
      await endVoiceConversation('已改为手动回答，点击语音对话可继续。');
    }
    await _respond(interaction, allow, answers);
  }

  Future<bool> _respond(
    Json interaction,
    bool allow, [
    Map<String, String>? answers,
    String? remember,
  ]) async {
    try {
      await _api!.request(
        'POST',
        '/v1/interactions/${interaction['id']}/response',
        {
          'digest': interaction['digest'],
          'allow': allow,
          'answers': ?answers,
          'remember': ?remember,
        },
      );
      if (conversationId != null) {
        await select(conversationId!, preserveDialogue: true);
      }
      return true;
    } catch (failure) {
      error = failure is ApiFailure ? failure.toString() : '回答未确认，请恢复连接后重试。';
      _notify();
      return false;
    }
  }

  Future<void> foreground(bool value) async {
    if (value == _foreground && online) return;
    connection.foreground = value;
    _connectionLog('foreground');
    if (value) {
      if (!connectionFailed) {
        await _connect(retry: _recovering);
      }
    } else {
      _invalidateConnection();
      conversationSync.invalidate();
      final cancellation = conversationSync.cancel();
      online = false;
      await endVoiceConversation('App 已进入后台，语音对话已停止。');
      await cancellation;
      await conversationCache.flush().catchError(_cacheFailure);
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

  Future<void> forget() async {
    await AssistantStandby.stop();
    if (sending) return;
    _invalidateConnection();
    await endVoiceConversation();
    composer.cancelDraft();
    _cacheTimer?.cancel();
    conversationSync.invalidate();
    await conversationSync.cancel();
    _api?.close();
    await identities.write(null);
    await conversationCache.clear();
    conversationSync.clearHistoryRevisions();
    identity = null;
    selectedAgent = null;
    agents = [];
    agentSelectionAvailable = false;
    agentWorkspacesAvailable = false;
    _api = null;
    _assistantProviders = {};
    online = false;
    connection.reset();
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
    workspacePathPlanning = false;
    connecting = false;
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
    runs = [];
    backgroundTasks = {'count': 0, 'state': 'none'};
    tools = [];
    reasoning = [];
    executionEvents = {};
    executionSummaries = {};
    _executionRequests.clear();
    executionLoaded.clear();
    executionLoading.clear();
    executionErrors.clear();
    interactions = [];
    conversationId = null;
    workspaceId = null;
    draft = '';
    pending = null;
    activeRun = null;
    error = null;
    _cacheNotice = null;
    _unreadLocalKeys.clear();
    _localReadTokens.clear();
    _notify();
  }

  @override
  void dispose() {
    _connectionLog('dispose');
    _disposed = true;
    historySync.dispose();
    _invalidateConnection();
    assistantFeed.dispose();
    voiceConversation.dispose();
    conversationSync.invalidate();
    composer.dispose();
    _cacheTimer?.cancel();
    conversationCache.dispose();
    conversationSync.dispose();
    connection.dispose();
    _api?.close();
    super.dispose();
  }
}
