import { randomBytes } from 'node:crypto';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { PiSession, piIsolation, readPiModel } from './session.js';
import { PiHistory } from './history.js';
import { wireList, wireObject, wireText } from '../native-wire.js';
import { piTools, piToolInput } from './tools.js';
import { xonInstructions } from '../narrator.js';
import type { AgentAdapter, AgentEvent, Decision, NarratorSession, ProviderModel, Provider, RunRequest, ToolRequest } from '../../domain/types.js';

const gate = fileURLToPath(new URL('./permission-gate.mjs', import.meta.url));

export class PiAdapter implements AgentAdapter {
  constructor(private binary: string) {}
  historyReader() { return new PiHistory(); }
  listModels() { return this.models(); }
  private async models(signal?: AbortSignal): Promise<ProviderModel[]> {
    const session = new PiSession(this.binary, [...piIsolation, '--no-session', '--no-tools', '--no-skills', '--no-prompt-templates', '--no-context-files'], tmpdir(), undefined, signal);
    try {
      const state = wireObject(await session.rpc.request('get_state', {}));
      const catalog = wireObject(await session.rpc.request('get_available_models', {}));
      const models: ProviderModel[] = [];
      const current = readPiModel(state.model);
      if (current) models.push({ value: 'default', displayName: current.name, resolvedModel: current.value, description: '跟随电脑配置' });
      for (const raw of wireList(catalog.models ?? [])) {
        const model = readPiModel(raw);
        if (model) models.push({ value: model.value, displayName: model.name, description: model.provider, resolvedModel: model.value });
      }
      return models;
    } finally { await session.close(); }
  }
  async start(request: RunRequest, onEvent: (event: AgentEvent) => void, onInteraction: (request: ToolRequest) => Promise<Decision>) {
    // Pi has no native auto classifier or sandbox. Expose manual decisions only.
    if (request.approvalMode && request.approvalMode !== 'ask') throw new Error('approval_mode_unavailable');
    request.signal?.throwIfAborted();
    const token = randomBytes(24).toString('hex');
    const session = new PiSession(this.binary, [...piIsolation, '--extension', gate, '--tools', Object.keys(piTools).join(','),
      ...(request.sessionId ? ['--session', request.sessionId] : [])], request.cwd, token);
    let cancelled = false, finished = false;
    const interrupt = () => { if (finished || cancelled) return; cancelled = true; void session.close(); };
    request.signal?.addEventListener('abort', interrupt, { once: true });
    if (request.signal?.aborted) interrupt();
    const close = async () => {
      await session.close(); finished = true;
      request.signal?.removeEventListener('abort', interrupt);
    };
    session.interaction = message => {
      if (message.method !== 'confirm' || message.title !== `xon-tool:${token}`) {
        session.rpc.send({ type: 'extension_ui_response', id: message.id, cancelled: true });
        void session.close(); return;
      }
      void (async () => {
        const tool = wireObject(JSON.parse(wireText(message.message)));
        const name = wireText(tool.toolName);
        if (!Object.hasOwn(piTools, name)) throw new Error('agent_interaction_unsupported');
        const decision = await onInteraction({
          toolUseId: wireText(tool.toolUseId),
          toolName: piTools[name]!,
          input: piToolInput(wireObject(tool.input)),
        });
        if (!cancelled && !finished) session.rpc.send({ type: 'extension_ui_response', id: message.id, confirmed: decision.allow === true });
      })().catch(() => { void session.close(); });
    };
    try {
      const state = wireObject(await session.rpc.request('get_state', {}));
      if (!session.gateReady) throw new Error('pi_permission_bridge_unavailable');
      if (typeof state.sessionId !== 'string' || !state.sessionId) throw new Error('invalid_cli_output');
      if (request.sessionId && state.sessionId !== request.sessionId) throw new Error('session_mismatch');
      // Resolve default before loading resumed settings can leak a prior model.
      // Pi loads the session's model on --session; query an ephemeral fresh CLI
      // when the user explicitly chooses the current computer default.
      const wanted = request.model && request.model !== 'default' ? request.model : request.sessionId ? (await this.models(request.signal)).find(m => m.value === 'default')?.resolvedModel : readPiModel(state.model)?.value;
      if (!wanted) throw new Error('models_unavailable');
      const slash = wanted.indexOf('/');
      if (slash < 1) throw new Error('models_unavailable');
      const selected = await session.rpc.request('set_model', { provider: wanted.slice(0, slash), modelId: wanted.slice(slash + 1) });
      if (readPiModel(selected)?.value !== wanted) throw new Error('models_unavailable');
      if (cancelled) throw new Error('agent_process_closed');
      onEvent({ type: 'session.bound', payload: { sessionId: state.sessionId } });
      onEvent({ type: 'model.effective', payload: { model: wanted } });
      onEvent({ type: 'approval.mode', payload: { mode: 'ask', nativeMode: 'xon-pi-tool-gate' } });
      const done = (async () => {
        try { await session.prompt(request.prompt, onEvent); return { cancelled }; }
        catch (error) { if (cancelled) return { cancelled: true }; throw error; }
        finally { await close(); }
      })();
      void done.catch(() => {});
      return { done, interrupt };
    } catch (error) { await close(); throw error; }
  }
  async openNarrator(model: string, signal: AbortSignal, _provider?: Provider, instructions = xonInstructions): Promise<NarratorSession> {
    signal.throwIfAborted();
    const cwd = await mkdtemp(join(tmpdir(), 'xon-pi-narrator-'));
    const session = new PiSession(this.binary, [...piIsolation, '--no-session', '--no-tools', '--no-skills', '--no-prompt-templates', '--no-context-files', ...(model === 'default' ? [] : ['--model', model]), '--system-prompt', instructions], cwd);
    let closing: Promise<void> | undefined;
    const close = () => closing ??= (async () => { signal.removeEventListener('abort', abort); await session.close(); await rm(cwd, { recursive: true, force: true }); })();
    const abort = () => { void close(); };
    signal.addEventListener('abort', abort, { once: true });
    try {
      if (signal.aborted) throw new Error('narration_provider_failed');
      const state = wireObject(await session.rpc.request('get_state', {}));
      if (model !== 'default' && readPiModel(state.model)?.value !== model) throw new Error('narration_provider_failed');
      return { close, generate: async (prompt, onText) => {
        const timer = setTimeout(abort, 60000);
        const streamed = new Map<string, string>();
        try { await session.prompt(prompt, event => {
          const id = String(event.payload.messageId), text = String(event.payload.text ?? '');
          if (event.type === 'message.delta') { streamed.set(id, (streamed.get(id) ?? '') + text); onText(text); }
          else if (event.type === 'message.completed') {
            const prior = streamed.get(id) ?? '';
            if (!text.startsWith(prior)) throw new Error('narration_provider_failed');
            if (text.length > prior.length) onText(text.slice(prior.length));
          }
        }); }
        catch { await close(); throw new Error('narration_provider_failed'); }
        finally { clearTimeout(timer); }
      } };
    } catch { await close(); throw new Error('narration_provider_failed'); }
  }
}
