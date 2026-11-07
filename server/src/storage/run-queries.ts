import type { DatabaseSync } from 'node:sqlite';
import { activeStatuses, type ApprovalMode, type Run } from '../domain/types.js';

// Read helpers only. Submit/status/event/interaction transactions remain in Store.
export class RunQueries {
  constructor(private db: DatabaseSync) {}
  byRequest(conversationId: string, requestId: string): { id: string } | undefined {
    return this.db.prepare('SELECT id FROM runs WHERE conversationId=? AND requestId=?').get(conversationId, requestId) as { id: string } | undefined;
  }
  conversationId(id: string): string | undefined {
    return this.db.prepare('SELECT conversationId FROM runs WHERE id=?').get(id)?.conversationId as string | undefined;
  }
  activeIds(): string[] {
    return this.db.prepare(`SELECT id FROM runs WHERE status IN (${activeStatuses.map(() => '?').join(',')})`).all(...activeStatuses).map(row => String(row.id));
  }
  effectiveApprovalMode(run: Run): ApprovalMode {
    const event = this.db.prepare("SELECT data FROM events WHERE conversationId=? AND json_extract(data,'$.runId')=? AND json_extract(data,'$.type')='approval.mode' ORDER BY seq DESC LIMIT 1").get(run.conversationId, run.id);
    return event ? JSON.parse(String(event.data)).payload.mode : run.approvalMode ?? 'ask';
  }
  speechEventCount(id: string): number {
    return Number(this.db.prepare("SELECT count(*) AS count FROM events WHERE json_extract(data,'$.runId')=? AND json_extract(data,'$.type') LIKE 'speech.%'").get(id)!.count);
  }
  recentAnswer(runId: string) {
    return this.db.prepare("SELECT substr(text,-12000) AS text FROM messages WHERE runId=? AND role='assistant' ORDER BY rowid DESC LIMIT 16")
      .all(runId).reverse().map(row => String(row.text)).join('\n').slice(-12000);
  }
  hasPendingInteractions(id: string): boolean {
    return !!this.db.prepare("SELECT 1 FROM interactions WHERE runId=? AND json_extract(data,'$.status')='pending' LIMIT 1").get(id);
  }
}
