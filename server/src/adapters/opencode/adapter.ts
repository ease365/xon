import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { RpcProcess } from '../rpc-process.js';
import { wireList, wireObject, wireText } from '../native-wire.js';
import { acpCapabilities, acpSession, acpStopReason } from './wire.js';
import { OpenCodeHistory } from './history.js';
import { openCliNarrator } from '../narrator.js';
import type { AgentAdapter, AgentEvent, Decision, ProviderModel, Provider, RunRequest, ToolRequest } from '../../domain/types.js';

export class OpenCodeAdapter implements AgentAdapter {
  constructor(private binary: string) {}
  historyReader() { return new OpenCodeHistory(this.binary); }
  openNarrator(model: string, signal: AbortSignal, _provider?: Provider, instructions?: string) { return openCliNarrator('opencode',this.binary,model,signal,instructions); }
  private async connect(cwd: string, signal?: AbortSignal) {
    const rpc = new RpcProcess(this.binary, ['acp'], cwd, true, signal);
    try {
      const initialized = await rpc.request('initialize', { protocolVersion: 1, clientCapabilities: {}, clientInfo: { name: 'xon', version: '0.1.0' } });
      return { rpc, capabilities: acpCapabilities(initialized) };
    } catch (error) { rpc.close(); await rpc.exited; throw error; }
  }
  private modelOptions(session: ReturnType<typeof acpSession>): ProviderModel[] {
    const models = [...session.models];
    const entry = models.find(model => model.value === session.currentModel);
    if (entry) models.unshift({ ...entry, value: 'default', description: '跟随电脑配置' });
    return models;
  }
  listModels() { return this.queryModels(); }
  private async queryModels(signal?: AbortSignal): Promise<ProviderModel[]> {
    const cwd = await mkdtemp(join(tmpdir(), 'xon-opencode-models-'));
    let rpc: RpcProcess | undefined;
    try {
      const connection = await this.connect(cwd, signal); rpc = connection.rpc;
      // ACP advertises its model catalog with an empty session; never prompt a model.
      if (!connection.capabilities.canDelete) throw new Error('models_unavailable');
      const raw = await rpc.request('session/new', { cwd, mcpServers: [] });
      const sessionId = wireText(wireObject(raw).sessionId);
      try { return this.modelOptions(acpSession(raw)); }
      finally { await rpc.request('session/delete', { sessionId }); }
    } finally { rpc?.close(); if (rpc) await rpc.exited; await rm(cwd, { recursive: true, force: true }); }
  }
  async start(request: RunRequest, onEvent: (event: AgentEvent) => void, onInteraction: (request: ToolRequest) => Promise<Decision>) {
    const { rpc, capabilities } = await this.connect(request.cwd, request.signal);
    let sessionId = '', prompting = false, cancelled = false, settled = false;
    let messageId = randomUUID(), text = '';
    let resolve!: (value: { cancelled: boolean }) => void, reject!: (error: Error) => void;
    const done = new Promise<{ cancelled: boolean }>((yes, no) => { resolve = yes; reject = no; });
    void done.catch(() => {});
    const completeMessage = () => {
      if (text) onEvent({ type: 'message.completed', payload: { messageId, text } });
      messageId = randomUUID(); text = '';
    };
    const finish = (error?: Error) => {
      if (settled) return; settled = true;
      try { completeMessage(); } catch { error ??= new Error('agent_output_failed'); }
      rpc.close();
      void rpc.exited.then(() => { if (error && !cancelled) reject(error); else resolve({ cancelled }); });
    };
    rpc.onFailure = error => finish(error);
    rpc.onMessage = message => {
      if (settled) return;
      const p = wireObject(message.params ?? {});
      if (p.sessionId && sessionId && p.sessionId !== sessionId) {
        if (message.id !== undefined) rpc.send({ id: message.id, error: { code: -32602, message: 'Session mismatch' } });
        return;
      }
      if (message.id !== undefined && message.method) {
        void (async () => {
          if (message.method !== 'session/request_permission') {
            rpc.send({ id: message.id, error: { code: -32601, message: 'Unsupported interaction' } });
            finish(new Error('agent_interaction_unsupported')); return;
          }
          const tool = wireObject(p.toolCall ?? {});
          const options = wireList(p.options ?? []).map(value => {
            const option = wireObject(value);
            return { kind: wireText(option.kind), optionId: wireText(option.optionId) };
          });
          // ACP permissions only carry an approval outcome. Never answer a question through them.
          const decision = await onInteraction({ toolUseId: wireText(tool.toolCallId ?? randomUUID()), toolName: wireText(tool.title ?? tool.kind ?? 'OpenCode'), input: { ...wireObject(tool.rawInput ?? {}), locations: tool.locations } });
          const option = options.find(o => o.kind === (decision.allow ? 'allow_once' : 'reject_once'));
          rpc.send({ id: message.id, result: { outcome: option ? { outcome: 'selected', optionId: option.optionId } : { outcome: 'cancelled' } } });
        })().catch(() => finish(new Error('agent_interaction_failed')));
        return;
      }
      // Loading a session may replay old messages; Xon already owns its durable history.
      if (!prompting || message.method !== 'session/update') return;
      const update = wireObject(p.update);
      if (update.sessionUpdate === 'agent_message_chunk') {
        const content = wireObject(update.content);
        if (content.type !== 'text') return;
        const delta = wireText(content.text);
        text += delta;
        onEvent({ type: 'message.delta', payload: { messageId, text: delta } });
      } else if (update.sessionUpdate === 'tool_call') {
        completeMessage();
        onEvent({ type: 'tool.started', payload: { toolUseId: wireText(update.toolCallId), toolName: wireText(update.title ?? update.kind), input: update.rawInput ?? {} } });
      } else if (update.sessionUpdate === 'tool_call_update' && (update.status === 'completed' || update.status === 'failed')) {
        onEvent({ type: 'tool.completed', payload: { toolUseId: wireText(update.toolCallId), content: update.rawOutput ?? update.content ?? '', isError: update.status === 'failed' } });
      }
      // Do not store agent_thought_chunk: ACP does not promise it is a public summary.
    };
    const interrupt = () => {
      if (settled || cancelled) return; cancelled = true;
      rpc.send({ method: 'session/cancel', params: { sessionId } });
      finish();
    };
    try {
      if (request.sessionId && !capabilities.loadSession) throw new Error('agent_resume_unavailable');
      const session = acpSession(await rpc.request(request.sessionId ? 'session/load' : 'session/new', { cwd: request.cwd, mcpServers: [], ...(request.sessionId ? { sessionId: request.sessionId } : {}) }));
      sessionId = session.sessionId ?? request.sessionId ?? '';
      if (!sessionId || (request.sessionId && sessionId !== request.sessionId)) throw new Error('session_mismatch');
      onEvent({ type: 'session.bound', payload: { sessionId } });
      const defaults = request.sessionId && (!request.model || request.model === 'default') ? await this.queryModels(request.signal) : this.modelOptions(session);
      const model = request.model && request.model !== 'default' ? request.model : defaults.find(m => m.value === 'default')?.resolvedModel;
      if (request.sessionId && (!request.model || request.model === 'default') && !model) throw new Error('models_unavailable');
      if (model) {
        if (session.modelConfigId) await rpc.request('session/set_config_option', { sessionId, configId: session.modelConfigId, value: model });
        else await rpc.request('session/set_model', { sessionId, modelId: model });
        onEvent({ type: 'model.effective', payload: { model } });
      }
      // ACP exposes native rules, not Claude's classifier. All requested decisions stay manual.
      onEvent({ type: 'approval.mode', payload: { mode: 'ask', nativeMode: 'acp' } });
      prompting = true;
      void rpc.request('session/prompt', { sessionId, prompt: [{ type: 'text', text: request.prompt }] }, 0).then(result => {
        const stopReason = acpStopReason(result);
        if (stopReason === 'cancelled') cancelled = true;
        if (['end_turn', 'cancelled'].includes(stopReason)) finish();
        else finish(new Error('opencode_run_failed'));
      }).catch(error => finish(error));
      return { done, interrupt };
    } catch (error) { finish(error instanceof Error ? error : new Error('opencode_run_failed')); await rpc.exited; throw error; }
  }
}
