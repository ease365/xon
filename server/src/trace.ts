import type { DatabaseSync } from 'node:sqlite';
import { DomainError, type Conversation, type Run } from './domain/types.js';

// Read-only: usable against a running Server database from both HTTP and the CLI.
export function readTrace(db: DatabaseSync, sessionId: string, traceId: string) {
  const rows = db.prepare(`SELECT r.* FROM runs r JOIN conversations c ON c.id=r.conversationId
    WHERE (c.id=? OR c.providerSessionId=?) AND (r.id=? OR r.requestId=?)`).all(sessionId, sessionId, traceId, traceId) as unknown as Run[];
  if (!rows.length) throw new DomainError('trace_not_found', 404);
  if (rows.length !== 1) throw new DomainError('trace_ambiguous', 409);
  const run = rows[0]!;
  const conversation = db.prepare('SELECT * FROM conversations WHERE id=?').get(run.conversationId) as unknown as Conversation;
  const events = db.prepare("SELECT data FROM events WHERE conversationId=? AND json_extract(data,'$.runId')=? ORDER BY seq").all(run.conversationId, run.id).map(row => JSON.parse(String(row.data)));
  return {
    traceId: run.id, clientRequestId: run.requestId, conversation, run,
    input: { text: run.prompt, source: run.inputSource ?? 'unknown' },
    messages: db.prepare('SELECT * FROM messages WHERE runId=? ORDER BY rowid').all(run.id),
    reasoning: db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='reasoning_blocks'").get() ? db.prepare('SELECT * FROM reasoning_blocks WHERE runId=? ORDER BY rowid').all(run.id) : [],
    interactions: db.prepare('SELECT data FROM interactions WHERE runId=? ORDER BY rowid').all(run.id).map(row => JSON.parse(String(row.data))),
    events,
    coverage: { modelApi: events.some(event => event.type === 'model.request' || event.type === 'model.response') ? 'recorded' : 'unavailable', modelReasoning: 'not_recorded', thinkingSummary: events.some(event => event.type.startsWith('reasoning.')) ? 'recorded' : 'unavailable', rawAudio: 'not_recorded', speechEvents: events.some(event => event.type.startsWith('speech.')) ? 'recorded' : 'unavailable' },
  };
}
