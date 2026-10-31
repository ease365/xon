import { createHash, randomUUID } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { basename, dirname, extname, join } from 'node:path';
import { tmpdir } from 'node:os';
import type { DatabaseSync } from 'node:sqlite';
import { DomainError } from '../domain/types.js';

export const attachmentLimit = 10 * 1024 * 1024;
export const attachmentCount = 5;
export interface Attachment { id: string; name: string; mediaType: string; size: number; path: string; sha256: string }
export class Attachments {
  readonly root: string;
  constructor(private db: DatabaseSync, private databasePath: string) {
    this.root = databasePath === ':memory:' ? mkdtempSync(join(tmpdir(), 'xon-attachments-')) : join(dirname(databasePath), `${basename(databasePath)}.attachments`);
  }
  put(conversationId: string, id: string, name: string, mediaType: string, base64: string): Attachment {
    if (!/^[0-9a-f-]{36}$/.test(id) || !name.trim() || name.length > 160 || /[\x00-\x1f/\\]/.test(name) || name === '.' || name === '..') throw new DomainError('invalid_attachment');
    if (!base64 || base64.length > Math.ceil(attachmentLimit / 3) * 4) throw new DomainError('invalid_attachment');
    const bytes = Buffer.from(base64, 'base64');
    if (bytes.toString('base64') !== base64) throw new DomainError('invalid_attachment');
    if (!bytes.length || bytes.length > attachmentLimit) throw new DomainError('attachment_too_large', 413);
    const sha256 = createHash('sha256').update(bytes).digest('hex');
    const old = this.db.prepare('SELECT conversationId,data FROM attachments WHERE id=?').get(id);
    if (old) {
      const previous = JSON.parse(String(old.data)) as Attachment;
      if (old.conversationId !== conversationId || previous.sha256 !== sha256 || previous.name !== name || previous.mediaType !== mediaType) throw new DomainError('attachment_conflict', 409);
      return previous;
    }
    // Every original name is isolated in a generated private directory.
    const directory = join(this.root, randomUUID());
    mkdirSync(directory, { recursive: true, mode: 0o700 });
    const extension = /^\.[a-zA-Z0-9]{1,16}$/.test(extname(name)) ? extname(name) : '';
    const value = { id, name, mediaType, size: bytes.length, path: join(directory, `attachment${extension}`), sha256 };
    try {
      writeFileSync(value.path, bytes, { flag: 'wx', mode: 0o600 });
      this.db.prepare('INSERT INTO attachments VALUES(?,?,?)').run(id, conversationId, JSON.stringify(value));
    } catch (error) { rmSync(directory, { recursive: true, force: true }); throw error; }
    return value;
  }
  resolve(conversationId: string, ids: string[]): Attachment[] {
    if (ids.length > attachmentCount || new Set(ids).size !== ids.length) throw new DomainError('invalid_attachment');
    return ids.map(id => {
      const row = this.db.prepare('SELECT data FROM attachments WHERE conversationId=? AND id=?').get(conversationId, id);
      if (!row) throw new DomainError('attachment_not_found', 404);
      const value = JSON.parse(String(row.data)) as Attachment;
      try {
        if (createHash('sha256').update(readFileSync(value.path)).digest('hex') !== value.sha256) throw new Error('changed');
      } catch { throw new DomainError('attachment_unavailable', 409); }
      return value;
    });
  }
  prune() {
    const keep = new Set(this.db.prepare('SELECT data FROM attachments').all().map(row => dirname((JSON.parse(String(row.data)) as Attachment).path)));
    try {
      for (const entry of readdirSync(this.root, { withFileTypes: true })) {
        const path = join(this.root, entry.name);
        if (!keep.has(path)) rmSync(path, { recursive: true, force: true });
      }
    } catch { /* Retry orphan cleanup after the next deletion or restart. */ }
  }
  close() { if (this.databasePath === ':memory:') rmSync(this.root, { recursive: true, force: true }); }
}
