import { setImmediate } from 'node:timers/promises';
import { mkdtemp, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { AgentAdapter, AgentEvent, Decision, RunRequest, ToolRequest, ApprovalMode } from '../src/domain/types.js';

export async function testWorkspace(t: { after(fn: () => Promise<void>): void }) {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'xon-workspace-')));
  t.after(() => rm(root, { recursive: true, force: true }));
  return root;
}

export async function until(check: () => boolean) {
  const end = Date.now() + 2000;
  while (!check()) { if (Date.now() > end) throw new Error('Condition timed out'); await setImmediate(); }
}
export class FakeAdapter implements AgentAdapter {
  generateTitle?: AgentAdapter['generateTitle'];
  listModels?: AgentAdapter['listModels'];
  calls: RunRequest[] = [];
  modes: ApprovalMode[] = [];
  modeError?: Error;
  modeFallback?: ApprovalMode;
  modeGate?: Promise<void>;
  emit!: (event: AgentEvent) => void;
  ask!: (request: ToolRequest) => Promise<Decision>;
  finish!: (value: { cancelled: boolean }) => void;
  async start(request: RunRequest, onEvent: (event: AgentEvent) => void, onInteraction: (request: ToolRequest) => Promise<Decision>) {
    this.calls.push(request); this.emit = onEvent; this.ask = onInteraction;
    const done = new Promise<{ cancelled: boolean }>(resolve => { this.finish = resolve; });
    return { done, interrupt: () => this.finish({ cancelled: true }), setApprovalMode: async (mode: ApprovalMode) => {
      await this.modeGate;
      if (this.modeError) throw this.modeError;
      this.modes.push(mode);
      onEvent({ type: 'approval.mode', payload: { mode: this.modeFallback ?? mode, requestedMode: mode } });
    } };
  }
}
