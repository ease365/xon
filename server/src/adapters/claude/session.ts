import { randomUUID } from 'node:crypto';
import type { AgentEvent, AgentHandle, ApprovalMode, Decision, RunRequest, ToolRequest } from '../../domain/types.js';
import { wireObject, wireText } from '../native-wire.js';
import { ClaudeNormalizer } from './normalize.js';
import { ruleText } from './permissions.js';
import { ClaudePermissionBridge } from './permission-bridge.js';
import { ClaudeControlChannel, nativeModes } from './control-channel.js';
import { ClaudeRunProcess } from './run-process.js';
import { ClaudeBackgroundProgress } from './background-progress.js';

type Emit = (event: AgentEvent) => void;
type Turn = { uuid: string; started: number; emit: Emit; interact: (request: ToolRequest) => Promise<Decision>;
  resolve: (value: { cancelled: boolean }) => void; reject: (error: Error) => void; normalizer: ClaudeNormalizer;
  control: ClaudeControlChannel; accepting: boolean; cancelled: boolean };

// One native session owns its background processes and accepts sequential user
// turns. A result ends a turn; closing stdin ends the native session itself.
export class ClaudeSession {
  sessionId: string | null;
  private lifecycle!: ClaudeRunProcess;
  private bridge: ClaudePermissionBridge;
  private active?: Turn;
  private turns: { uuid: string; started: number; emit: Emit }[] = [];
  private background = new ClaudeBackgroundProgress();
  private pending = new Map<string, { resolve(): void; reject(error: Error): void; timer: NodeJS.Timeout }>();
  private buffer = '';
  private closing = false;
  private parseFailed = false;
  private echoed = false;
  private mode: ApprovalMode;
  private model: string;
  private lastEmit: Emit;
  private stderrCategories = new Set<string>();
  private lastResult?: Record<string, unknown>;
  readonly scope?: string;
  readonly cwd: string;
  private constructor(private binary: string, request: RunRequest, emit: Emit,
    private bound: (session: ClaudeSession) => void, private exited: (session: ClaudeSession) => void) {
    this.scope = request.scope; this.cwd = request.cwd; this.sessionId = request.sessionId;
    this.mode = request.approvalMode ?? 'ask'; this.model = request.model ?? 'default'; this.lastEmit = emit;
    this.bridge = new ClaudePermissionBridge(event => this.telemetry(event), request => this.active?.interact(request) ?? Promise.resolve({ allow: false }), () => !!this.active?.accepting && !this.active.cancelled, at => this.telemetryOwner(at)?.uuid);
  }
  static async create(binary: string, request: RunRequest, emit: Emit, bound: (session: ClaudeSession) => void, exited: (session: ClaudeSession) => void) {
    const session = new ClaudeSession(binary, request, emit, bound, exited);
    await session.open(request);
    return session;
  }
  get available() { return !this.closing && this.lifecycle.child.exitCode === null && !this.lifecycle.cancelled; }
  get backgroundStatus() { return { count: this.background.count, state: this.background.count ? 'running' as const : 'none' as const, tasks: this.background.details }; }
  get closed() { return this.lifecycle.closed; }
  private write(value: unknown) { this.lifecycle.child.stdin.write(JSON.stringify(value) + '\n'); }
  private emit(emit: Emit, event: AgentEvent) {
    try { emit(event); } catch {
      if (this.active?.emit === emit) this.fail('event_processing');
      // A deleted historical run must not crash a newer turn or the Server.
    }
  }
  private telemetry(event: AgentEvent) {
    const owner = this.telemetryOwner(event.payload.at);
    if (owner) this.emit(owner.emit, event);
  }
  private telemetryOwner(value: unknown) {
    const at = Date.parse(String(value ?? ''));
    return Number.isFinite(at) ? this.turns.findLast(turn => turn.started <= at) : this.turns.at(-1);
  }
  private async open(request: RunRequest) {
    await this.bridge.listen();
    const args = ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--include-partial-messages',
      '--permission-mode', nativeModes[this.mode], '--allow-dangerously-skip-permissions', '--strict-mcp-config', '--setting-sources', '',
      '--mcp-config', JSON.stringify(this.bridge.mcpConfig()), '--permission-prompt-tool', 'mcp__xon__approve',
      '--settings', JSON.stringify(this.bridge.settings()), '--tools', 'Read,Glob,Grep,Write,Edit,Bash,AskUserQuestion', '--model', this.model];
    if (request.permissionRules?.length) args.push('--allowedTools', ...new Set(request.permissionRules.map(ruleText)));
    if (request.sessionId) args.push('--resume', request.sessionId);
    try { this.lifecycle = new ClaudeRunProcess(this.binary, args, request.cwd, { ...process.env, ...this.bridge.environment() }); }
    catch (error) { this.bridge.close(); throw error; }
    const child = this.lifecycle.child;
    child.stdin.on('error', () => {});
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk: string) => {
      if (this.parseFailed) return;
      this.buffer += chunk;
      if (Buffer.byteLength(this.buffer) > 8_000_000) { this.fail('stdout_limit'); return; }
      let end;
      while ((end = this.buffer.indexOf('\n')) !== -1) {
        const line = this.buffer.slice(0, end); this.buffer = this.buffer.slice(end + 1); this.consume(line);
      }
    });
    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (chunk: string) => {
      for (const [category, pattern] of [
        ['network', /ECONNRESET|ECONNREFUSED|ENOTFOUND|fetch failed/i], ['timeout', /timeout|timed out/i],
        ['rate_limit', /rate.?limit|too many requests/i], ['authentication', /unauthorized|authentication|invalid.api.key/i],
        ['broken_pipe', /EPIPE|broken pipe/i], ['context_limit', /context.{0,20}(limit|length)|max.tokens/i],
      ] as const) if (pattern.test(chunk)) this.stderrCategories.add(category);
    });
    void this.lifecycle.closed.then(([code, signal]) => this.onClosed(code, signal), () => this.onClosed(null, null));
  }
  async start(request: RunRequest, emit: Emit, interact: Turn['interact']): Promise<AgentHandle> {
    if (!this.available || this.active || request.cwd !== this.cwd || request.scope !== this.scope) throw new Error('agent_session_busy');
    let resolve!: Turn['resolve'], reject!: Turn['reject'];
    const done = new Promise<{ cancelled: boolean }>((yes, no) => { resolve = yes; reject = no; });
    // Attach a rejection observer during asynchronous model/mode configuration.
    void done.catch(() => {});
    const turn: Turn = { uuid: randomUUID(), started: Date.now(), emit, interact, resolve, reject, normalizer: new ClaudeNormalizer(),
      accepting: !this.echoed, cancelled: false,
      control: new ClaudeControlChannel(request.approvalMode ?? 'ask', value => this.write(value), () => this.active === turn && this.available, emit) };
    this.active = turn; this.lastEmit = emit; this.turns.push({ uuid: turn.uuid, started: turn.started, emit });
    // Keep a bounded handoff window for delayed native OTel batches.
    this.turns = this.turns.slice(-8);
    this.bridge.startTurn(new Set(this.turns.map(value => value.uuid)));
    this.lastResult = undefined; this.stderrCategories.clear();
    try {
      if ((request.approvalMode ?? 'ask') !== this.mode) {
        await turn.control.setApprovalMode(request.approvalMode ?? 'ask'); this.mode = request.approvalMode ?? 'ask';
      }
      if ((request.model ?? 'default') !== this.model) {
        await this.control({ subtype: 'set_model', model: request.model ?? 'default' }); this.model = request.model ?? 'default';
      }
      this.emit(emit, { type: 'session.background', payload: this.backgroundStatus });
      this.write({ type: 'user', uuid: turn.uuid, message: { role: 'user', content: request.prompt }, parent_tool_use_id: null, session_id: this.sessionId ?? '' });
    } catch {
      this.active = undefined; turn.control.close(); this.lifecycle.interrupt();
      throw new Error('agent_request_failed');
    }
    return { done, interrupt: () => {
      if (this.active !== turn) return;
      turn.cancelled = true; this.closing = true; this.lifecycle.interrupt();
    }, setApprovalMode: async mode => {
      await turn.control.setApprovalMode(mode); this.mode = mode;
    } };
  }
  private control(request: Record<string, unknown>): Promise<void> {
    return new Promise((resolve, reject) => {
      const id = randomUUID();
      const timer = setTimeout(() => { this.pending.delete(id); reject(new Error('agent_request_timeout')); }, 12000);
      this.pending.set(id, { resolve, reject, timer }); this.write({ type: 'control_request', request_id: id, request });
    });
  }
  private consume(line: string) {
    if (!line.trim() || this.parseFailed) return;
    let value: Record<string, unknown>;
    try { value = wireObject(JSON.parse(line)); } catch { this.fail('stdout_json'); return; }
    try {
      if (value.type === 'control_response') {
        const response = wireObject(value.response);
        const id = wireText(response.request_id);
        const pending = this.pending.get(id);
        if (pending) {
          clearTimeout(pending.timer); this.pending.delete(id);
          if (response.subtype === 'success') pending.resolve(); else pending.reject(new Error('agent_request_failed'));
          return;
        }
      }
      const turn = this.active;
      if (turn?.control.consume(value)) return;
      const before = this.background.fingerprint;
      const progress = this.background.consume(value);
      if (before !== this.background.fingerprint) this.emit(this.lastEmit, { type: 'session.background', payload: this.backgroundStatus });
      if (value.type === 'system' && value.subtype === 'init' && typeof value.session_id === 'string') {
        if (this.sessionId && this.sessionId !== value.session_id) throw new Error('session_mismatch');
        this.sessionId = value.session_id; this.bound(this);
        if (turn) {
          this.emit(turn.emit, { type: 'session.bound', payload: { sessionId: this.sessionId } });
          if (typeof value.model === 'string') this.emit(turn.emit, { type: 'model.effective', payload: { model: value.model, requestedModel: this.model } });
        }
      }
      if (!turn || value.parent_tool_use_id) {
        if (!turn && this.background.count === 0) this.endInput();
        return;
      }
      const echoes = Array.isArray(value.user_message_uuids) ? value.user_message_uuids : [value.user_message_uuid];
      const matched = echoes.includes(turn.uuid);
      const foreign = typeof value.user_message_uuid === 'string' && !matched;
      if (matched) { turn.accepting = true; this.echoed = true; }
      if (foreign || (!matched && wireObject(value.origin ?? {}).kind === 'task-notification')) return;
      if (turn.accepting) {
        for (const event of turn.normalizer.consume(value)) {
          if (event.type === 'tool.completed') this.bridge.completeTool(event.payload.toolUseId);
          this.emit(turn.emit, event);
        }
        for (const event of progress) this.emit(turn.emit, event);
      }
      if (value.type === 'result' && (matched || (!this.echoed && !value.origin))) this.finish(turn, value);
    } catch { this.fail('event_processing'); }
  }
  private finish(turn: Turn, result: Record<string, unknown>) {
    this.lastResult = result; turn.control.close(); this.active = undefined;
    this.emit(turn.emit, { type: 'run.diagnostic', payload: { stage: 'turn_result', resultReceived: true, resultError: result.is_error === true,
      resultSubtype: typeof result.subtype === 'string' && /^[a-z_]+$/.test(result.subtype) ? result.subtype : null } });
    if (turn.cancelled) turn.resolve({ cancelled: true });
    else if (result.is_error === true || result.subtype !== 'success') {
      turn.reject(new Error(result.subtype === 'error_max_budget_usd' ? 'claude_budget_exceeded' : result.subtype === 'error_max_turns' ? 'claude_turn_limit_exceeded' : 'claude_run_failed'));
    } else {
      if (result.usage) this.emit(turn.emit, { type: 'run.usage', payload: { usage: result.usage } });
      turn.resolve({ cancelled: false });
    }
    if (turn.cancelled || result.is_error || result.subtype !== 'success') void this.shutdown();
    else if (this.background.count === 0) this.endInput();
  }
  private endInput() {
    if (this.closing) return;
    this.closing = true; this.lifecycle.finishInput();
  }
  private fail(stage: string) {
    if (this.parseFailed) return;
    this.parseFailed = true; this.closing = true;
    this.emit(this.lastEmit, { type: 'run.diagnostic', payload: { stage } });
    this.lifecycle.signal('SIGTERM');
  }
  private onClosed(code: unknown, signal: unknown) {
    this.consume(this.buffer); this.buffer = '';
    this.emit(this.lastEmit, { type: 'run.diagnostic', payload: { stage: 'process_closed', exitCode: code, exitSignal: signal,
      cancelled: this.lifecycle.cancelled, parseFailed: this.parseFailed, resultReceived: !!this.lastResult, resultError: this.lastResult ? this.lastResult.is_error === true : null,
      resultSubtype: typeof this.lastResult?.subtype === 'string' && /^[a-z_]+$/.test(this.lastResult.subtype) ? this.lastResult.subtype : null, stderrCategories: [...this.stderrCategories] } });
    const turn = this.active; this.active = undefined;
    if (turn) {
      turn.control.close();
      if (turn.cancelled || this.lifecycle.cancelled) turn.resolve({ cancelled: true });
      else turn.reject(new Error(this.parseFailed ? 'invalid_cli_output' : 'claude_run_failed'));
    }
    this.emit(this.lastEmit, { type: 'session.background', payload: { ...this.backgroundStatus, state: this.background.count ? 'unknown' : 'none' } });
    for (const request of this.pending.values()) { clearTimeout(request.timer); request.reject(new Error('agent_request_failed')); }
    this.pending.clear(); this.lifecycle.dispose(); this.bridge.close(); this.exited(this);
  }
  async shutdown() {
    if (this.lifecycle.child.exitCode !== null) return;
    // Native stop_task reaches detached background process groups too.
    await Promise.allSettled(this.background.taskIds.map(task_id => this.control({ subtype: 'stop_task', task_id })));
    this.closing = true; this.lifecycle.child.stdin.end(); this.lifecycle.interrupt();
    await this.lifecycle.closed.catch(() => {});
  }
}
