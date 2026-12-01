import type { SDKSessionInfo } from '@anthropic-ai/claude-agent-sdk';
import { historySnapshot, historyTime, type HistoryMessage, type HistoryReader, type NativeSession } from '../../domain/history.js';
import { wireList, wireObject, wireText } from '../native-wire.js';
import { historyByteLimit } from '../history-io.js';

const metadata = (s: SDKSessionInfo): NativeSession => ({ id: s.sessionId, cwd: s.cwd ?? '', title: s.customTitle ?? s.summary, createdAt: historyTime(s.createdAt), updatedAt: historyTime(s.lastModified) });
export class ClaudeHistory implements HistoryReader {
  async *list(cwd: string, signal: AbortSignal) {
    signal.throwIfAborted();
    const { listSessions } = await import('@anthropic-ai/claude-agent-sdk');
    for (let offset = 0; ; offset += 100) {
      signal.throwIfAborted();
      const page = await listSessions({ dir: cwd, includeWorktrees: false, limit: 100, offset });
      for (const s of page) if (s.cwd === cwd) yield metadata(s);
      if (page.length < 100) return;
    }
  }
  async read(cwd: string, id: string, signal: AbortSignal) {
    signal.throwIfAborted();
    const { getSessionInfo, getSessionMessages } = await import('@anthropic-ai/claude-agent-sdk');
    const before = await getSessionInfo(id, { dir: cwd });
    if (!before) throw new Error('history_missing');
    if (before.cwd !== cwd) throw new Error('history_project_mismatch');
    if ((before.fileSize ?? 0) > historyByteLimit) throw new Error('history_too_large');
    const messages: HistoryMessage[] = [], indexes = new Map<string, number>();
    for (let offset = 0; ; offset += 500) {
      signal.throwIfAborted();
      const page = await getSessionMessages(id, { dir: cwd, offset, limit: 500 });
      for (const item of page) {
        if (item.session_id !== id || item.parent_tool_use_id || (item.type !== 'user' && item.type !== 'assistant')) continue;
        const m = wireObject(item.message ?? {}, 'history_invalid');
        const text = typeof m.content === 'string' ? m.content : wireList(m.content ?? [], 'history_invalid')
          .map(block => wireObject(block, 'history_invalid'))
          .filter(block => block.type === 'text')
          .map(block => wireText(block.text, 'history_invalid')).join('');
        if (!text) continue;
        const key = item.type === 'assistant' && typeof m.id === 'string' ? m.id : item.uuid;
        if (!key) throw new Error('history_invalid');
        // Claude can persist several content envelopes for one model message.
        const index = indexes.get(key);
        if (index !== undefined) {
          const previous = messages[index]!;
          if (text.startsWith(previous.text)) previous.text = text;
          else if (!previous.text.startsWith(text)) previous.text += text;
        } else {
          indexes.set(key, messages.length);
          messages.push({ id: key, role: item.type, text, createdAt: historyTime(m.timestamp) });
        }
      }
      if (messages.length > 100000) throw new Error('history_too_large');
      if (page.length < 500) break;
    }
    const after = await getSessionInfo(id, { dir: cwd });
    if (!after || before.lastModified !== after.lastModified || before.fileSize !== after.fileSize) throw new Error('history_changed');
    return historySnapshot(metadata(after), messages);
  }
}
