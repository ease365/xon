import { randomUUID } from 'node:crypto';
import { RpcProcess } from '../rpc-process.js';
import { piTools, piToolInput } from './tools.js';
import type { AgentEvent } from '../../domain/types.js';

export const piIsolation = ['--mode', 'rpc', '--offline', '--no-extensions', '--no-mcp', '--no-approve'];
export const piEnv = () => ({ ...process.env, PI_OFFLINE: '1', PI_TELEMETRY: '0' });
export const piModel = (model: any): string | undefined =>
  typeof model?.provider === 'string' && typeof model?.id === 'string' ? `${model.provider}/${model.id}` : undefined;

/** A single in-flight prompt. Native thinking/account/error payloads never leave this boundary. */
export class PiSession {
  readonly rpc: RpcProcess;
  gateReady = false;
  private active?: {
    resolve(): void; reject(error: Error): void; emit(event: AgentEvent): void;
    messageId: string; lastStop?: string; sawAssistant: boolean;
  };
  interaction: (message: any) => void = message => {
    this.rpc.send({ type: 'extension_ui_response', id: message.id, cancelled: true });
    this.fail(new Error('agent_interaction_unsupported'));
  };
  constructor(binary: string, args: string[], cwd: string, private token?: string, signal?: AbortSignal) {
    this.rpc = new RpcProcess(binary, args, cwd, 'pi', undefined, { ...piEnv(), ...(token ? { XON_PI_PERMISSION_TOKEN: token } : {}) });
    this.rpc.onFailure = error => this.fail(error);
    this.rpc.onMessage = message => {
      try { this.event(message); } catch { this.fail(new Error('invalid_cli_output')); }
    };
    const abort = () => this.fail(new Error('agent_process_closed'));
    if (signal?.aborted) abort();
    else signal?.addEventListener('abort', abort, { once: true });
    void this.rpc.exited.then(() => signal?.removeEventListener('abort', abort));
  }
  private fail(error: Error) {
    const active = this.active; this.active = undefined;
    active?.reject(error); this.rpc.close();
  }
  private event(message: any) {
    if (message.type === 'extension_ui_request') {
      if (message.method === 'setStatus' && message.statusKey === 'xon-permission-gate' && message.statusText === this.token) this.gateReady = true;
      else if (!['notify', 'setStatus', 'setWidget', 'setTitle', 'set_editor_text'].includes(message.method)) this.interaction(message);
      return;
    }
    if (message.type === 'extension_error') { this.fail(new Error('agent_protocol_failed')); return; }
    const active = this.active;
    if (!active) return;
    if (message.type === 'message_start' && message.message?.role === 'assistant') {
      active.messageId = randomUUID();
      active.lastStop = undefined;
      active.sawAssistant = false;
    }
    if (message.type === 'message_update') {
      const delta = message.assistantMessageEvent;
      if (delta?.type === 'text_delta' && typeof delta.delta === 'string') active.emit({ type: 'message.delta', payload: { messageId: active.messageId, text: delta.delta } });
    }
    if (message.type === 'message_end' && message.message?.role === 'assistant') {
      const m = message.message;
      active.sawAssistant = true; active.lastStop = m.stopReason;
      const text = (m.content ?? []).filter((block: any) => block.type === 'text' && typeof block.text === 'string').map((block: any) => block.text).join('');
      if (text) active.emit({ type: 'message.completed', payload: { messageId: active.messageId, text } });
    }
    if (message.type === 'tool_execution_start') active.emit({ type: 'tool.started', payload: {
      toolUseId: message.toolCallId, toolName: piTools[message.toolName] ?? message.toolName, input: piToolInput(message.args ?? {}),
    } });
    if (message.type === 'tool_execution_end') active.emit({ type: 'tool.completed', payload: {
      toolUseId: message.toolCallId, content: (message.result?.content ?? []).filter((b: any) => b.type === 'text').map((b: any) => b.text).join('\n'), isError: message.isError === true,
    } });
    // message_end, turn_end and agent_end can all precede retries/compaction.
    if (message.type === 'agent_settled') {
      this.active = undefined;
      if (message.aborted === true || !active.sawAssistant || active.lastStop !== 'stop') active.reject(new Error('pi_run_failed'));
      else active.resolve();
    }
  }
  async prompt(message: string, emit: (event: AgentEvent) => void) {
    if (this.active) throw new Error('agent_session_busy');
    let resolve!: () => void, reject!: (error: Error) => void;
    const done = new Promise<void>((yes, no) => { resolve = yes; reject = no; });
    void done.catch(() => {});
    const active = { resolve, reject, emit, messageId: randomUUID(), sawAssistant: false };
    this.active = active;
    try {
      const response = await this.rpc.request('prompt', { message });
      if (response?.disposition !== 'started') throw new Error('agent_request_failed');
      await done;
    } catch (error) { if (this.active === active) this.active = undefined; throw error; }
  }
  async close() {
    this.fail(new Error('agent_process_closed'));
    await this.rpc.exited;
  }
}
