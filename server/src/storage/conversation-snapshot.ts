import type { DatabaseSync } from 'node:sqlite';
import type { ApprovalPreference, Conversation, Interaction, Run, ServerEvent } from '../domain/types.js';
import type { FileChanges } from '../domain/file-changes.js';
import type { HistoryRepository } from './history.js';
import type { NarrationRepository } from './narrations.js';

type RunSnapshot = Run & {
  endedAt: string | null;
  lastActivityAt: string | null;
  lastActivityType: string | null;
  progress: Record<string, unknown> | null;
  fileChanges: FileChanges | null;
  effectiveModel: string | null;
  failureReason: string | null;
};

/** Read one consistent view inside the caller's storage transaction. */
export function readConversationSnapshot(
  db: DatabaseSync,
  history: HistoryRepository,
  narrations: NarrationRepository,
  conversation: Conversation,
  approval?: ApprovalPreference,
  failureReason?: (diagnostic: Record<string, unknown>) => string | null,
) {
  const id = conversation.id;
  const binding = history.binding(id);
  const localMessages = db.prepare(`SELECT m.*, r.attachments FROM messages m
    LEFT JOIN runs r ON r.id=m.runId WHERE m.conversationId=? ORDER BY m.rowid`).all(id).map(row => ({
    ...row,
    attachments: row.role === 'user' ? JSON.parse(String(row.attachments ?? '[]')) : [],
  }));
  const background = db.prepare(`SELECT json_extract(data,'$.payload') AS payload FROM events
    WHERE conversationId=? AND json_extract(data,'$.type')='session.background'
    ORDER BY seq DESC LIMIT 1`).get(id);
  return {
    conversation,
    ...(approval ? { approval } : {}),
    seq: Number(db.prepare('SELECT COALESCE(MAX(seq),0) AS seq FROM events WHERE conversationId=?').get(id)!.seq),
    messages: history.messages(id, localMessages),
    ...(binding ? { history: { origin: 'native_history', revision: binding.revision } } : {}),
    narrations: narrations.list(id),
    reasoning: db.prepare('SELECT * FROM reasoning_blocks WHERE conversationId=? ORDER BY rowid').all(id),
    // Reconstruct timing from durable envelopes, including pre-upgrade runs.
    // A completed message is only a reply segment, never a terminal run.
    serverTime: new Date().toISOString(),
    background: typeof background?.payload === 'string'
      ? JSON.parse(background.payload) : { count: 0, state: 'none' },
    runs: db.prepare(`SELECT r.*,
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
        return {
          ...run,
          progress: typeof run.progress === 'string' ? JSON.parse(run.progress) : null,
          attachments: JSON.parse(String(run.attachments ?? '[]')),
          fileChanges: typeof run.fileChanges === 'string' ? JSON.parse(run.fileChanges) : null,
          failureReason: run.status === 'failed' && run.error === 'claude_run_failed' && typeof failureDiagnostic === 'string'
            ? failureReason?.(JSON.parse(failureDiagnostic)) ?? null : null,
        } as unknown as RunSnapshot;
      }),
    toolEvents: db.prepare("SELECT data FROM events WHERE conversationId=? AND json_extract(data,'$.type') IN ('tool.started','tool.completed') ORDER BY seq DESC LIMIT 200").all(id).reverse().map(row => JSON.parse(String(row.data)) as ServerEvent),
    interactions: db.prepare('SELECT data FROM interactions WHERE conversationId=?').all(id).map(row => JSON.parse(String(row.data)) as Interaction),
  };
}
