import { tmpdir } from 'node:os';
import { optionalWireText, wireList, wireObject, wireText } from '../native-wire.js';
import { RpcProcess } from '../rpc-process.js';
import { historySnapshot, historyTime, type HistoryMessage, type HistoryReader, type NativeSession } from '../../domain/history.js';

const historyObject = (value: unknown) => wireObject(value, 'history_invalid');
const historyText = (value: unknown) => wireText(value, 'history_invalid');
const historyList = (value: unknown) => wireList(value, 'history_invalid');

function metadata(thread: Record<string, unknown>): NativeSession {
  return {
    id: historyText(thread.id),
    cwd: historyText(thread.cwd),
    title: optionalWireText(thread.name ?? thread.preview, 'history_invalid'),
    createdAt: historyTime(thread.createdAt),
    updatedAt: historyTime(thread.updatedAt),
  };
}

function pageOf(value: unknown) {
  const page = historyObject(value);
  return { data: historyList(page.data), nextCursor: optionalWireText(page.nextCursor, 'history_invalid') ?? null };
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
        const page = pageOf(await rpc.request('thread/list', { cwd, cursor, limit: 100, archived: false, sourceKinds: [] }));
        for (const value of page.data) {
          const session = metadata(historyObject(value));
          if (session.cwd === cwd) yield session;
        }
        cursor = page.nextCursor;
        if (cursor && seen.has(cursor)) throw new Error('history_invalid');
        if (cursor) seen.add(cursor);
      } while (cursor);
    } finally { rpc.close(); await rpc.exited; }
  }
  async read(cwd: string, id: string, signal: AbortSignal) {
    const rpc = await this.connect(signal);
    try {
      const read = () => rpc.request('thread/read', { threadId: id, includeTurns: false });
      let raw: unknown;
      try { raw = await read(); }
      catch {
        signal.throwIfAborted();
        throw new Error('history_missing');
      }
      const before = historyObject(historyObject(raw).thread ?? {});
      if (before.id !== id) throw new Error('history_missing');
      if (before.cwd !== cwd) throw new Error('history_project_mismatch');
      const status = optionalWireText(historyObject(before.status ?? {}).type, 'history_invalid');
      if (status && !['notLoaded', 'idle', 'systemError'].includes(status)) throw new Error('history_busy');
      const messages: HistoryMessage[] = [];
      let lastTurn: unknown;
      let cursor: string | null = null;
      const cursors = new Set<string>();
      do {
        signal.throwIfAborted();
        const page = pageOf(await rpc.request('thread/turns/list', { threadId: id, cursor, sortDirection: 'asc', limit: 50, itemsView: 'full' }));
        for (const value of page.data) {
          const turn = historyObject(value);
          lastTurn = value;
          if (turn.status === 'inProgress') throw new Error('history_busy');
          for (const value of historyList(turn.items ?? [])) {
            const item = historyObject(value);
            if (item.type === 'userMessage') {
              const text = historyList(item.content ?? []).map(historyObject)
                .filter(block => block.type === 'text' || block.type === 'inputText')
                .map(block => historyText(block.text)).join('');
              if (text) messages.push({ id: historyText(item.id), role: 'user', text, createdAt: historyTime(turn.startedAt) });
            } else if (item.type === 'agentMessage' && typeof item.text === 'string' && item.text) {
              messages.push({ id: historyText(item.id), role: 'assistant', text: item.text, createdAt: historyTime(turn.completedAt ?? turn.startedAt) });
            }
          }
        }
        if (messages.length > 100000) throw new Error('history_too_large');
        cursor = page.nextCursor;
        if (cursor && cursors.has(cursor)) throw new Error('history_invalid');
        if (cursor) cursors.add(cursor);
      } while (cursor);
      const after = historyObject(historyObject(await read()).thread ?? {});
      if (after.id !== id || after.updatedAt !== before.updatedAt || after.cwd !== cwd) throw new Error('history_changed');
      // updatedAt can have second precision. Recheck the tail so a concurrent
      // append in the same second cannot appear to be a stable read.
      const tail = pageOf(await rpc.request('thread/turns/list', { threadId: id, sortDirection: 'desc', limit: 1, itemsView: 'full' }));
      if (JSON.stringify(tail.data?.[0]) !== JSON.stringify(lastTurn)) throw new Error('history_changed');
      return historySnapshot(metadata(after), messages);
    } finally { rpc.close(); await rpc.exited; }
  }
}
