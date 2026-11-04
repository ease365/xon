import { DatabaseSync } from 'node:sqlite';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { activeStatuses, DomainError } from '../domain/types.js';
import type { AgentEvent, Conversation, Decision, ServerEvent, Interaction, Run, RunStatus, InputSource, PermissionOption, ApprovalMode, ApprovalPreference, Provider, WorkspaceAgentMove } from '../domain/types.js';
import type { FileChanges } from '../domain/file-changes.js';
import { Attachments, type Attachment } from './attachments.js';
import { migrate } from './migrations.js';
import { TitleContextRepository } from './title-context.js';
import { RunQueries } from './run-queries.js';
import { NarrationRepository } from './narrations.js';
import { readTrace } from '../trace.js';
import { HistoryRepository } from './history.js';

type RunSnapshot = Run & { endedAt: string | null; lastActivityAt: string | null; lastActivityType: string | null; progress: Record<string, unknown> | null; fileChanges: FileChanges | null; effectiveModel: string | null; failureReason: string | null };

export const hash = (value: string) => createHash('sha256').update(value).digest('hex');
const now = () => new Date().toISOString();
const placeholders = activeStatuses.map(() => '?').join(',');

export class Store {
  readonly db: DatabaseSync;
  readonly attachments: Attachments;
  readonly titleContext: TitleContextRepository;
  readonly runQueries: RunQueries;
  readonly narrations: NarrationRepository;
  readonly history: HistoryRepository;
  constructor(path: string) {
    this.db = new DatabaseSync(path);
    migrate(this.db);
    this.titleContext = new TitleContextRepository(this.db);
    this.runQueries = new RunQueries(this.db);
    this.narrations = new NarrationRepository(this.db);
    this.history = new HistoryRepository(this.db, fn => this.transaction(fn));
    this.attachments = new Attachments(this.db, path);
    this.attachments.prune();
  }
  trace(sessionId: string, traceId: string) {
    return this.transaction(() => readTrace(this.db, sessionId, traceId));
  }
  transaction<T>(fn: () => T): T {
    this.db.exec('BEGIN IMMEDIATE');
    try { const value = fn(); this.db.exec('COMMIT'); return value; }
    catch (error) { this.db.exec('ROLLBACK'); throw error; }
  }
  close() { this.db.close(); this.attachments.close(); }
  conversation(id: string): Conversation {
    const row = this.db.prepare('SELECT * FROM conversations WHERE id=?').get(id);
    if (!row) throw new DomainError('conversation_not_found', 404);
    return row as unknown as Conversation;
  }
  conversations(): Conversation[] { return this.db.prepare(`SELECT c.*, MAX(COALESCE((SELECT MAX(r.createdAt) FROM runs r WHERE r.conversationId=c.id),c.createdAt),COALESCE((SELECT MAX(h.createdAt) FROM native_history_messages h WHERE h.conversationId=c.id),c.createdAt),COALESCE((SELECT b.updatedAt FROM native_history_bindings b WHERE b.conversationId=c.id),c.createdAt)) AS updatedAt FROM conversations c ORDER BY updatedAt DESC,c.createdAt DESC`).all() as unknown as Conversation[]; }
  deleteConversation(id: string) {
    this.transaction(() => {
      if (!this.db.prepare('SELECT id FROM conversations WHERE id=?').get(id)) return;
      if (this.db.prepare(`SELECT id FROM runs WHERE conversationId=? AND status IN (${placeholders}) LIMIT 1`).get(id, ...activeStatuses)) {
        throw new DomainError('conversation_busy', 409);
      }
      // Delete only Xon records, never workspace files or native CLI history.
      this.history.remove(id);
      for (const table of ['narrations', 'attachments', 'interactions', 'reasoning_blocks', 'messages', 'events', 'conversation_permissions', 'conversation_approval', 'runs']) {
        this.db.prepare(`DELETE FROM ${table} WHERE conversationId=?`).run(id);
      }
      this.db.prepare('DELETE FROM conversations WHERE id=?').run(id);
    });
    this.attachments.prune();
  }
  assertWorkspaceIdle(id: string) {
    if (this.db.prepare(`SELECT r.id FROM runs r JOIN conversations c ON c.id=r.conversationId WHERE c.workspaceId=? AND r.status IN (${placeholders}) LIMIT 1`).get(id, ...activeStatuses)) {
      throw new DomainError('workspace_busy', 409);
    }
  }
  deleteWorkspaceConversations(id: string) {
    this.transaction(() => {
      this.assertWorkspaceIdle(id);
      for (const c of this.db.prepare('SELECT id FROM conversations WHERE workspaceId=?').all(id)) this.history.remove(String(c.id));
      for (const table of ['narrations', 'attachments', 'interactions', 'reasoning_blocks', 'messages', 'events', 'conversation_permissions', 'conversation_approval', 'runs']) {
        this.db.prepare(`DELETE FROM ${table} WHERE conversationId IN (SELECT id FROM conversations WHERE workspaceId=?)`).run(id);
      }
      this.db.prepare('DELETE FROM conversations WHERE workspaceId=?').run(id);
    });
    this.attachments.prune();
  }
  workspaceAgentUsage(): { workspaceId: string; provider: Provider }[] {
    return this.db.prepare('SELECT DISTINCT workspaceId,provider FROM conversations').all() as { workspaceId: string; provider: Provider }[];
  }
  moveWorkspaceAgents(moves: WorkspaceAgentMove[]) {
    this.transaction(() => {
      const update = this.db.prepare('UPDATE conversations SET workspaceId=? WHERE workspaceId=? AND provider=?');
      for (const move of moves) update.run(move.toId, move.fromId, move.provider);
    });
  }
  createConversation(workspaceId: string, title: string, model = 'default', autoTitle = false, provider: Provider = 'claude'): Conversation {
    const value: Conversation = { id: randomUUID(), workspaceId, title, provider, providerSessionId: null, createdAt: now(), model };
    this.db.prepare('INSERT INTO conversations(id,workspaceId,title,provider,providerSessionId,createdAt,model) VALUES(?,?,?,?,?,?,?)').run(value.id, workspaceId, title, value.provider, null, value.createdAt, model);
    this.db.prepare('UPDATE conversations SET titleSource=? WHERE id=?').run(autoTitle ? 'pending' : 'manual', value.id);
    return this.conversation(value.id);
  }
  renameConversation(id: string, title: string, revision: number) {
    return this.transaction(() => {
      const current = this.conversation(id);
      title = title.trim().replace(/\s+/gu, ' ');
      if (!title || [...title].length > 80 || /[\p{Cc}\p{Cf}]/u.test(title)) throw new DomainError('invalid_conversation_title');
      // A lost response can be retried without changing the title twice.
      if (current.title === title && current.titleSource === 'manual') return { conversation: current };
      if (current.titleRevision !== revision) throw new DomainError('conversation_title_changed', 409);
      this.db.prepare("UPDATE conversations SET title=?,titleSource='manual',titleRevision=titleRevision+1 WHERE id=?").run(title, id);
      return this.titleChanged(id);
    });
  }
  private titleChanged(id: string, runId?: string) {
    const conversation = this.conversation(id);
    runId ??= this.db.prepare('SELECT id FROM runs WHERE conversationId=? ORDER BY rowid DESC LIMIT 1').get(id)?.id as string | undefined;
    return { conversation, ...(runId ? { event: this.append(id, runId, { type: 'conversation.title_changed', payload: { title: conversation.title, titleSource: conversation.titleSource, titleRevision: conversation.titleRevision } }) } : {}) };
  }
  claimTitle(run: Run) {
    return this.transaction(() => {
      const current = this.conversation(run.conversationId);
      if (current.titleSource !== 'pending' || this.db.prepare('SELECT id FROM runs WHERE conversationId=? ORDER BY rowid LIMIT 1').get(current.id)?.id !== run.id) return false;
      const completed = this.run(run.id).status === 'completed';
      this.db.prepare('UPDATE conversations SET titleSource=? WHERE id=?').run(completed ? 'generating' : 'failed', current.id);
      return completed;
    });
  }
  finishTitle(id: string, runId: string, title?: string) {
    return this.transaction(() => {
      const changed = title
        ? this.db.prepare("UPDATE conversations SET title=?,titleSource='generated',titleRevision=titleRevision+1 WHERE id=? AND titleSource='generating'").run(title, id).changes
        : this.db.prepare("UPDATE conversations SET titleSource='failed' WHERE id=? AND titleSource='generating'").run(id).changes;
      return changed && title ? this.titleChanged(id, runId) : undefined;
    });
  }
  setModel(id: string, model: string) {
    this.conversation(id);
    this.db.prepare('UPDATE conversations SET model=? WHERE id=?').run(model, id);
    return { model };
  }
  setSession(id: string, sessionId: string) { this.db.prepare('UPDATE conversations SET providerSessionId=? WHERE id=?').run(sessionId, id); }
  run(id: string): Run {
    const row = this.db.prepare('SELECT * FROM runs WHERE id=?').get(id);
    if (!row) throw new DomainError('run_not_found', 404);
    return { ...row, attachments: JSON.parse(String(row.attachments ?? '[]')) } as unknown as Run;
  }
  status(id: string, status: RunStatus, error: string | null = null) { this.db.prepare('UPDATE runs SET status=?, error=? WHERE id=?').run(status, error, id); }
  submit(conversationId: string, requestId: string, prompt: string, inputSource?: InputSource, approvalMode: ApprovalMode = 'ask', model?: string, attachments: Attachment[] = [], voiceSessionId?: string): { run: Run; replayed: boolean; event?: ServerEvent } {
    return this.transaction(() => {
      const conversation = this.conversation(conversationId);
      const previous = this.db.prepare('SELECT * FROM runs WHERE conversationId=? AND requestId=?').get(conversationId, requestId) as unknown as Run | undefined;
      if (previous) {
        if ((previous.voiceSessionId ?? null) !== (voiceSessionId ?? null)) throw new DomainError('request_id_conflict', 409);
        if (JSON.stringify(attachments) !== String(previous.attachments) || previous.prompt !== prompt || previous.approvalMode !== approvalMode || (model && previous.model !== model) || (inputSource && previous.inputSource !== 'unknown' && previous.inputSource !== inputSource)) throw new DomainError('request_id_conflict', 409);
        return { run: this.run(previous.id), replayed: true };
      }
      // MVP has one global execution slot. Locks and request deduplication are atomic.
      const busy = this.db.prepare(`SELECT id FROM runs WHERE status IN (${placeholders}) LIMIT 1`).get(...activeStatuses);
      if (busy) throw new DomainError('host_busy', 409);
      const run: Run = { id: randomUUID(), conversationId, requestId, prompt, status: 'queued', error: null, createdAt: now(), inputSource: inputSource ?? 'unknown', approvalMode, model: model ?? conversation.model ?? 'default' };
      this.db.prepare('INSERT INTO runs(id,conversationId,requestId,prompt,status,error,createdAt,inputSource,approvalMode,model) VALUES(?,?,?,?,?,?,?,?,?,?)').run(run.id, conversationId, requestId, prompt, 'queued', null, run.createdAt, run.inputSource!, approvalMode, run.model!);
      this.db.prepare('INSERT INTO messages VALUES(?,?,?,?,?,?,?)').run(randomUUID(), conversationId, run.id, 'user', prompt, 1, run.createdAt);
      this.db.prepare('UPDATE runs SET attachments=? WHERE id=?').run(JSON.stringify(attachments), run.id);
      run.attachments = attachments;
      if (voiceSessionId) {
        run.voiceSessionId = voiceSessionId;
        this.db.prepare('UPDATE runs SET voiceSessionId=? WHERE id=?').run(voiceSessionId, run.id);
      }
      const event = this.append(conversationId, run.id, { type: 'run.queued', payload: { inputSource: run.inputSource, approvalMode, model: run.model, ...(voiceSessionId ? { voiceSessionId } : {}) } });
      return { run, replayed: false, event };
    });
  }
  append(conversationId: string, runId: string, event: AgentEvent): ServerEvent {
    const row = this.db.prepare('SELECT COALESCE(MAX(seq),0)+1 AS seq FROM events WHERE conversationId=?').get(conversationId)!;
    const value: ServerEvent = { ...event, eventId: randomUUID(), conversationId, runId, seq: Number(row.seq), schemaVersion: 1, createdAt: now() };
    this.db.prepare('INSERT INTO events VALUES(?,?,?)').run(conversationId, value.seq, JSON.stringify(value));
    return value;
  }
  record(conversationId: string, runId: string, event: AgentEvent): ServerEvent {
    return this.transaction(() => {
      if (event.type.startsWith('narration.')) this.narrations.record(conversationId, runId, event);
      const messageId = event.payload.messageId;
      if (typeof messageId === 'string' && (event.type === 'reasoning.delta' || event.type === 'reasoning.completed')) {
        const index = event.payload.blockIndex;
        if (!Number.isSafeInteger(index) || Number(index) < 0) throw new DomainError('invalid_reasoning_block');
        const id = `${runId}:${messageId}:${index}`;
        const text = String(event.payload.text ?? '');
        if (event.type === 'reasoning.delta') {
          this.db.prepare('INSERT INTO reasoning_blocks VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET text=reasoning_blocks.text || excluded.text, complete=0').run(id, conversationId, runId, messageId, Number(index), text, 0, now());
        } else {
          this.db.prepare('INSERT INTO reasoning_blocks VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET text=excluded.text, complete=1').run(id, conversationId, runId, messageId, Number(index), text, 1, now());
        }
      }
      if (typeof messageId === 'string' && (event.type === 'message.delta' || event.type === 'message.completed')) {
        const id = `${runId}:${messageId}`;
        const text = String(event.payload.text ?? '');
        if (event.type === 'message.delta') {
          this.db.prepare(`INSERT INTO messages VALUES(?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET text=messages.text || excluded.text`).run(id, conversationId, runId, 'assistant', text, 0, now());
        } else {
          this.db.prepare(`INSERT INTO messages VALUES(?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET text=excluded.text, complete=1`).run(id, conversationId, runId, 'assistant', text, 1, now());
        }
      }
      return this.append(conversationId, runId, event);
    });
  }
  events(conversationId: string, after: number, limit = 1000): ServerEvent[] {
    this.conversation(conversationId);
    return this.db.prepare('SELECT data FROM events WHERE conversationId=? AND seq>? ORDER BY seq LIMIT ?').all(conversationId, after, limit).map(r => JSON.parse(String(r.data)));
  }
  snapshot(id: string, deviceId?: string, failureReason?: (diagnostic: Record<string, unknown>) => string | null) {
    return this.transaction(() => ({
      conversation: this.conversation(id),
      ...(deviceId ? { approval: this.approval(id, deviceId) } : {}),
      seq: Number(this.db.prepare('SELECT COALESCE(MAX(seq),0) AS seq FROM events WHERE conversationId=?').get(id)!.seq),
      messages: this.history.messages(id, this.db.prepare('SELECT m.*, r.attachments FROM messages m LEFT JOIN runs r ON r.id=m.runId WHERE m.conversationId=? ORDER BY m.rowid').all(id).map(row => ({ ...row, attachments: row.role === 'user' ? JSON.parse(String(row.attachments ?? '[]')) : [] } as Record<string, unknown>))),
      ...(this.history.binding(id) ? { history: { origin: 'native_history', revision: this.history.binding(id)!.revision } } : {}),
      narrations: this.narrations.list(id),
      reasoning: this.db.prepare('SELECT * FROM reasoning_blocks WHERE conversationId=? ORDER BY rowid').all(id),
      // Reconstruct timing from durable envelopes, including pre-upgrade runs.
      // A completed message is only a reply segment, never a terminal run.
      serverTime: now(),
      background: (() => {
        const row = this.db.prepare("SELECT json_extract(data,'$.payload') AS payload FROM events WHERE conversationId=? AND json_extract(data,'$.type')='session.background' ORDER BY seq DESC LIMIT 1").get(id);
        return row && typeof row.payload === 'string' ? JSON.parse(row.payload) : { count: 0, state: 'none' };
      })(),
      runs: this.db.prepare(`SELECT r.*,
        (SELECT json_extract(d.data,'$.payload') FROM events d
          WHERE json_extract(d.data,'$.runId')=r.id AND d.conversationId=r.conversationId
          AND json_extract(d.data,'$.type')='run.diagnostic'
          AND json_extract(d.data,'$.payload.stage')='process_closed' ORDER BY d.seq DESC LIMIT 1) AS failureDiagnostic,
        (SELECT json_extract(m.data,'$.payload.model') FROM events m
          WHERE json_extract(m.data,'$.runId')=r.id AND m.conversationId=r.conversationId
          AND json_extract(m.data,'$.type')='model.effective' ORDER BY m.seq DESC LIMIT 1) AS effectiveModel,
        (SELECT json_extract(f.data,'$.payload') FROM events f
          WHERE json_extract(f.data,'$.runId')=r.id AND f.conversationId=r.conversationId
          AND json_extract(f.data,'$.type')='files.summary' ORDER BY f.seq DESC LIMIT 1) AS fileChanges,
        json_extract(e.data,'$.createdAt') AS lastActivityAt,
        json_extract(e.data,'$.type') AS lastActivityType,
        CASE WHEN json_extract(e.data,'$.type')='run.progress' THEN json_extract(e.data,'$.payload') END AS progress,
        CASE WHEN r.error='host_restarted' THEN NULL ELSE (
          SELECT json_extract(t.data,'$.createdAt') FROM events t
          WHERE json_extract(t.data,'$.runId')=r.id AND t.conversationId=r.conversationId
          AND json_extract(t.data,'$.type') IN ('run.completed','run.failed','run.cancelled','run.interrupted')
          ORDER BY t.seq DESC LIMIT 1) END AS endedAt
        FROM runs r LEFT JOIN events e ON e.rowid=(
          SELECT p.rowid FROM events p WHERE json_extract(p.data,'$.runId')=r.id
          AND p.conversationId=r.conversationId
          AND (json_extract(p.data,'$.type') LIKE 'run.%'
            OR json_extract(p.data,'$.type') LIKE 'message.%'
            OR json_extract(p.data,'$.type') LIKE 'reasoning.%'
            OR json_extract(p.data,'$.type') IN ('tool.started','tool.completed','question.requested','approval.requested','interaction.resolved'))
          ORDER BY p.seq DESC LIMIT 1)
        WHERE r.conversationId=? ORDER BY r.createdAt,r.rowid`).all(id).map(row => {
          const { failureDiagnostic, ...run } = row;
          return { ...run, progress: typeof run.progress === 'string' ? JSON.parse(run.progress) : null, attachments: JSON.parse(String(run.attachments ?? '[]')), fileChanges: typeof run.fileChanges === 'string' ? JSON.parse(run.fileChanges) : null,
            failureReason: run.status === 'failed' && run.error === 'claude_run_failed' && typeof failureDiagnostic === 'string'
              ? failureReason?.(JSON.parse(failureDiagnostic)) ?? null : null } as unknown as RunSnapshot;
        }),
      toolEvents: this.db.prepare("SELECT data FROM events WHERE conversationId=? AND json_extract(data,'$.type') IN ('tool.started','tool.completed') ORDER BY seq DESC LIMIT 200").all(id).reverse().map(row => JSON.parse(String(row.data)) as ServerEvent),
      interactions: this.db.prepare('SELECT data FROM interactions WHERE conversationId=?').all(id).map(row => JSON.parse(String(row.data)) as Interaction),
    }));
  }
  saveInteraction(value: Interaction) { this.db.prepare('INSERT INTO interactions VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data').run(value.id, value.runId, value.conversationId, JSON.stringify(value)); }
  approval(conversationId: string, deviceId: string): ApprovalPreference {
    this.conversation(conversationId);
    const row = this.db.prepare('SELECT mode,revision FROM conversation_approval WHERE conversationId=? AND deviceId=?').get(conversationId, deviceId) as unknown as ApprovalPreference | undefined;
    return row ? { ...row } : { mode: 'assist', revision: 0 };
  }
  setApproval(conversationId: string, deviceId: string, mode: ApprovalMode, expectedRevision: number): ApprovalPreference {
    const previous = this.approval(conversationId, deviceId);
    if (previous.revision !== expectedRevision) throw new DomainError('approval_mode_changed', 409);
    const value = { mode, revision: previous.revision + 1 };
    this.db.prepare('INSERT INTO conversation_approval VALUES(?,?,?,?) ON CONFLICT(conversationId,deviceId) DO UPDATE SET mode=excluded.mode,revision=excluded.revision').run(conversationId, deviceId, mode, value.revision);
    return value;
  }
  permissions(conversationId: string, deviceId: string): PermissionOption[] {
    this.conversation(conversationId);
    return this.db.prepare('SELECT data FROM conversation_permissions WHERE conversationId=? AND deviceId=? ORDER BY rowid').all(conversationId, deviceId).map(row => JSON.parse(String(row.data)));
  }
  rememberPermission(conversationId: string, deviceId: string, option: PermissionOption) {
    this.db.prepare('INSERT OR IGNORE INTO conversation_permissions VALUES(?,?,?,?)').run(conversationId, deviceId, option.id, JSON.stringify(option));
  }
  clearPermissions(conversationId: string, deviceId: string) {
    this.conversation(conversationId);
    this.db.prepare('DELETE FROM conversation_permissions WHERE conversationId=? AND deviceId=?').run(conversationId, deviceId);
  }
  interaction(id: string): Interaction {
    const row = this.db.prepare('SELECT data FROM interactions WHERE id=?').get(id);
    if (!row) throw new DomainError('interaction_not_found', 404);
    return JSON.parse(String(row.data));
  }
  recover(): ServerEvent[] {
    return this.transaction(() => {
      const cancelled = this.narrations.recover().map(narration => this.append(narration.conversationId,narration.runId,
        {type:'narration.cancelled',payload:{narrationId:narration.id,sourceStartSeq:narration.sourceStartSeq,sourceEndSeq:narration.sourceEndSeq,reason:'host_restarted'}}));
      // Never repeat a title model call after a crash or rename legacy history.
      this.db.exec("UPDATE conversations SET titleSource='failed' WHERE titleSource='generating' OR (titleSource='pending' AND EXISTS(SELECT 1 FROM runs WHERE conversationId=conversations.id))");
      const runs = this.db.prepare(`SELECT * FROM runs WHERE status IN (${placeholders})`).all(...activeStatuses) as unknown as Run[];
      const events = runs.map(run => {
        this.status(run.id, 'interrupted', 'host_restarted');
        return this.append(run.conversationId, run.id, { type: 'run.interrupted', payload: { reason: 'host_restarted' } });
      });
      for (const row of this.db.prepare('SELECT data FROM interactions').all()) {
        const value = JSON.parse(String(row.data)) as Interaction;
        if (value.status === 'pending') { value.status = 'expired'; this.saveInteraction(value); }
      }
      return [...cancelled,...events];
    });
  }
  newPairing(): { secret: string; expiresAt: string } {
    const secret = randomBytes(32).toString('base64url');
    const expiresAt = new Date(Date.now() + 5 * 60000).toISOString();
    this.transaction(() => {
      this.db.prepare('DELETE FROM pairing').run();
      this.db.prepare('INSERT INTO pairing VALUES(?,?)').run(hash(secret), expiresAt);
    });
    return { secret, expiresAt };
  }
  pair(secret: string, name: string) {
    return this.transaction(() => {
      const result = this.db.prepare('DELETE FROM pairing WHERE hash=? AND expiresAt>? RETURNING hash').get(hash(secret), now());
      if (!result) throw new DomainError('invalid_pairing_secret', 401);
      const token = randomBytes(48).toString('base64url'), deviceId = randomUUID();
      this.db.prepare('INSERT INTO devices(id,name,tokenHash) VALUES(?,?,?)').run(deviceId, name, hash(token));
      return { deviceId, token };
    });
  }
  authenticate(token: string): string | null {
    const row = this.db.prepare('SELECT id FROM devices WHERE tokenHash=? AND revoked=0').get(hash(token));
    return row ? String(row.id) : null;
  }
  revokeDevice(id: string) { this.db.prepare('UPDATE devices SET revoked=1 WHERE id=?').run(id); }
}
