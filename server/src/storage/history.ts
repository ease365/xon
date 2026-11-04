import { randomUUID } from 'node:crypto';
import type { DatabaseSync } from 'node:sqlite';
import { activeStatuses, DomainError, type Provider, type Run, type Workspace } from '../domain/types.js';
import type { HistoryJob, HistoryMessage, HistorySnapshot } from '../domain/history.js';

type Binding = { provider: Provider; sessionId: string; conversationId: string | null; workspaceId: string; version: string; revision: number; deleted: number };
type Row = HistoryMessage & { nativeId: string; position: number; localMessageId: string | null };
export class HistoryRepository {
  constructor(private db: DatabaseSync, private transaction: <T>(fn: () => T) => T) {}
  binding(conversationId: string) { return this.db.prepare('SELECT * FROM native_history_bindings WHERE conversationId=? AND deleted=0').get(conversationId) as Binding | undefined; }
  native(provider: string, id: string) { return this.db.prepare('SELECT * FROM native_history_bindings WHERE provider=? AND sessionId=?').get(provider, id) as Binding | undefined; }
  rows(id: string) { return this.db.prepare('SELECT * FROM native_history_messages WHERE conversationId=? ORDER BY position').all(id) as unknown as Row[]; }
  busy(id: string) { return !!this.db.prepare(`SELECT id FROM runs WHERE conversationId=? AND status IN (${activeStatuses.map(() => '?').join(',')}) LIMIT 1`).get(id, ...activeStatuses); }
  remove(id: string) {
    const c = this.db.prepare('SELECT provider,providerSessionId,workspaceId FROM conversations WHERE id=?').get(id);
    if (c?.providerSessionId) this.db.prepare(`INSERT INTO native_history_bindings(provider,sessionId,conversationId,workspaceId,deleted) VALUES(?,?,NULL,?,1)
      ON CONFLICT(provider,sessionId) DO UPDATE SET deleted=1,conversationId=NULL`).run(String(c.provider), String(c.providerSessionId), String(c.workspaceId));
    for (const table of ['native_history_messages', 'native_history_runs']) this.db.prepare(`DELETE FROM ${table} WHERE conversationId=?`).run(id);
  }
  private assertPrefix(id: string, snapshot: HistorySnapshot) {
    const rows = this.rows(id);
    if (rows.length > snapshot.messages.length || rows.some((row, i) => {
      const next = snapshot.messages[i]!;
      return row.nativeId !== next.id || row.role !== next.role || row.text !== next.text;
    })) throw new DomainError('history_conflict', 409);
    return rows;
  }
  import(workspace: Workspace, provider: Provider, snapshot: HistorySnapshot): 'added' | 'updated' | 'unchanged' | 'removed' | 'existing' | 'busy' {
    return this.transaction(() => {
      let binding = this.native(provider, snapshot.id);
      if (binding?.deleted) return 'removed';
      if (binding && binding.workspaceId !== workspace.id) throw new DomainError('history_project_mismatch', 409);
      if (!binding && this.db.prepare('SELECT id FROM conversations WHERE provider=? AND providerSessionId=? LIMIT 1').get(provider, snapshot.id)) return 'existing';
      const added = !binding;
      if (!binding) {
        if (!snapshot.messages.length) return 'unchanged';
        const id = randomUUID(), title = (snapshot.title?.trim() || snapshot.messages.find(m => m.role === 'user')?.text || '历史对话').replace(/\s+/gu, ' ').slice(0, 80);
        this.db.prepare(`INSERT INTO conversations(id,workspaceId,title,provider,providerSessionId,createdAt,model,titleSource,titleRevision)
          VALUES(?,?,?,?,?,?,'default','native',0)`).run(id, workspace.id, title, provider, snapshot.id, snapshot.createdAt ?? snapshot.messages[0]?.createdAt ?? new Date().toISOString());
        this.db.prepare('INSERT INTO native_history_bindings(provider,sessionId,conversationId,workspaceId) VALUES(?,?,?,?)').run(provider, snapshot.id, id, workspace.id);
        binding = this.native(provider, snapshot.id)!;
      }
      const id = binding.conversationId!;
      if (this.busy(id)) return 'busy';
      const rows = this.assertPrefix(id, snapshot);
      if (this.db.prepare("SELECT runId FROM native_history_runs WHERE conversationId=? AND status='pending' LIMIT 1").get(id)) throw new DomainError('history_link_pending', 409);
      let renamed = false;
      if (snapshot.title?.trim()) {
        const title = snapshot.title.trim().replace(/\s+/gu, ' ').slice(0, 80);
        renamed = !!this.db.prepare("UPDATE conversations SET title=?,titleRevision=titleRevision+1 WHERE id=? AND titleSource='native' AND title<>?").run(title, id, title).changes;
      }
      if (binding.version === snapshot.version) return renamed ? 'updated' : 'unchanged';
      if (rows.length === snapshot.messages.length && binding.version && binding.version !== snapshot.version) throw new DomainError('history_conflict', 409);
      const insert = this.db.prepare('INSERT INTO native_history_messages(conversationId,nativeId,position,role,text,createdAt) VALUES(?,?,?,?,?,?)');
      for (let i = rows.length; i < snapshot.messages.length; i++) {
        const m = snapshot.messages[i]!; insert.run(id, m.id, i, m.role, m.text, m.createdAt ?? null);
      }
      this.db.prepare('UPDATE native_history_bindings SET version=?,revision=revision+1,updatedAt=? WHERE conversationId=?').run(snapshot.version, snapshot.updatedAt ?? null, id);
      return added ? 'added' : 'updated';
    });
  }
  checkpoint(run: Run, snapshot: HistorySnapshot) {
    const binding = this.binding(run.conversationId);
    if (!binding || binding.version !== snapshot.version) throw new DomainError('history_changed', 409);
    this.assertPrefix(run.conversationId, snapshot);
    this.db.prepare('INSERT INTO native_history_runs VALUES(?,?,?,?,?)').run(run.id, run.conversationId, snapshot.messages.length, snapshot.version, 'pending');
  }
  reconcile(runId: string, snapshot: HistorySnapshot) {
    return this.transaction(() => {
      const pending = this.db.prepare("SELECT * FROM native_history_runs WHERE runId=? AND status='pending'").get(runId);
      if (!pending) return;
      const id = String(pending.conversationId);
      const binding = this.binding(id);
      if (!binding || binding.version !== pending.version) throw new DomainError('history_conflict', 409);
      this.assertPrefix(id, snapshot);
      const suffix = snapshot.messages.slice(Number(pending.beforeCount));
      // A run owns this append range. Correlate by stable source positions and
      // message roles, never by similarity or searching for matching prompt text.
      const local = this.db.prepare('SELECT id,role,text FROM messages WHERE runId=? ORDER BY rowid').all(runId);
      if (!suffix.length) {
        const run = this.db.prepare('SELECT status FROM runs WHERE id=?').get(runId);
        if (!['failed', 'cancelled', 'interrupted'].includes(String(run?.status)) || local.some(m => m.role === 'assistant')) throw new DomainError('history_link_pending', 409);
        this.db.prepare("UPDATE native_history_runs SET status='empty' WHERE runId=?").run(runId); return;
      }
      if (suffix.filter(m => m.role === 'user').length !== 1 || suffix.length !== local.length || suffix.some((m, i) => m.role !== local[i]?.role || (m.role === 'assistant' && m.text !== local[i]?.text))) throw new DomainError('history_conflict', 409);
      const insert = this.db.prepare('INSERT INTO native_history_messages(conversationId,nativeId,position,role,text,createdAt,localMessageId) VALUES(?,?,?,?,?,?,?)');
      for (const [i, m] of suffix.entries()) insert.run(id, m.id, Number(pending.beforeCount) + i, m.role, m.text, m.createdAt ?? null, String(local[i]!.id));
      this.db.prepare('UPDATE native_history_bindings SET version=?,revision=revision+1,updatedAt=? WHERE conversationId=?').run(snapshot.version, snapshot.updatedAt ?? null, id);
      this.db.prepare("UPDATE native_history_runs SET status='linked' WHERE runId=?").run(runId);
    });
  }
  pending(id: string) { return this.db.prepare("SELECT runId FROM native_history_runs WHERE conversationId=? AND status='pending' ORDER BY rowid").all(id).map(row => String(row.runId)); }
  messages(id: string, local: Record<string, unknown>[]) {
    const rows = this.rows(id), byId = new Map(local.map(m => [m.id, m]));
    const linked = new Set(rows.map(m => m.localMessageId).filter(Boolean));
    return [...rows.map(row => row.localMessageId && byId.has(row.localMessageId) ? byId.get(row.localMessageId)! : {
      id: `native:${id}:${row.nativeId}`, conversationId: id, runId: null, role: row.role, text: row.text,
      complete: 1, createdAt: row.createdAt ?? null, origin: 'native_history', attachments: [],
    }), ...local.filter(m => !linked.has(String(m.id)))];
  }
  createJob(workspace: Workspace, provider: Provider, deviceId: string, requestId: string): { job: HistoryJob; replayed: boolean } {
    const previous = this.db.prepare('SELECT data FROM history_sync_jobs WHERE deviceId=? AND clientRequestId=?').get(deviceId, requestId);
    if (previous) {
      const job = JSON.parse(String(previous.data)) as HistoryJob;
      if (job.workspaceId !== workspace.id || job.provider !== provider) throw new DomainError('request_id_conflict', 409);
      return { job, replayed: true };
    }
    const live = this.db.prepare("SELECT data FROM history_sync_jobs WHERE workspaceId=? AND json_extract(data,'$.status') IN ('queued','running') LIMIT 1").get(workspace.id);
    if (live) throw new DomainError('history_sync_busy', 409);
    const now = new Date().toISOString();
    const job: HistoryJob = { id: randomUUID(), workspaceId: workspace.id, provider, deviceId, clientRequestId: requestId, status: 'queued', found: 0, processed: 0, added: 0, updated: 0, skipped: 0, failed: 0, issues: [], createdAt: now, updatedAt: now };
    this.db.prepare('INSERT INTO history_sync_jobs VALUES(?,?,?,?,?)').run(job.id, workspace.id, deviceId, requestId, JSON.stringify(job));
    return { job, replayed: false };
  }
  job(id: string, deviceId: string): HistoryJob {
    const row = this.db.prepare('SELECT data FROM history_sync_jobs WHERE id=? AND deviceId=?').get(id, deviceId);
    if (!row) throw new DomainError('history_sync_not_found', 404);
    return JSON.parse(String(row.data));
  }
  saveJob(job: HistoryJob) { job.updatedAt = new Date().toISOString(); this.db.prepare('UPDATE history_sync_jobs SET data=? WHERE id=?').run(JSON.stringify(job), job.id); }
  workspaceBusy(id: string) { return !!this.db.prepare("SELECT id FROM history_sync_jobs WHERE workspaceId=? AND json_extract(data,'$.status') IN ('queued','running') LIMIT 1").get(id); }
  recover() {
    const rows = this.db.prepare("SELECT data FROM history_sync_jobs WHERE json_extract(data,'$.status') IN ('queued','running')").all();
    for (const row of rows) { const job = JSON.parse(String(row.data)) as HistoryJob; job.status = 'interrupted'; this.saveJob(job); }
  }
}
