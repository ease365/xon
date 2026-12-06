/** @param {import('node:sqlite').DatabaseSync} db */
export function hasBlockingWork(db) {
  const exists = (table, query) =>
    Boolean(db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name=?").get(table) &&
      db.prepare(query).get());
  return exists('runs', "SELECT 1 FROM runs WHERE status IN ('queued','starting','running','waiting_approval','waiting_input','cancelling') LIMIT 1") ||
    exists('interactions', "SELECT 1 FROM interactions WHERE json_extract(data,'$.status')='pending' LIMIT 1") ||
    exists('history_sync_jobs', "SELECT 1 FROM history_sync_jobs WHERE json_extract(data,'$.status') IN ('queued','running') LIMIT 1") ||
    exists('assistant_tasks', "SELECT 1 FROM assistant_tasks WHERE status IN ('queued','running','waiting','reviewing') LIMIT 1") ||
    exists('assistant_turns', "SELECT 1 FROM assistant_turns WHERE json_extract(data,'$.status')='received' LIMIT 1") ||
    exists('events', `SELECT 1 FROM (
      SELECT json_extract(data,'$.payload.count') AS count,
        ROW_NUMBER() OVER(PARTITION BY conversationId ORDER BY seq DESC) AS newest
      FROM events WHERE json_extract(data,'$.type')='session.background'
    ) WHERE newest=1 AND count>0 LIMIT 1`);
}
