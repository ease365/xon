import { realpath } from 'node:fs/promises';
import { setImmediate } from 'node:timers/promises';
import type { Store } from '../storage/store.js';
import { DomainError, workspaceProvider, type AgentAdapter, type Run, type Workspace } from '../domain/types.js';
import type { HistoryJob, HistoryReader, HistorySnapshot } from '../domain/history.js';

const safeReasons = new Set(['history_conflict', 'history_link_pending', 'history_changed', 'history_invalid', 'history_missing', 'history_busy', 'history_project_mismatch', 'history_unavailable', 'history_too_large', 'conversation_busy']);
export class HistorySyncService {
  private jobs = new Map<string, { abort: AbortController; done: Promise<void> }>();
  private locked = new Set<string>();
  private closing = false;
  constructor(private store: Store, private adapter: AgentAdapter, private workspace: (id: string) => Workspace, private assertAcceptingWork: () => void, private unlocked?: () => void) { store.history.recover(); }
  available(provider: import('../domain/types.js').Provider) { return this.adapter.canSyncHistory?.(provider) ?? !!this.adapter.historyReader; }
  private reader(workspace: Workspace) {
    if (!this.available(workspaceProvider(workspace)) || !this.adapter.historyReader) throw new DomainError('history_unavailable', 503);
    return this.adapter.historyReader(workspaceProvider(workspace));
  }
  assertUnlocked(id: string) { if (this.locked.has(id)) throw new DomainError('history_sync_busy', 409); }
  workspaceBusy(id: string) { return this.store.history.workspaceBusy(id); }
  start(workspace: Workspace, deviceId: string, requestId: string) {
    this.assertAcceptingWork();
    const reader = this.reader(workspace);
    const result = this.store.history.createJob(workspace, workspaceProvider(workspace), deviceId, requestId);
    if (!result.replayed) {
      const abort = new AbortController();
      const done = this.execute(result.job, workspace, reader, abort.signal).finally(() => this.jobs.delete(result.job.id));
      this.jobs.set(result.job.id, { abort, done });
    }
    return result;
  }
  get(id: string, deviceId: string) { return this.store.history.job(id, deviceId); }
  cancel(id: string, deviceId: string) {
    const job = this.get(id, deviceId);
    this.jobs.get(id)?.abort.abort();
    return job;
  }
  private issue(job: HistoryJob, sessionId: string | undefined, error: unknown) {
    const reason = error instanceof Error && safeReasons.has(error.message) ? error.message : 'history_read_failed';
    if (job.issues.length < 100) job.issues.push({ ...(sessionId ? { sessionId } : {}), reason });
  }
  private async execute(job: HistoryJob, workspace: Workspace, reader: HistoryReader, signal: AbortSignal) {
    try {
      await setImmediate(); signal.throwIfAborted();
      if (await realpath(workspace.path) !== workspace.path) throw new Error('history_project_mismatch');
      job.status = 'running'; this.store.history.saveJob(job);
      const seen = new Set<string>();
      for await (const native of reader.list(workspace.path, signal)) {
        signal.throwIfAborted();
        if (seen.has(native.id)) continue; seen.add(native.id); job.found++;
        const binding = this.store.history.native(job.provider, native.id);
        const id = binding?.conversationId;
        try {
          if (native.readError) throw new Error(native.readError);
          if (native.cwd !== workspace.path) throw new Error('history_project_mismatch');
          if (binding?.deleted) { job.skipped++; continue; }
          if (id && (this.store.history.busy(id) || this.locked.has(id) || (this.adapter.backgroundStatus?.(native.id, workspaceProvider(workspace))?.state ?? 'none') !== 'none')) { job.skipped++; this.issue(job, native.id, new Error('history_busy')); continue; }
          if (id) this.locked.add(id);
          const snapshot = await reader.read(workspace.path, native.id, signal);
          signal.throwIfAborted(); this.workspace(workspace.id);
          if (snapshot.id !== native.id || snapshot.cwd !== workspace.path) throw new Error('history_project_mismatch');
          if (id) for (const runId of this.store.history.pending(id)) this.store.history.reconcile(runId, snapshot);
          const result = this.store.history.import(workspace, workspaceProvider(workspace), snapshot);
          if (result === 'added') job.added++;
          else if (result === 'updated') job.updated++;
          else { job.skipped++; if (result === 'existing') this.issue(job, native.id, new Error('history_link_pending')); }
        } catch (error) {
          if (signal.aborted) throw error;
          if (error instanceof Error && ['history_conflict', 'history_link_pending', 'history_changed', 'history_busy', 'history_project_mismatch'].includes(error.message)) job.skipped++;
          else job.failed++;
          this.issue(job, native.id, error);
        } finally {
          if (id && this.locked.delete(id)) this.unlocked?.();
          job.processed++; this.store.history.saveJob(job);
        }
        await setImmediate();
      }
      job.status = 'completed';
    } catch (error) {
      job.status = signal.aborted ? this.closing ? 'interrupted' : 'cancelled' : 'failed';
      if (!signal.aborted) this.issue(job, undefined, error);
    } finally { this.store.history.saveJob(job); }
  }
  async beforeRun(run: Run, signal: AbortSignal) {
    const binding = this.store.history.binding(run.conversationId);
    if (!binding) return;
    const workspace = this.workspace(binding.workspaceId);
    const reader = this.reader(workspace);
    const snapshot = await reader.read(workspace.path, binding.sessionId, signal);
    if (snapshot.id !== binding.sessionId || snapshot.cwd !== workspace.path) throw new DomainError('history_project_mismatch', 409);
    for (const runId of this.store.history.pending(run.conversationId)) this.store.history.reconcile(runId, snapshot);
    this.store.history.checkpoint(run, snapshot);
  }
  async afterRun(run: Run) {
    const binding = this.store.history.binding(run.conversationId);
    if (!binding || !this.store.history.pending(run.conversationId).includes(run.id)) return;
    const abort = new AbortController(), timer = setTimeout(() => abort.abort(), 15000);
    try {
      const workspace = this.workspace(binding.workspaceId);
      const snapshot = await this.reader(workspace).read(workspace.path, binding.sessionId, abort.signal);
      if (snapshot.id !== binding.sessionId || snapshot.cwd !== workspace.path) return;
      this.store.history.reconcile(run.id, snapshot);
    } catch { /* Keep pending links; explicit sync can retry. Never rewrite the task's outcome. */ }
    finally { clearTimeout(timer); }
  }
  async shutdown() {
    this.closing = true;
    for (const job of this.jobs.values()) job.abort.abort();
    await Promise.all([...this.jobs.values()].map(job => job.done));
  }
}
