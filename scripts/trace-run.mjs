// Read-only one-turn export. Redirect to a private file; never commit trace data.
// Usage: node scripts/trace-run.mjs <Xon-conversation-id-or-Claude-session-id> <run-id-or-client-request-id>
import { DatabaseSync } from 'node:sqlite';
import { join } from 'node:path';
import { loadConfig } from '../server/dist/src/config.js';
import { readTrace } from '../server/dist/src/trace.js';

let db;
try {
  const [sessionId, traceId] = process.argv.slice(2);
  if (!sessionId || !traceId) throw new Error('Usage: node scripts/trace-run.mjs <sessionId> <traceId>');
  const config = await loadConfig();
  db = new DatabaseSync(join(config.dataDir, 'xon.sqlite'), { readOnly: true });
  db.exec('PRAGMA busy_timeout=5000; BEGIN');
  const trace = readTrace(db, sessionId, traceId);
  db.exec('COMMIT');
  process.stdout.write(JSON.stringify(trace, null, 2) + '\n');
} catch (error) {
  console.error(error?.message?.startsWith('Usage:') ? error.message : error?.code ?? 'trace_export_failed');
  process.exitCode = 1;
} finally { db?.close(); }
