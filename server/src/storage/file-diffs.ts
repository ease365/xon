import type { DatabaseSync } from 'node:sqlite';
import type { FilePatch } from '../domain/file-diffs.js';
import { DomainError } from '../domain/types.js';

const retentionMs = 30 * 24 * 60 * 60 * 1000;

export class FileDiffRepository {
  private cleanup: ReturnType<typeof setInterval>;
  constructor(private db: DatabaseSync) {
    this.prune();
    this.cleanup = setInterval(() => {
      try { this.prune(); } catch { /* Retry on the next cleanup. */ }
    }, 60 * 60 * 1000).unref();
  }
  close() { clearInterval(this.cleanup); }

  put(runId: string, deviceId: string, patches: FilePatch[]) {
    if (!patches.length) return;
    const expiresAt = Date.now() + retentionMs;
    const insert = this.db.prepare('INSERT INTO run_file_diffs(runId,fileIndex,deviceId,expiresAt,patch) VALUES(?,?,?,?,?)');
    for (const { fileIndex, patch } of patches) insert.run(runId, fileIndex, deviceId, expiresAt, patch);
  }

  get(conversationId: string, runId: string, fileIndex: number, deviceId: string) {
    const now = Date.now();
    const result = this.db.prepare(`SELECT d.expiresAt,
      CASE WHEN d.expiresAt > ? THEN d.patch END AS patch
      FROM run_file_diffs d JOIN runs r ON r.id=d.runId
      WHERE r.conversationId=? AND d.runId=? AND d.fileIndex=? AND d.deviceId=?`)
      .get(now, conversationId, runId, fileIndex, deviceId);
    if (!result) throw new DomainError('file_diff_unavailable', 404);
    if (Number(result.expiresAt) <= now) throw new DomainError('file_diff_expired', 410);
    if (typeof result.patch !== 'string') throw new DomainError('file_diff_unavailable', 404);
    return { patch: result.patch };
  }

  prune() {
    // Keep the device-scoped index so old lists can distinguish expiry from unavailability.
    this.db.prepare('UPDATE run_file_diffs SET patch=NULL WHERE patch IS NOT NULL AND expiresAt<=?').run(Date.now());
  }
}
