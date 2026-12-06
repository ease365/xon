import { EventEmitter } from 'node:events';
import { Store } from '../storage/store.js';
import { DomainError, workspaceProvider } from './types.js';
import type { WorkspaceRegistry } from '../workspaces.js';
import type { AgentAdapter, AgentHandle, Provider, Decision, InputSource, ApprovalMode, CreateConversationInput, Workspace, Run, ServerEvent } from './types.js';
import { TitleService } from '../services/title-service.js';
import { RunEventWriter } from '../services/run-event-writer.js';
import { InteractionService } from '../services/interaction-service.js';
import { RunExecutor } from '../services/run-executor.js';
import { NarrationService } from '../services/narration-service.js';
import { HistorySyncService } from '../services/history-sync.js';
import { AssistantService } from '../services/assistant-service.js';

export { canonical } from './canonical.js';

export class Coordinator {
  readonly events = new EventEmitter();
  private modeUpdates = new Set<string>();
  private stopping = false;
  private shutdownReserved = false;
  private deletingWorkspaces = new Set<string>();
  private titles: TitleService;
  private writer: RunEventWriter;
  private interactions: InteractionService;
  private runs: RunExecutor;
  readonly narration: NarrationService;
  readonly history: HistorySyncService;
  readonly assistant: AssistantService;
  constructor(readonly store: Store, readonly workspaces: Workspace[], private adapter: AgentAdapter, interactionTimeoutMs = 120000) {
    store.recover();
    this.events.setMaxListeners(100);
    const publish = (event: ServerEvent) => this.events.emit('event', event);
    this.writer = new RunEventWriter(store, publish);
    this.narration = new NarrationService(store,adapter,this.writer);
    // Auxiliary events must never be published recursively ahead of the source
    // envelope: subscribers must see seq N before narration's seq N+1.
    this.events.on('event',(event: ServerEvent) => {
      if (!this.narration.hasRun(event.runId)) return;
      void Promise.resolve().then(() => this.narration.event(event)).catch(() => this.narration.fail(event.runId));
    });
    this.titles = new TitleService(store, adapter, publish, id => this.workspace(id));
    this.interactions = new InteractionService(store, this.writer, interactionTimeoutMs);
    this.history = new HistorySyncService(store, adapter, id => this.workspace(id), () => this.assertAcceptingWork(), () => this.assistant.pump());
    this.runs = new RunExecutor(store, adapter, this.writer, this.interactions, id => this.workspace(id), run => {
      this.titles.generate(run);
      this.assistant.pump();
    }, this.history);
    this.assistant = new AssistantService(store, adapter, {
      submit: task => this.submit(task.conversationId, task.requestId, task.nextPrompt, task.deviceId, 'voice_conversation',
        store.approval(task.conversationId, task.deviceId).mode, task.model, [], undefined, task.id).run,
      respond: (interaction, decision, save) => this.interactions.respond(interaction.id, interaction.digest, decision, interaction.deviceId, save),
      cancel: id => this.cancel(id),
    }, id => this.workspace(id), () => this.assertAcceptingWork());
    this.events.on('event', (event: ServerEvent) => {
      void Promise.resolve().then(() => this.assistant.event(event)).catch(() => {});
    });
  }
  reserveIdleShutdown(): (() => void) | undefined {
    if (this.stopping || this.shutdownReserved || this.modeUpdates.size || this.store.hasBlockingWork()) return;
    // The idle check and the gate execute in one turn of the service event loop.
    this.shutdownReserved = true;
    return () => { this.shutdownReserved = false; };
  }
  private assertAcceptingWork() {
    if (this.stopping || this.shutdownReserved) throw new DomainError('host_stopping', 503);
  }
  workspace(id: string, provider?: Provider): Workspace {
    if (this.deletingWorkspaces.has(id)) throw new DomainError('workspace_busy', 409);
    const workspace = this.workspaces.find(w => w.id === id);
    if (!workspace || (provider !== undefined && workspaceProvider(workspace) !== provider)) throw new DomainError('workspace_not_found', 404);
    return workspace;
  }
  private hasBackgroundFor(ids: ReadonlySet<string>) {
    return this.store.conversations().some(c => ids.has(c.id) && this.adapter.backgroundStatus?.(c.providerSessionId, c.provider)?.count);
  }
  deleteConversation(id: string) {
    this.history.assertUnlocked(id);
    if ([...this.modeUpdates].some(key => key.startsWith(`${id}:`)) ||
        this.runs.hasHandleFor(new Set([id])) ||
        this.hasBackgroundFor(new Set([id]))) {
      throw new DomainError('conversation_busy', 409);
    }
    this.narration.cancelConversation(id);
    this.store.deleteConversation(id);
    this.titles.cancel(id);
    return { deleted: true };
  }
  async deleteWorkspace(id: string, registry: WorkspaceRegistry) {
    if (this.history.workspaceBusy(id)) throw new DomainError('workspace_busy', 409);
    if (this.deletingWorkspaces.has(id)) throw new DomainError('workspace_busy', 409);
    const ids = new Set(this.store.conversations().filter(c => c.workspaceId === id).map(c => c.id));
    if ([...this.modeUpdates].some(key => [...ids].some(conversation => key.startsWith(`${conversation}:`))) ||
        this.runs.hasHandleFor(ids) || this.hasBackgroundFor(ids)) {
      throw new DomainError('workspace_busy', 409);
    }
    this.store.assertWorkspaceIdle(id);
    this.deletingWorkspaces.add(id);
    try {
      const result = await registry.remove(id, value => {
        for (const conversation of ids) this.narration.cancelConversation(conversation);
        this.store.deleteWorkspaceConversations(value);
      });
      for (const conversation of ids) { this.titles.cancel(conversation); }
      return { ...result, conversationIds: [...ids] };
    }
    finally { this.deletingWorkspaces.delete(id); }
  }
  agents() { return this.adapter.agents?.() ?? [{ id: 'claude' as const, name: 'Claude Code', available: true, capabilities: { titleSuggestions: true, conversationTitles: true, permissionRules: true, approvalModes: true } }]; }
  requireAgent(provider: Provider) {
    if (!this.agents().some(agent => agent.id === provider && agent.available)) throw new DomainError('agent_unavailable', 503);
  }
  requireSelectableModel(provider: Provider, model?: string) {
    if (model && model !== 'default' && this.agents().find(agent => agent.id === provider)?.capabilities.modelSelection === false) {
      throw new DomainError('models_unavailable', 409);
    }
  }
  async models(provider: Provider = 'claude') {
    this.requireAgent(provider);
    if (!this.adapter.listModels) throw new DomainError('models_unavailable', 503);
    try { return { models: await this.adapter.listModels(provider) }; }
    catch { throw new DomainError('models_unavailable', 503); }
  }
  createConversation(input: CreateConversationInput, deviceId: string) {
    const { provider = 'claude', workspaceId, title, model, autoTitle, approvalMode } = input;
    this.requireAgent(provider);
    this.workspace(workspaceId, provider);
    this.requireSelectableModel(provider, model);
    const capabilities = this.agents().find(agent => agent.id === provider)?.capabilities;
    if (approvalMode && approvalMode !== 'ask' && capabilities?.approvalModes === false) {
      throw new DomainError('approval_mode_unavailable', 409);
    }
    return this.store.transaction(() => {
      const conversation = this.store.createConversation(workspaceId, title, model, autoTitle && capabilities?.titleSuggestions, provider);
      if (!approvalMode) return conversation;
      const approval = this.store.setApproval(conversation.id, deviceId, approvalMode, 0);
      return { ...conversation, approval };
    });
  }
  renameConversation(id: string, title: string, revision: number) { return this.titles.renameConversation(id, title, revision); }
  suggestTitle(id: string, deviceId: string, clientRequestId: string, revision: number, model: string) { return this.titles.suggestTitle(id, deviceId, clientRequestId, revision, model); }
  submit(conversationId: string, requestId: string, prompt: string, deviceId: string, inputSource?: InputSource, approvalMode?: ApprovalMode, model?: string, attachmentIds: string[] = [], voiceSessionId?: string, assistantTaskId?: string) {
    if (this.stopping) throw new DomainError('host_stopping', 503);
    const conversation = this.store.conversation(conversationId);
    this.workspace(conversation.workspaceId, conversation.provider);
    const replay = this.store.runQueries.byRequest(conversationId, requestId);
    if (!replay) {
      this.assertAcceptingWork();
      this.history.assertUnlocked(conversationId);
    }
    if (!replay && voiceSessionId) {
      if (inputSource !== 'voice_conversation') throw new DomainError('invalid_request');
      this.narration.requireSession(voiceSessionId,conversationId,deviceId);
    }
    if (!replay) {
      this.requireAgent(conversation.provider);
      this.requireSelectableModel(conversation.provider, model);
    }
    if (!replay && this.modeUpdates.has(`${conversationId}:${deviceId}`)) throw new DomainError('approval_mode_updating', 409);
    if (!replay && approvalMode && this.store.approval(conversationId, deviceId).mode !== approvalMode) throw new DomainError('approval_mode_changed', 409);
    const attachments = replay ? this.store.run(replay.id).attachments ?? [] : this.store.attachments.resolve(conversationId, attachmentIds);
    if (replay && JSON.stringify(attachments.map(a => a.id)) !== JSON.stringify(attachmentIds)) throw new DomainError('request_id_conflict', 409);
    const submitted = this.store.submit(conversationId, requestId, prompt, inputSource, approvalMode, model, attachments,voiceSessionId,assistantTaskId);
    if (!submitted.replayed) {
      this.runs.start(submitted.run, deviceId,submitted.event,submitted.run.voiceSessionId
        ? () => { if (submitted.event) this.narration.start(submitted.run,submitted.event); } : undefined);
    }
    return { run: this.store.run(submitted.run.id), replayed: submitted.replayed };
  }
  snapshot(id: string, deviceId: string) {
    const provider = this.store.conversation(id).provider;
    const snapshot = this.store.snapshot(id, deviceId, diagnostic => this.adapter.failureReason?.(diagnostic, provider) ?? null);
    const active = this.runs.ownedRun(id, deviceId);
    const liveBackground = this.adapter.backgroundStatus?.(snapshot.conversation.providerSessionId, provider);
    const background = liveBackground ?? (snapshot.background.count > 0 ? { ...snapshot.background, state: 'unknown' } : snapshot.background);
    return { ...snapshot, background, approval: { ...this.store.approval(id, deviceId), ...(active ? { effectiveMode: this.store.runQueries.effectiveApprovalMode(active) } : {}) } };
  }
  async setApprovalMode(id: string, deviceId: string, mode: ApprovalMode, revision: number) {
    this.assertAcceptingWork();
    if (mode !== 'ask' && this.agents().find(a => a.id === this.store.conversation(id).provider)?.capabilities.approvalModes === false) throw new DomainError('approval_mode_unavailable', 409);
    const key = `${id}:${deviceId}`;
    if (this.modeUpdates.has(key)) throw new DomainError('approval_mode_updating', 409);
    if (this.store.approval(id, deviceId).revision !== revision) throw new DomainError('approval_mode_changed', 409);
    this.modeUpdates.add(key);
    let handle: AgentHandle | undefined;
    let live = false;
    let run: Run | undefined;
    try {
      run = this.runs.ownedRun(id, deviceId);
      if (run) {
        handle = this.runs.handle(run.id);
        if (!handle) throw new DomainError('approval_mode_starting', 409);
        if (!handle.setApprovalMode) throw new DomainError('approval_mode_unavailable', 409);
        try { await handle.setApprovalMode(mode); live = true; }
        catch (error) {
          const reason = error instanceof Error ? error.message : '';
          if (reason !== 'approval_mode_task_ended') {
            if (reason !== 'approval_mode_rejected') { handle.interrupt(); this.cancel(run.id); }
            this.writer.record(run, { type: 'approval.mode_failed', payload: { mode, deviceId, errorCode: reason === 'approval_mode_rejected' ? reason : 'approval_mode_unconfirmed' } });
            throw new DomainError(reason === 'approval_mode_rejected' ? reason : 'approval_mode_unconfirmed', 409);
          }
        }
      }
      const value = this.store.transaction(() => this.store.setApproval(id, deviceId, mode, revision));
      if (run) this.writer.record(run, { type: 'approval.mode_changed', payload: { ...value, deviceId, live } });
      return { ...value, live, ...(live && run ? { effectiveMode: this.store.runQueries.effectiveApprovalMode(run) } : {}) };
    } catch (error) {
      if (live && run) {
        handle?.interrupt();
        this.cancel(run.id);
        throw new DomainError('approval_mode_unconfirmed', 409);
      }
      throw error;
    } finally { this.modeUpdates.delete(key); this.assistant.pump(); }
  }
  adoptAssistantRun(conversationId: string, deviceId: string) {
    const run = this.runs.ownedRun(conversationId, deviceId);
    if (!run) throw new DomainError('assistant_run_unavailable', 409);
    return this.assistant.adopt(run, deviceId);
  }
  respond(id: string, digest: string, decision: Decision, deviceId: string) { return this.interactions.respond(id, digest, decision, deviceId); }
  cancel(id: string) { return this.runs.cancel(id); }
  beginShutdown() { this.stopping = true; }
  async shutdown() {
    this.beginShutdown();
    this.titles.stop();
    await this.assistant.shutdown();
    await this.history.shutdown();
    await Promise.all([this.narration.shutdown(),this.runs.shutdown()]);
    await this.titles.settled();
  }
}
