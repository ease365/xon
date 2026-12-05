import { randomUUID } from 'node:crypto';
import { RpcProcess } from '../rpc-process.js';
import { wireList, wireObject, wireText } from '../native-wire.js';
import { acpCapabilities, acpSession, acpStopReason } from './wire.js';
import type { AgentAdapter, AgentEvent, Decision, RunRequest, ToolRequest } from '../../domain/types.js';

const cancelledPermission = { outcome: { outcome: 'cancelled' } };

export abstract class AcpAdapter implements AgentAdapter {
  protected constructor(
    protected readonly binary: string,
    private readonly startArgs: string[],
    private readonly failureCode: string,
  ) {}
  protected abstract configureSession(
    rpc: RpcProcess,
    session: ReturnType<typeof acpSession>,
    sessionId: string,
    request: RunRequest,
  ): Promise<string | undefined>;

  protected async connect(cwd: string, signal?: AbortSignal) {
    const rpc = new RpcProcess(this.binary, this.startArgs, cwd, true, signal);
    try {
      const initialized = await rpc.request('initialize', { protocolVersion: 1, clientCapabilities: {}, clientInfo: { name: 'xon', version: '0.1.0' } });
      return { rpc, capabilities: acpCapabilities(initialized) };
    } catch (error) { rpc.close(); await rpc.exited; throw error; }
  }
  async start(request: RunRequest, onEvent: (event: AgentEvent) => void, onInteraction: (request: ToolRequest) => Promise<Decision>) {
    // During setup an abort closes stdio. During a turn the CLI first gets session/cancel.
    const setup = new AbortController();
    const abortSetup = () => setup.abort();
    if (request.signal?.aborted) abortSetup();
    else request.signal?.addEventListener('abort', abortSetup, { once: true });
    const { rpc, capabilities } = await this.connect(request.cwd, setup.signal).catch(error => {
      request.signal?.removeEventListener('abort', abortSetup);
      throw error;
    });
    let sessionId = '', prompting = false, cancelled = false, settled = false;
    let cancelTimer: NodeJS.Timeout | undefined;
    const permissions = new Set<string | number>();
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
      clearTimeout(cancelTimer);
      request.signal?.removeEventListener('abort', abortSetup);
      request.signal?.removeEventListener('abort', interrupt);
      try { completeMessage(); } catch { error ??= new Error('agent_output_failed'); }
      rpc.close();
      void rpc.exited.then(() => { if (error && !cancelled) reject(error); else resolve({ cancelled }); });
    };
    const interrupt = () => {
      if (settled || cancelled) return;
      cancelled = true;
      rpc.send({ method: 'session/cancel', params: { sessionId } });
      for (const id of permissions) rpc.send({ id, result: cancelledPermission });
      permissions.clear();
      cancelTimer = setTimeout(() => finish(), 1000);
    };
    rpc.onFailure = error => finish(error);
    rpc.onMessage = message => {
      if (settled) return;
      const p = wireObject(message.params ?? {});
      const id = message.id;
      if (id !== undefined && message.method) {
        if (!prompting || cancelled || p.sessionId !== sessionId) {
          rpc.send(message.method === 'session/request_permission'
            ? { id, result: cancelledPermission }
            : { id, error: { code: -32601, message: 'Unsupported interaction' } });
          if (!cancelled) finish(new Error('agent_interaction_unsupported'));
          return;
        }
        void (async () => {
          if (message.method !== 'session/request_permission') {
            rpc.send({ id, error: { code: -32601, message: 'Unsupported interaction' } });
            finish(new Error('agent_interaction_unsupported')); return;
          }
          const tool = wireObject(p.toolCall ?? {});
          const options = wireList(p.options ?? []).map(value => {
            const option = wireObject(value);
            return { kind: wireText(option.kind), optionId: wireText(option.optionId) };
          });
          const toolName = wireText(tool.title ?? tool.kind ?? 'ACP');
          if (toolName === 'AskUserQuestion' || permissions.has(id) ||
              options.some(option => !option.optionId) || new Set(options.map(option => option.optionId)).size !== options.length) {
            rpc.send({ id, result: cancelledPermission });
            finish(new Error('agent_interaction_unsupported'));
            return;
          }
          permissions.add(id);
          // ACP permissions only carry an approval outcome. Never answer a question through them.
          const raw = tool.rawInput;
          const input = raw && typeof raw === 'object' && !Array.isArray(raw) ? wireObject(raw) : raw == null ? {} : { value: raw };
          const decision = await onInteraction({ toolUseId: wireText(tool.toolCallId), toolName, input: { ...input, locations: tool.locations } });
          if (settled || cancelled || !permissions.delete(id)) return;
          const option = options.find(o => o.kind === (decision.allow ? 'allow_once' : 'reject_once'));
          rpc.send({ id, result: option ? { outcome: { outcome: 'selected', optionId: option.optionId } } : cancelledPermission });
        })().catch(() => finish(new Error('agent_interaction_failed')));
        return;
      }
      // Loading a session may replay old messages; Xon already owns its durable history.
      if (!prompting || cancelled || p.sessionId !== sessionId || message.method !== 'session/update') return;
      const update = wireObject(p.update);
      if (update.sessionUpdate === 'agent_message_chunk') {
        const content = wireObject(update.content);
        if (content.type !== 'text') return;
        const delta = wireText(content.text);
        text += delta;
        onEvent({ type: 'message.delta', payload: { messageId, text: delta } });
      } else if (update.sessionUpdate === 'tool_call') {
        completeMessage();
        onEvent({ type: 'tool.started', payload: { toolUseId: wireText(update.toolCallId), toolName: wireText(update.title ?? update.kind ?? 'ACP'), input: update.rawInput ?? {} } });
      } else if (update.sessionUpdate === 'tool_call_update' && (update.status === 'completed' || update.status === 'failed')) {
        onEvent({ type: 'tool.completed', payload: { toolUseId: wireText(update.toolCallId), content: update.rawOutput ?? update.content ?? '', isError: update.status === 'failed' } });
      }
      // Do not store agent_thought_chunk: ACP does not promise it is a public summary.
    };
    try {
      if (request.sessionId && !capabilities.loadSession) throw new Error('agent_resume_unavailable');
      const session = acpSession(await rpc.request(request.sessionId ? 'session/load' : 'session/new', { cwd: request.cwd, mcpServers: [], ...(request.sessionId ? { sessionId: request.sessionId } : {}) }));
      sessionId = session.sessionId ?? request.sessionId ?? '';
      if (!sessionId || (request.sessionId && sessionId !== request.sessionId)) throw new Error('session_mismatch');
      if (settled) throw new Error('agent_protocol_failed');
      onEvent({ type: 'session.bound', payload: { sessionId } });
      const model = await this.configureSession(rpc, session, sessionId, { ...request, signal: setup.signal });
      if (settled || setup.signal.aborted) throw new Error('agent_process_closed');
      if (model) onEvent({ type: 'model.effective', payload: { model } });
      // ACP exposes native rules, not Claude's classifier. All requested decisions stay manual.
      onEvent({ type: 'approval.mode', payload: { mode: 'ask', nativeMode: 'acp' } });
      prompting = true;
      request.signal?.removeEventListener('abort', abortSetup);
      request.signal?.addEventListener('abort', interrupt, { once: true });
      void rpc.request('session/prompt', { sessionId, prompt: [{ type: 'text', text: request.prompt }] }, 0).then(result => {
        const stopReason = acpStopReason(result);
        if (stopReason === 'cancelled') cancelled = true;
        if (cancelled || (stopReason === 'end_turn' && !permissions.size)) finish();
        else finish(new Error(this.failureCode));
      }).catch(error => finish(error));
      return { done, interrupt };
    } catch (error) { finish(error instanceof Error ? error : new Error(this.failureCode)); await rpc.exited; throw error; }
  }
}
