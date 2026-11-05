import { optionalWireText, wireList, wireObject, wireText } from '../native-wire.js';
import { historyCommand } from '../history-io.js';
import { historySnapshot, historyTime, type HistoryMessage, type HistoryReader, type NativeSession } from '../../domain/history.js';

const historyObject = (value: unknown) => wireObject(value, 'history_invalid');
const historyText = (value: unknown) => wireText(value, 'history_invalid');
const historyList = (value: unknown) => wireList(value, 'history_invalid');

function nextCursor(page: Record<string, unknown>) {
  return optionalWireText(historyObject(page.cursor ?? {}).next, 'history_invalid');
}

export class OpenCodeHistory implements HistoryReader {
  constructor(private binary: string) {}
  private async api(cwd: string, operation: string, params: Record<string, string>, signal: AbortSignal) {
    return historyObject(await historyCommand(this.binary, ['api', '--standalone', operation, ...Object.entries(params).flatMap(([key, value]) => ['--param', `${key}=${value}`])], cwd, signal));
  }
  private metadata(cwd: string, s: Record<string, unknown>): NativeSession {
    const location = historyObject(s.location ?? {}).directory ?? s.directory;
    const time = historyObject(s.time ?? {});
    // A location reference can contain an ID instead of the absolute directory.
    // In that case the server's directory filter is authoritative; session.get
    // is separately checked against the directory-scoped list before reading.
    return { id: historyText(s.id), cwd: typeof location === 'string' ? location : cwd, title: optionalWireText(s.title, 'history_invalid'), createdAt: historyTime(time.created), updatedAt: historyTime(time.updated) };
  }
  async *list(cwd: string, signal: AbortSignal) {
    let cursor: string | undefined;
    const seen = new Set<string>();
    do {
      const page = await this.api(cwd, 'session.list', { directory: cwd, parentID: 'null', archived: 'false', limit: '100', ...(cursor ? { cursor } : { order: 'asc' }) }, signal);
      for (const session of historyList(page.data)) yield this.metadata(cwd, historyObject(session));
      cursor = nextCursor(page);
      if (cursor && seen.has(cursor)) throw new Error('history_invalid');
      if (cursor) seen.add(cursor);
    } while (cursor);
  }
  async read(cwd: string, id: string, signal: AbortSignal) {
    let discovered: NativeSession | undefined;
    for await (const s of this.list(cwd, signal)) if (s.id === id) { discovered = s; break; }
    if (!discovered) throw new Error('history_missing');
    const read = async () => historyObject((await this.api(cwd, 'session.get', { sessionID: id }, signal)).data ?? {});
    const before = await read();
    if (before.id !== id) throw new Error('history_missing');
    const beforeTime = historyObject(before.time ?? {});
    if (typeof beforeTime.busy === 'number' && beforeTime.busy > (typeof beforeTime.idle === 'number' ? beforeTime.idle : 0)) throw new Error('history_busy');
    const messages: HistoryMessage[] = [];
    let cursor: string | undefined;
    const cursors = new Set<string>();
    do {
      const page = await this.api(cwd, 'session.message.list', { sessionID: id, limit: '100', ...(cursor ? { cursor } : { order: 'asc' }) }, signal);
      for (const value of historyList(page.data)) {
        const m = historyObject(value);
        const time = historyObject(m.time ?? {});
        const createdAt = historyTime(time.created);
        if (m.type === 'user' && typeof m.text === 'string' && m.text) messages.push({ id: historyText(m.id), role: 'user', text: m.text, createdAt });
        if (m.type === 'assistant') {
          if (!historyTime(time.completed)) throw new Error('history_busy');
          const messageId = historyText(m.id);
          let part = 0, text = '';
          const flush = () => { if (text) messages.push({ id: `${messageId}:text:${part++}`, role: 'assistant', text, createdAt }); text = ''; };
          for (const value of historyList(m.content ?? [])) {
            const block = historyObject(value);
            if (block.type === 'text' && typeof block.text === 'string') text += block.text;
            else if (block.type === 'tool') flush();
          }
          flush();
        }
      }
      if (messages.length > 100000) throw new Error('history_too_large');
      cursor = nextCursor(page);
      if (cursor && cursors.has(cursor)) throw new Error('history_invalid');
      if (cursor) cursors.add(cursor);
    } while (cursor);
    const after = await read();
    if (after.id !== id || beforeTime.updated !== historyObject(after.time ?? {}).updated) throw new Error('history_changed');
    return historySnapshot({ ...discovered, ...this.metadata(cwd, after) }, messages);
  }
}
