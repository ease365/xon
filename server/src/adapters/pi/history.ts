import { readdir, realpath, lstat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import { wireList, wireObject, wireText } from '../native-wire.js';
import { readHistoryFile, readHistoryHeader } from '../history-io.js';
import { historySnapshot, historyTime, type HistoryMessage, type HistoryReader, type NativeSession } from '../../domain/history.js';

const historyObject = (value: unknown) => wireObject(value, 'history_invalid');
const historyText = (value: unknown) => wireText(value, 'history_invalid');

interface PiHistoryEntry {
  id: string;
  parentId: string | null;
  value: Record<string, unknown>;
}

/** Read-only session tree projection. Never call SessionManager.open: it can migrate files. */
export class PiHistory implements HistoryReader {
  private directory(cwd: string) {
    return process.env.PI_CODING_AGENT_SESSION_DIR ?? join(process.env.PI_CODING_AGENT_DIR ?? join(homedir(), '.pi/agent'), 'sessions', `--${cwd.replace(/^[/\\]/, '').replace(/[/\\:]/g, '-')}--`);
  }
  private async files(cwd: string) {
    try {
      const directory = await realpath(this.directory(cwd));
      return (await readdir(directory, { withFileTypes: true })).filter(e => e.isFile() && e.name.endsWith('.jsonl')).map(e => join(directory, e.name));
    } catch (error) { if ((error as NodeJS.ErrnoException).code === 'ENOENT') return []; throw error; }
  }
  async *list(cwd: string, signal: AbortSignal) {
    for (const path of await this.files(cwd)) {
      signal.throwIfAborted();
      try {
        const { header: raw, mtime } = await readHistoryHeader(path, signal);
        const header = historyObject(raw);
        if (header.type !== 'session' || typeof header.id !== 'string') throw new Error('history_invalid');
        if (header.cwd === cwd) yield { id: header.id, cwd, createdAt: historyTime(header.timestamp), updatedAt: historyTime(mtime) };
      } catch {
        signal.throwIfAborted();
        yield { id: `unreadable:${createHash('sha256').update(path).digest('hex')}`, cwd, readError: 'history_invalid' };
      }
    }
  }
  async read(cwd: string, id: string, signal: AbortSignal) {
    for (const path of await this.files(cwd)) {
      let candidate: Record<string, unknown>;
      try { candidate = historyObject((await readHistoryHeader(path, signal)).header); } catch { signal.throwIfAborted(); continue; }
      if (candidate?.id !== id) continue;
      const raw = await readHistoryFile(path, signal);
      const lines = raw.text.split('\n').filter(line => line.trim());
      const header = historyObject(JSON.parse(lines[0] ?? 'null'));
      if (header.type !== 'session' || header.id !== id) throw new Error('history_changed');
      if (header.cwd !== cwd) throw new Error('history_project_mismatch');
      if (header.version !== 2 && header.version !== 3) throw new Error('history_invalid');
      const entries = new Map<string, PiHistoryEntry>();
      let leaf: string | null = null;
      try {
        for (const line of lines.slice(1)) {
          const value = historyObject(JSON.parse(line));
          const entryId = historyText(value.id);
          const parentId = value.parentId == null ? null : historyText(value.parentId);
          if (!entryId || entries.has(entryId)) throw new Error('history_invalid');
          entries.set(entryId, { id: entryId, parentId, value });
          leaf = entryId;
        }
      } catch { throw new Error('history_invalid'); }
      const branch: PiHistoryEntry[] = [], seen = new Set<string>();
      while (leaf) {
        signal.throwIfAborted();
        const entry = entries.get(leaf);
        if (seen.has(leaf) || !entry) throw new Error('history_invalid');
        seen.add(leaf);
        branch.push(entry);
        leaf = entry.parentId;
      }
      branch.reverse();
      const edits = new Map<string, Record<string, unknown> | null>();
      for (const { value } of branch) {
        if (value.type === 'context_edit') {
          edits.set(historyText(value.targetId), value.replacement === null ? null : historyObject(value.replacement));
        }
      }
      const messages: HistoryMessage[] = [];
      for (const entry of branch) {
        if (entry.value.type !== 'message') continue;
        const message = historyObject(entry.value.message);
        const role = message.role;
        if (role !== 'user' && role !== 'assistant') continue;
        const edit = edits.get(entry.id);
        if (edit === null) continue;
        const content = edit ? edit.content : message.content;
        const text = typeof content === 'string' ? content : wireList(content ?? [], 'history_invalid')
          .map(historyObject).filter(block => block.type === 'text').map(block => historyText(block.text)).join('');
        if (text) messages.push({ id: entry.id, role, text, createdAt: historyTime(entry.value.timestamp ?? message.timestamp) });
      }
      const after = await lstat(path);
      if (`${after.ino}:${after.size}:${after.mtimeMs}` !== raw.stamp) throw new Error('history_changed');
      const name = [...entries.values()].reverse().find(e => e.value.type === 'session_info' && typeof e.value.name === 'string')?.value.name;
      const session: NativeSession = { id, cwd, title: typeof name === 'string' ? name : undefined, createdAt: historyTime(header.timestamp), updatedAt: historyTime(raw.mtime) };
      return historySnapshot(session, messages);
    }
    throw new Error('history_missing');
  }
}
