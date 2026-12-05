import './quiet-sqlite.mjs';
import { existsSync } from 'node:fs';
import { join } from 'node:path';

const { DatabaseSync } = await import('node:sqlite');

/** Read-only administrative check. Never construct Store here: it migrates. */
export function taskState(config) {
  const file = config.dataDir && join(config.dataDir, 'xon.sqlite');
  if (!file || !existsSync(file)) return { runs: 0, background: 0, interactions: 0, historySync: 0, assistant: 0 };
  const db = new DatabaseSync(file, { readOnly: true });
  try {
    const has = name => !!db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?").get(name);
    const count = sql => Number(Object.values(db.prepare(sql).get())[0]);
    return {
      runs: has('runs') ? count("SELECT COUNT(*) FROM runs WHERE status IN ('queued','starting','running','waiting_approval','waiting_input','cancelling')") : 0,
      background: has('events') ? count("SELECT COALESCE(SUM(COALESCE(json_extract(data,'$.payload.count'),0)),0) FROM (SELECT data,ROW_NUMBER() OVER(PARTITION BY conversationId ORDER BY seq DESC) n FROM events WHERE json_extract(data,'$.type')='session.background') WHERE n=1") : 0,
      interactions: has('interactions') ? count("SELECT COUNT(*) FROM interactions WHERE json_extract(data,'$.status')='pending'") : 0,
      assistant: (has('assistant_tasks') ? count("SELECT COUNT(*) FROM assistant_tasks WHERE status IN ('queued','running','waiting','reviewing')") : 0)
        + (has('assistant_turns') ? count("SELECT COUNT(*) FROM assistant_turns WHERE json_extract(data,'$.status')='received'") : 0),
      historySync: has('history_sync_jobs') ? count("SELECT COUNT(*) FROM history_sync_jobs WHERE json_extract(data,'$.status') IN ('queued','running')") : 0,
    };
  } finally { db.close(); }
}
export function requireIdle(config, runningDataDir = config.dataDir) {
  for (const dataDir of new Set([runningDataDir, config.dataDir])) {
    const state = taskState({ dataDir });
    if (Object.values(state).some(n => n > 0)) {
      throw new Error('仍有执行中任务、后台任务、待确认操作、助手事项或历史同步；请在手机完成或停止后重试。');
    }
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
