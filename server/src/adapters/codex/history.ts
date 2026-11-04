import { tmpdir } from 'node:os';
import { RpcProcess } from '../rpc-process.js';
import { historySnapshot, historyTime, type HistoryMessage, type HistoryReader, type NativeSession } from '../../domain/history.js';

function metadata(thread: any): NativeSession {
  return { id: thread.id, cwd: thread.cwd, title: thread.name ?? thread.preview, createdAt: historyTime(thread.createdAt), updatedAt: historyTime(thread.updatedAt) };
}
export class CodexHistory implements HistoryReader {
  constructor(private binary: string) {}
  private async connect(signal: AbortSignal) {
    const rpc = new RpcProcess(this.binary, ['app-server'], tmpdir(), false, signal);
    try {
      await rpc.request('initialize', { clientInfo: { name: 'xon-history', version: '0.1.0' }, capabilities: { experimentalApi: true } });
      rpc.send({ method: 'initialized', params: {} }); return rpc;
    } catch (error) { rpc.close(); await rpc.exited; throw error; }
  }
  async *list(cwd: string, signal: AbortSignal) {
    const rpc = await this.connect(signal);
    try {
      let cursor: string | null = null;
      const seen = new Set<string>();
      do {
        signal.throwIfAborted();
        const page = await rpc.request('thread/list', { cwd, cursor, limit: 100, archived: false, sourceKinds: [] });
        for (const t of page.data ?? []) if (t.cwd === cwd) yield metadata(t);
        cursor = page.nextCursor;
        if (cursor && seen.has(cursor)) throw new Error('history_invalid');
        if (cursor) seen.add(cursor);
      } while (cursor);
    } finally { rpc.close(); await rpc.exited; }
  }
  async read(cwd: string, id: string, signal: AbortSignal) {
    const rpc = await this.connect(signal);
    try {
      let before: any;
      try { before = (await rpc.request('thread/read', { threadId: id, includeTurns: false })).thread; }
      catch {
        signal.throwIfAborted();
        throw new Error('history_missing');
      }
      if (!before || before.id !== id) throw new Error('history_missing');
      if (before.cwd !== cwd) throw new Error('history_project_mismatch');
      if (before.status?.type && !['notLoaded', 'idle', 'systemError'].includes(before.status.type)) throw new Error('history_busy');
      const messages: HistoryMessage[] = [];
      let lastTurn: unknown;
      let cursor: string | null = null;
      const cursors = new Set<string>();
      do {
        signal.throwIfAborted();
        const page = await rpc.request('thread/turns/list', { threadId: id, cursor, sortDirection: 'asc', limit: 50, itemsView: 'full' });
        for (const turn of page.data ?? []) {
          lastTurn = turn;
          if (turn.status === 'inProgress') throw new Error('history_busy');
          for (const item of turn.items ?? []) {
            if (item.type === 'userMessage') {
              const text = (item.content ?? []).filter((b: any) => b.type === 'text' || b.type === 'inputText').map((b: any) => b.text ?? '').join('');
              if (text) messages.push({ id: item.id, role: 'user', text, createdAt: historyTime(turn.startedAt) });
            } else if (item.type === 'agentMessage' && typeof item.text === 'string' && item.text) {
              messages.push({ id: item.id, role: 'assistant', text: item.text, createdAt: historyTime(turn.completedAt ?? turn.startedAt) });
            }
          }
        }
        if (messages.length > 100000) throw new Error('history_too_large');
        cursor = page.nextCursor;
        if (cursor && cursors.has(cursor)) throw new Error('history_invalid');
        if (cursor) cursors.add(cursor);
      } while (cursor);
      const after = (await rpc.request('thread/read', { threadId: id, includeTurns: false })).thread;
      if (!after || after.updatedAt !== before.updatedAt || after.cwd !== cwd) throw new Error('history_changed');
      // updatedAt can have second precision. Recheck the tail so a concurrent
      // append in the same second cannot appear to be a stable read.
      const tail = await rpc.request('thread/turns/list', { threadId: id, sortDirection: 'desc', limit: 1, itemsView: 'full' });
      if (JSON.stringify(tail.data?.[0]) !== JSON.stringify(lastTurn)) throw new Error('history_changed');
      return historySnapshot(metadata(after), messages);
    } finally { rpc.close(); await rpc.exited; }
  }
}
