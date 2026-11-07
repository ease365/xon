import { tmpdir } from 'node:os';
import { RpcProcess } from '../rpc-process.js';
import { wireList, wireObject, wireText } from '../native-wire.js';
import { codexModels, codexThread } from './wire.js';
import { CodexHistory } from './history.js';
import { openCliNarrator } from '../narrator.js';
import type { AgentAdapter, AgentEvent, Decision, ProviderModel, Provider, RunRequest, ToolRequest } from '../../domain/types.js';

export class CodexAdapter implements AgentAdapter {
  constructor(private binary: string) {}
  historyReader() { return new CodexHistory(this.binary); }
  openNarrator(model: string, signal: AbortSignal, _provider?: Provider, instructions?: string) { return openCliNarrator('codex',this.binary,model,signal,instructions); }
  private async connect(cwd: string, signal?: AbortSignal) {
    const rpc = new RpcProcess(this.binary, ['app-server'], cwd, false, signal);
    try {
      await rpc.request('initialize', { clientInfo: { name: 'xon', title: 'Xon', version: '0.1.0' }, capabilities: { experimentalApi: true } });
      rpc.send({ method: 'initialized', params: {} });
      return rpc;
    } catch (error) { rpc.close(); await rpc.exited; throw error; }
  }
  async listModels(): Promise<ProviderModel[]> {
    const rpc = await this.connect(tmpdir());
    try {
      const models: ProviderModel[] = []; let cursor: string | undefined;
      do {
        const response = codexModels(await rpc.request('model/list', { cursor, limit: 100 }));
        for (const model of response.models) {
          const entry = { value: model.model, displayName: model.displayName ?? model.model, description: typeof model.description === 'string' ? model.description : '', resolvedModel: model.model };
          if (model.isDefault) models.unshift({ ...entry, value: 'default', description: '跟随电脑配置' });
          models.push(entry);
        }
        cursor = response.nextCursor;
      } while (cursor && models.length < 1000);
      return models;
    } finally { rpc.close(); await rpc.exited; }
  }
  async start(request: RunRequest, onEvent: (event: AgentEvent) => void, onInteraction: (request: ToolRequest) => Promise<Decision>) {
    const rpc = await this.connect(request.cwd, request.signal);
    let threadId = '', turnId = '', cancelled = false, settled = false;
    let resolve!: (value: { cancelled: boolean }) => void, reject!: (error: Error) => void;
    const done = new Promise<{ cancelled: boolean }>((yes, no) => { resolve = yes; reject = no; });
    // A setup failure may occur before the caller receives the handle.
    void done.catch(() => {});
    const finish = (error?: Error) => {
      if (settled) return; settled = true;
      rpc.close();
      void rpc.exited.then(() => { if (error && !cancelled) reject(error); else resolve({ cancelled }); });
    };
    const tools = new Map<string, Record<string, unknown>>();
    rpc.onFailure = error => finish(error);
    rpc.onMessage = message => {
      if (settled) return;
      const p = wireObject(message.params ?? {});
      if (p.threadId && p.threadId !== threadId) {
        if (message.id !== undefined) rpc.send({ id: message.id, error: { code: -32602, message: 'Thread mismatch' } });
        return;
      }
      if (message.id !== undefined && message.method) {
        void (async () => {
          if (message.method === 'item/tool/requestUserInput') {
            const questions = wireList(p.questions).map(value => {
              const q = wireObject(value);
              return { id: wireText(q.id), question: wireText(q.question), options: wireList(q.options ?? []) };
            });
            const decision = await onInteraction({
              toolUseId: wireText(p.itemId), toolName: 'AskUserQuestion',
              input: { questions: questions.map(({ question, options }) => ({ question, options })) },
            });
            if (!decision.allow) { rpc.send({ id: message.id, result: { answers: {} } }); interrupt(); return; }
            rpc.send({ id: message.id, result: { answers: Object.fromEntries(questions.map(q => [q.id, { answers: [decision.answers?.[q.question] ?? ''] }])) } });
          } else if (message.method === 'item/commandExecution/requestApproval' || message.method === 'item/fileChange/requestApproval') {
            const itemId = wireText(p.itemId);
            const decision = await onInteraction({ toolUseId: wireText(p.approvalId ?? itemId), toolName: message.method.includes('commandExecution') ? 'Bash' : 'Edit', input: { ...tools.get(itemId), command: p.command ?? tools.get(itemId)?.command, cwd: p.cwd, reason: p.reason, path: p.grantRoot } });
            rpc.send({ id: message.id, result: { decision: decision.allow ? 'accept' : 'decline' } });
          } else {
            // Unsupported native interactions never receive implicit consent.
            rpc.send({ id: message.id, error: { code: -32601, message: 'Unsupported interaction' } });
            finish(new Error('agent_interaction_unsupported'));
          }
        })().catch(() => finish(new Error('agent_interaction_failed')));
        return;
      }
      if (p.turnId && turnId && p.turnId !== turnId) return;
      if (message.method === 'item/reasoning/summaryTextDelta') onEvent({ type: 'reasoning.delta', payload: { messageId: wireText(p.itemId), blockIndex: typeof p.summaryIndex === 'number' ? p.summaryIndex : 0, text: wireText(p.delta) } });
      if (message.method === 'item/agentMessage/delta') onEvent({ type: 'message.delta', payload: { messageId: wireText(p.itemId), text: wireText(p.delta) } });
      if (message.method === 'item/started' || message.method === 'item/completed') {
        const item = wireObject(p.item);
        const itemType = wireText(item.type);
        if (item.type === 'reasoning' && message.method === 'item/completed') {
          for (const [blockIndex, text] of wireList(item.summary ?? []).entries()) {
            if (typeof text === 'string') onEvent({ type: 'reasoning.completed', payload: { messageId: wireText(item.id), blockIndex, text } });
          }
        }
        if (item.type === 'agentMessage' && message.method === 'item/completed') onEvent({ type: 'message.completed', payload: { messageId: wireText(item.id), text: wireText(item.text) } });
        if (['commandExecution', 'fileChange', 'mcpToolCall', 'webSearch'].includes(itemType)) {
          const itemId = wireText(item.id);
          if (message.method === 'item/started') tools.set(itemId, { command: item.command, changes: item.changes, tool: item.tool });
          else tools.delete(itemId);
          onEvent(message.method === 'item/started' ? { type: 'tool.started', payload: { toolUseId: itemId, toolName: itemType, input: { command: item.command, changes: item.changes, tool: item.tool } } } : { type: 'tool.completed', payload: { toolUseId: itemId, content: item.aggregatedOutput ?? item.result ?? '', isError: item.status === 'failed' } });
        }
      }
      if (message.method === 'turn/completed') {
        const status = wireText(wireObject(p.turn).status);
        if (status === 'interrupted') { cancelled = true; finish(); }
        else if (status === 'completed') finish();
        else finish(new Error('codex_run_failed'));
      }
    };
    const interrupt = () => {
      if (settled || cancelled) return; cancelled = true;
      if (threadId && turnId) void rpc.request('turn/interrupt', { threadId, turnId }, 5000).catch(() => {}).finally(() => finish());
      else finish();
    };
    try {
      const mode = request.approvalMode ?? 'ask';
      let model = request.model && request.model !== 'default' ? request.model : null;
      if (request.sessionId && !model) {
        const catalog = codexModels(await rpc.request('model/list', { limit: 100 }));
        model = catalog.models.find(entry => entry.isDefault)?.model ?? null;
        if (!model) throw new Error('models_unavailable');
      }
      const response = codexThread(await rpc.request(request.sessionId ? 'thread/resume' : 'thread/start', {
        ...(request.sessionId ? { threadId: request.sessionId } : {}), cwd: request.cwd,
        model,
        approvalPolicy: mode === 'full' ? 'never' : mode === 'assist' ? 'on-request' : 'untrusted',
        sandbox: mode === 'full' ? 'danger-full-access' : 'workspace-write',
      }));
      threadId = response.id;
      if (!threadId || (request.sessionId && threadId !== request.sessionId)) throw new Error('session_mismatch');
      onEvent({ type: 'session.bound', payload: { sessionId: threadId } });
      if (typeof response.model === 'string') onEvent({ type: 'model.effective', payload: { model: response.model } });
      const nativeMode = response.approvalPolicy ?? (mode === 'full' ? 'never' : mode === 'assist' ? 'on-request' : 'untrusted');
      if (mode !== 'full' && (nativeMode === 'never' || response.sandboxType === 'dangerFullAccess')) throw new Error('agent_permission_mismatch');
      const effectiveMode = nativeMode === 'untrusted' ? 'ask' : mode === 'full' && nativeMode === 'never' ? 'full' : 'assist';
      onEvent({ type: 'approval.mode', payload: { mode: effectiveMode, nativeMode } });
      const started = await rpc.request('turn/start', { threadId, input: [{ type: 'text', text: request.prompt }] });
      turnId = wireText(wireObject(wireObject(started).turn).id);
      if (!turnId) throw new Error('invalid_cli_output');
      return { done, interrupt };
    } catch (error) { finish(error instanceof Error ? error : new Error('codex_run_failed')); await rpc.exited; throw error; }
  }
}
