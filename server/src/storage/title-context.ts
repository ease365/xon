import type { DatabaseSync } from 'node:sqlite';
import { DomainError, type Run, type TitleRequest } from '../domain/types.js';

export class TitleContextRepository {
  constructor(private db: DatabaseSync) {}
  suggestion(id: string, model: string): TitleRequest {
    const first = this.db.prepare('SELECT id,substr(prompt,1,500) AS prompt,attachments FROM runs WHERE conversationId=? ORDER BY rowid LIMIT 1').get(id);
    if (!first) throw new DomainError('title_context_empty', 409);
    const recent = this.db.prepare('SELECT id,substr(prompt,1,500) AS prompt,attachments FROM runs WHERE conversationId=? AND id!=? ORDER BY rowid DESC LIMIT 3').all(id, String(first.id)).reverse();
    const clip = (value: string, limit: number) => [...value].slice(0, limit).join('');
    const turn = (run: Record<string, unknown>) => ({
      question: clip(String(run.prompt).trim() || (JSON.parse(String(run.attachments ?? '[]')) as { name: string }[]).map(a => a.name).join('、'), 500),
      answer: clip(this.db.prepare("SELECT substr(text,1,1000) AS text FROM messages WHERE runId=? AND role='assistant' AND complete=1 ORDER BY rowid DESC LIMIT 8").all(String(run.id)).reverse().map(m => String(m.text)).join('\n\n'), 1000),
    });
    return { ...turn(first), recentTurns: recent.map(turn), model };
  }
  automatic(run: Run): TitleRequest {
    const text = (value: string, limit: number) => [...value].slice(0, limit).join('');
    const answer = this.db.prepare("SELECT text FROM messages WHERE runId=? AND role='assistant' ORDER BY rowid").all(run.id).map(m => String(m.text)).join('\n\n');
    if (!answer.trim()) throw new Error('title_empty_answer');
    return { question: text(run.prompt.trim() || run.attachments?.map(a => a.name).join('、') || '', 2000), answer: text(answer, 4000), model: run.model ?? 'default' };
  }
}
