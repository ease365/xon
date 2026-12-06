import './quiet-sqlite.mjs';
import { existsSync } from 'node:fs';
import { join } from 'node:path';

const { DatabaseSync } = await import('node:sqlite');

export const serviceBusy = '仍有执行中任务、后台任务、待确认操作、助手事项或历史同步；请在手机完成或停止后重试。';

function databaseFile(directory) {
  return directory && join(directory, 'xon.sqlite');
}
/** Read-only administrative check. Never construct Store here: it migrates. */
export async function requireIdle(config, runningDataDir = config.dataDir) {
  for (const dataDir of new Set([runningDataDir, config.dataDir])) {
    const file = databaseFile(dataDir);
    if (!file || !existsSync(file)) continue;
    const { hasBlockingWork } = await import('../../server/dist/src/storage/task-activity.mjs');
    const db = new DatabaseSync(file, { readOnly: true });
    try { if (hasBlockingWork(db)) throw new Error(serviceBusy); }
    finally { db.close(); }
  }
}

// Older servers cannot reserve intake themselves. Keep a SQLite write
// reservation through process exit so an idle observation cannot race a commit.
export async function reserveLegacyShutdown(config, runningDataDir) {
  const dataDir = runningDataDir ?? config.dataDir;
  const file = databaseFile(dataDir);
  if (!file) return () => {};
  if (!existsSync(file)) throw new Error('无法核对运行中服务的数据库，已取消停止或重启。');
  if (config.dataDir !== dataDir) await requireIdle(config);
  const { hasBlockingWork } = await import('../../server/dist/src/storage/task-activity.mjs');
  const db = new DatabaseSync(file);
  try {
    db.exec('BEGIN IMMEDIATE');
    if (hasBlockingWork(db)) throw new Error(serviceBusy);
    return () => db.close();
  } catch (error) {
    db.close();
    if (error.errcode === 5) throw new Error(serviceBusy);
    throw error;
  }
}
export async function requireDatabaseVersion(config, expected, allowOlder = false) {
  const file = config.dataDir && join(config.dataDir, 'xon.sqlite');
  if (!file || !existsSync(file)) return;
  const { readSchemaVersion, supportsSchemaVersion } = await import('../../server/dist/src/storage/schema-version.mjs');
  const db = new DatabaseSync(file, { readOnly: true });
  try {
    if (!supportsSchemaVersion(readSchemaVersion(db), expected, allowOlder)) throw new Error(allowOlder ? '数据库版本比安装包更新，不能安装此旧版本。' : '数据库与已安装版本不同，请先在任务结束后运行 xon restart，再生成配对码。');
  }
  finally { db.close(); }
}
