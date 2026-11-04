import { readdir, realpath, lstat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import { readHistoryFile, readHistoryHeader } from '../history-io.js';
import { historySnapshot, historyTime, type HistoryMessage, type HistoryReader, type NativeSession } from '../../domain/history.js';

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
        const { header, mtime } = await readHistoryHeader(path, signal);
        if (header?.type !== 'session' || typeof header.id !== 'string') throw new Error('history_invalid');
        if (header.cwd === cwd) yield { id: header.id, cwd, createdAt: historyTime(header.timestamp), updatedAt: historyTime(mtime) };
      } catch {
        signal.throwIfAborted();
        yield { id: `unreadable:${createHash('sha256').update(path).digest('hex')}`, cwd, readError: 'history_invalid' };
      }
    }
  }
  async read(cwd: string, id: string, signal: AbortSignal) {
    for (const path of await this.files(cwd)) {
      let candidate: any;
      try { candidate = (await readHistoryHeader(path, signal)).header; } catch { signal.throwIfAborted(); continue; }
      if (candidate?.id !== id) continue;
      const raw = await readHistoryFile(path, signal);
      const lines = raw.text.split('\n').filter(line => line.trim());
      let header: any;
      try { header = JSON.parse(lines[0] ?? 'null'); } catch { continue; }
      if (header?.id !== id) continue;
      if (header.cwd !== cwd) throw new Error('history_project_mismatch');
      if (![2, 3].includes(header.version)) throw new Error('history_invalid');
      const entries = new Map<string, any>(); let leaf: string | null = null;
      try {
        for (const line of lines.slice(1)) {
          const e = JSON.parse(line);
          if (typeof e.id !== 'string' || entries.has(e.id)) throw new Error();
          entries.set(e.id, e); leaf = e.id;
        }
      } catch { throw new Error('history_invalid'); }
      const branch: any[] = [], seen = new Set<string>();
      while (leaf) {
        signal.throwIfAborted();
        if (seen.has(leaf) || !entries.has(leaf)) throw new Error('history_invalid');
        seen.add(leaf); const e = entries.get(leaf); branch.push(e);
        leaf = e.parentId;
      }
      branch.reverse();
      const edits = new Map<string, any>();
      for (const e of branch) if (e.type === 'context_edit') edits.set(e.targetId, e.replacement);
      const messages: HistoryMessage[] = [];
      for (const e of branch) {
        if (e.type !== 'message' || !['user', 'assistant'].includes(e.message?.role)) continue;
        if (edits.has(e.id) && edits.get(e.id) === null) continue;
        const content = edits.has(e.id) ? edits.get(e.id)?.content : e.message.content;
        const text = typeof content === 'string' ? content : Array.isArray(content) ? content.filter((b: any) => b.type === 'text' && typeof b.text === 'string').map((b: any) => b.text).join('') : '';
        if (text) messages.push({ id: e.id, role: e.message.role, text, createdAt: historyTime(e.timestamp ?? e.message.timestamp) });
      }
      const after = await lstat(path);
      if (`${after.ino}:${after.size}:${after.mtimeMs}` !== raw.stamp) throw new Error('history_changed');
      const name = [...entries.values()].reverse().find(e => e.type === 'session_info' && typeof e.name === 'string')?.name;
      const session: NativeSession = { id, cwd, title: name, createdAt: historyTime(header.timestamp), updatedAt: historyTime(raw.mtime) };
      return historySnapshot(session, messages);
    }
    throw new Error('history_missing');
  }
}
