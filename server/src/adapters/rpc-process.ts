import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';

import { wireObject } from './native-wire.js';

type Message = Record<string, unknown> & { id?: string | number; method?: string };
function decodeMessage(value: unknown): Message {
  const message = wireObject(value);
  const { id, method } = message;
  if (id != null && typeof id !== 'number' && typeof id !== 'string') throw new Error('invalid_cli_output');
  if (method != null && typeof method !== 'string') throw new Error('invalid_cli_output');
  return { ...message, id: id ?? undefined, method: method ?? undefined };
}
/** Private stdio transport. Never expose native errors, stderr or account metadata. */
export class RpcProcess {
  readonly child: ChildProcessWithoutNullStreams;
  readonly exited: Promise<void>;
  private resolveExit!: () => void;
  private nextId = 0;
  private pending = new Map<number, { resolve: (value: unknown) => void; reject: (error: Error) => void; timer?: NodeJS.Timeout }>();
  private buffer = '';
  private closed = false;
  private killTimer?: NodeJS.Timeout;
  private termTimer?: NodeJS.Timeout;
  onMessage: (message: Message) => void = message => {
    if (message.id !== undefined && message.method) this.send({ id: message.id, error: { code: -32601, message: 'Unsupported interaction' } });
  };
  onFailure: (error: Error) => void = () => {};
  constructor(binary: string, args: string[], cwd: string, private jsonrpc: boolean | 'pi' = false, signal?: AbortSignal, env: NodeJS.ProcessEnv = process.env) {
    this.exited = new Promise(resolve => { this.resolveExit = resolve; });
    this.child = spawn(binary, args, { cwd, detached: true, stdio: ['pipe', 'pipe', 'pipe'], env });
    this.child.stderr.resume();
    this.child.stdin.on('error', () => {});
    this.child.stdout.setEncoding('utf8');
    this.child.stdout.on('data', (chunk: string) => {
      this.buffer += chunk;
      if (this.buffer.length > 8_000_000) { this.fail(); return; }
      let end: number;
      while ((end = this.buffer.indexOf('\n')) >= 0) {
        const line = this.buffer.slice(0, end); this.buffer = this.buffer.slice(end + 1);
        if (!line.trim()) continue;
        try {
          const message = decodeMessage(JSON.parse(line));
          const piResponse = this.jsonrpc === 'pi' && message.type === 'response' && typeof message.id === 'string' && /^[1-9][0-9]*$/.test(message.id);
          if (piResponse || (this.jsonrpc !== 'pi' && !message.method && typeof message.id === 'number')) {
            const id = Number(message.id);
            const waiter = this.pending.get(id);
            if (waiter) {
              this.pending.delete(id); clearTimeout(waiter.timer);
              if (piResponse ? message.success !== true : message.error) {
                const loginRequired = this.jsonrpc === true &&
                  typeof message.error === 'object' && message.error !== null &&
                  (message.error as Record<string, unknown>).code === -32000;
                waiter.reject(new Error(loginRequired ? 'agent_login_required' : 'agent_request_failed'));
              } else {
                waiter.resolve(piResponse ? message.data : message.result);
              }
            }
          } else this.onMessage(message);
        } catch { this.fail(); return; }
      }
    });
    const abort = () => this.fail();
    if (signal?.aborted) this.close();
    else signal?.addEventListener('abort', abort, { once: true });
    this.child.on('error', () => this.fail());
    this.child.on('close', () => {
      if (!this.closed) this.fail();
      clearTimeout(this.termTimer); clearTimeout(this.killTimer);
      signal?.removeEventListener('abort', abort);
      this.resolveExit();
    });
  }
  send(message: Message) {
    if (this.closed) return;
    this.child.stdin.write(JSON.stringify({ ...(this.jsonrpc === true ? { jsonrpc: '2.0' } : {}), ...message }) + '\n');
  }
  request(method: string, params: unknown, timeoutMs = 30000): Promise<unknown> {
    if (this.closed) return Promise.reject(new Error('agent_process_closed'));
    return new Promise((resolve, reject) => {
      const id = ++this.nextId;
      const timer = timeoutMs ? setTimeout(() => { this.pending.delete(id); reject(new Error('agent_request_timeout')); }, timeoutMs) : undefined;
      this.pending.set(id, { resolve, reject, timer });
      this.send(this.jsonrpc === 'pi' ? { id: String(id), type: method, ...(params as object) } : { id, method, params });
    });
  }
  private fail() {
    if (this.closed) return;
    const error = new Error('agent_protocol_failed');
    try { this.onFailure(error); } finally { this.close(); }
  }
  private signal(signal: NodeJS.Signals) {
    if (!this.child.pid) return;
    try { process.kill(-this.child.pid, signal); } catch { /* Already exited. */ }
  }
  close() {
    if (this.closed) return;
    this.closed = true;
    for (const waiter of this.pending.values()) { clearTimeout(waiter.timer); waiter.reject(new Error('agent_process_closed')); }
    this.pending.clear();
    this.signal('SIGINT');
    this.termTimer = setTimeout(() => this.signal('SIGTERM'), 4000);
    this.killTimer = setTimeout(() => this.signal('SIGKILL'), 8000);
    this.termTimer.unref(); this.killTimer.unref();
  }
}
