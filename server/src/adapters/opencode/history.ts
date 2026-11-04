import { historyCommand } from '../history-io.js';
import { historySnapshot, historyTime, type HistoryMessage, type HistoryReader, type NativeSession } from '../../domain/history.js';

export class OpenCodeHistory implements HistoryReader {
  constructor(private binary: string) {}
  private api(cwd: string, operation: string, params: Record<string, string>, signal: AbortSignal) {
    return historyCommand(this.binary, ['api', '--standalone', operation, ...Object.entries(params).flatMap(([key, value]) => ['--param', `${key}=${value}`])], cwd, signal);
  }
  private async metadata(cwd: string, s: any, signal: AbortSignal): Promise<NativeSession> {
    const location = s.location?.directory ?? s.directory;
    // A location reference can contain an ID instead of the absolute directory.
    // In that case the server's directory filter is authoritative; session.get
    // is separately checked against the directory-scoped list before reading.
    return { id: s.id, cwd: typeof location === 'string' ? location : cwd, title: s.title, createdAt: historyTime(s.time?.created), updatedAt: historyTime(s.time?.updated) };
  }
  async *list(cwd: string, signal: AbortSignal) {
    let cursor: string | undefined;
    const seen = new Set<string>();
    do {
      const page = await this.api(cwd, 'session.list', { directory: cwd, parentID: 'null', archived: 'false', limit: '100', ...(cursor ? { cursor } : { order: 'asc' }) }, signal);
      if (!Array.isArray(page.data)) throw new Error('history_invalid');
      for (const s of page.data) yield await this.metadata(cwd, s, signal);
      cursor = page.cursor?.next;
      if (cursor && seen.has(cursor)) throw new Error('history_invalid');
      if (cursor) seen.add(cursor);
    } while (cursor);
  }
  async read(cwd: string, id: string, signal: AbortSignal) {
    let discovered: NativeSession | undefined;
    for await (const s of this.list(cwd, signal)) if (s.id === id) { discovered = s; break; }
    if (!discovered) throw new Error('history_missing');
    const before = (await this.api(cwd, 'session.get', { sessionID: id }, signal)).data;
    if (!before || before.id !== id) throw new Error('history_missing');
    if (before.time?.busy && before.time.busy > (before.time.idle ?? 0)) throw new Error('history_busy');
    const messages: HistoryMessage[] = [];
    let cursor: string | undefined;
    const cursors = new Set<string>();
    do {
      const page = await this.api(cwd, 'session.message.list', { sessionID: id, limit: '100', ...(cursor ? { cursor } : { order: 'asc' }) }, signal);
      if (!Array.isArray(page.data)) throw new Error('history_invalid');
      for (const m of page.data) {
        const createdAt = historyTime(m.time?.created);
        if (m.type === 'user' && typeof m.text === 'string' && m.text) messages.push({ id: m.id, role: 'user', text: m.text, createdAt });
        if (m.type === 'assistant') {
          if (!m.time?.completed) throw new Error('history_busy');
          let part = 0, text = '';
          const flush = () => { if (text) messages.push({ id: `${m.id}:text:${part++}`, role: 'assistant', text, createdAt }); text = ''; };
          for (const block of m.content ?? []) {
            if (block.type === 'text' && typeof block.text === 'string') text += block.text;
            else if (block.type === 'tool') flush();
          }
          flush();
        }
      }
      if (messages.length > 100000) throw new Error('history_too_large');
      cursor = page.cursor?.next;
      if (cursor && cursors.has(cursor)) throw new Error('history_invalid');
      if (cursor) cursors.add(cursor);
    } while (cursor);
    const after = (await this.api(cwd, 'session.get', { sessionID: id }, signal)).data;
    if (!after || before.time?.updated !== after.time?.updated) throw new Error('history_changed');
    return historySnapshot({ ...discovered, ...await this.metadata(cwd, after, signal) }, messages);
  }
}
