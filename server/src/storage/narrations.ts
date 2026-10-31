import type { DatabaseSync } from 'node:sqlite';
import type { AgentEvent } from '../domain/types.js';

export interface Narration {
  id: string; conversationId: string; runId: string; text: string;
  status: 'streaming' | 'completed' | 'failed' | 'cancelled';
  sourceStartSeq: number; sourceEndSeq: number; createdAt: string;
}

// Called inside the same Store transaction as the durable envelope.
export class NarrationRepository {
  constructor(private db: DatabaseSync) {}
  list(conversationId: string): Narration[] {
    return this.db.prepare('SELECT * FROM narrations WHERE conversationId=? ORDER BY rowid').all(conversationId) as unknown as Narration[];
  }
  record(conversationId: string, runId: string, event: AgentEvent) {
    const { narrationId, text, sourceStartSeq, sourceEndSeq } = event.payload;
    if (typeof narrationId !== 'string') throw new Error('invalid_narration');
    const status = event.type === 'narration.delta' ? 'streaming' : event.type.slice('narration.'.length);
    this.db.prepare(`INSERT INTO narrations VALUES(?,?,?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET text=CASE WHEN ? THEN narrations.text || excluded.text ELSE narrations.text END,status=excluded.status,sourceEndSeq=excluded.sourceEndSeq`)
      .run(narrationId, conversationId, runId, typeof text === 'string' ? text : '', status,
        Number(sourceStartSeq ?? 0), Number(sourceEndSeq ?? 0), new Date().toISOString(), event.type === 'narration.delta' ? 1 : 0);
  }
  recent(conversationId: string, beforeRunId: string) {
    const runs = this.db.prepare(`SELECT id,prompt FROM runs WHERE conversationId=? AND id!=?
      AND rowid < (SELECT rowid FROM runs WHERE id=?) ORDER BY rowid DESC LIMIT 3`).all(conversationId, beforeRunId, beforeRunId);
    return runs.reverse().map(run => ({ question: String(run.prompt).slice(0,2000),
      narration: this.db.prepare('SELECT text,status FROM narrations WHERE runId=? ORDER BY rowid').all(String(run.id))
        .map(row => ({ text: String(row.text).slice(0,4000), status: row.status })) }));
  }
  recover() {
    const rows = this.db.prepare("SELECT * FROM narrations WHERE status='streaming'").all() as unknown as Narration[];
    this.db.prepare("UPDATE narrations SET status='cancelled' WHERE status='streaming'").run();
    return rows;
  }
}
