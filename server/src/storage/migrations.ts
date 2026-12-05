import type { DatabaseSync } from 'node:sqlite';
import { readSchemaVersion, supportsSchemaVersion } from './schema-version.mjs';

export const schemaVersion = 13;

function requireSupportedSchema(db: DatabaseSync) {
  if (!supportsSchemaVersion(readSchemaVersion(db), schemaVersion, true)) {
    throw new Error('Database schema is newer than this Xon server');
  }
}

// Retain column-aware upgrades for databases predating explicit version markers.
// DDL and the version marker commit together; an interrupted upgrade can retry.
export function migrate(db: DatabaseSync) {
  requireSupportedSchema(db);
  db.exec('PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000');
  db.exec('BEGIN IMMEDIATE');
  try {
    requireSupportedSchema(db);
    db.exec(`CREATE TABLE IF NOT EXISTS conversations (id TEXT PRIMARY KEY, workspaceId TEXT NOT NULL, title TEXT NOT NULL, provider TEXT NOT NULL, providerSessionId TEXT, createdAt TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS runs (id TEXT PRIMARY KEY, conversationId TEXT NOT NULL REFERENCES conversations(id), requestId TEXT NOT NULL, prompt TEXT NOT NULL, status TEXT NOT NULL, error TEXT, createdAt TEXT NOT NULL, UNIQUE(conversationId, requestId));
      CREATE TABLE IF NOT EXISTS events (conversationId TEXT NOT NULL REFERENCES conversations(id), seq INTEGER NOT NULL, data TEXT NOT NULL, PRIMARY KEY(conversationId, seq));
      CREATE TABLE IF NOT EXISTS messages (id TEXT PRIMARY KEY, conversationId TEXT NOT NULL, runId TEXT NOT NULL, role TEXT NOT NULL, text TEXT NOT NULL, complete INTEGER NOT NULL DEFAULT 0, createdAt TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS reasoning_blocks (id TEXT PRIMARY KEY, conversationId TEXT NOT NULL, runId TEXT NOT NULL, messageId TEXT NOT NULL, blockIndex INTEGER NOT NULL, text TEXT NOT NULL, complete INTEGER NOT NULL DEFAULT 0, createdAt TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS interactions (id TEXT PRIMARY KEY, runId TEXT NOT NULL, conversationId TEXT NOT NULL, data TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS devices (id TEXT PRIMARY KEY, name TEXT NOT NULL, tokenHash TEXT UNIQUE NOT NULL, revoked INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE IF NOT EXISTS pairing (hash TEXT PRIMARY KEY, expiresAt TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS pairing_completions (hash TEXT PRIMARY KEY, expiresAt TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS conversation_permissions (conversationId TEXT NOT NULL REFERENCES conversations(id), deviceId TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL, PRIMARY KEY(conversationId,deviceId,id));
      CREATE TABLE IF NOT EXISTS conversation_approval (conversationId TEXT NOT NULL REFERENCES conversations(id), deviceId TEXT NOT NULL, mode TEXT NOT NULL, revision INTEGER NOT NULL, PRIMARY KEY(conversationId,deviceId));
      CREATE INDEX IF NOT EXISTS events_by_run ON events(json_extract(data,'$.runId'),seq);
      CREATE INDEX IF NOT EXISTS events_by_run_type ON events(json_extract(data,'$.runId'),json_extract(data,'$.type'),seq);`);
    if (!db.prepare('PRAGMA table_info(runs)').all().some(row => row.name === 'inputSource')) {
      db.exec("ALTER TABLE runs ADD COLUMN inputSource TEXT NOT NULL DEFAULT 'unknown'");
    }
    if (!db.prepare('PRAGMA table_info(runs)').all().some(row => row.name === 'approvalMode')) {
      db.exec("ALTER TABLE runs ADD COLUMN approvalMode TEXT NOT NULL DEFAULT 'ask'");
    }
    for (const table of ['conversations', 'runs']) {
      if (!db.prepare(`PRAGMA table_info(${table})`).all().some(row => row.name === 'model')) {
        db.exec(`ALTER TABLE ${table} ADD COLUMN model TEXT NOT NULL DEFAULT 'default'`);
      }
    }
    db.exec('CREATE TABLE IF NOT EXISTS attachments (id TEXT PRIMARY KEY, conversationId TEXT NOT NULL REFERENCES conversations(id), data TEXT NOT NULL)');
    if (!db.prepare('PRAGMA table_info(runs)').all().some(row => row.name === 'attachments')) {
      db.exec("ALTER TABLE runs ADD COLUMN attachments TEXT NOT NULL DEFAULT '[]'");
    }
    if (!db.prepare('PRAGMA table_info(runs)').all().some(row => row.name === 'voiceSessionId')) {
      db.exec('ALTER TABLE runs ADD COLUMN voiceSessionId TEXT');
    }
    db.exec(`CREATE TABLE IF NOT EXISTS narrations (
      id TEXT PRIMARY KEY, conversationId TEXT NOT NULL REFERENCES conversations(id),
      runId TEXT NOT NULL REFERENCES runs(id), text TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL, sourceStartSeq INTEGER NOT NULL, sourceEndSeq INTEGER NOT NULL,
      createdAt TEXT NOT NULL);
      CREATE INDEX IF NOT EXISTS narrations_by_conversation ON narrations(conversationId,runId);`);
    if (!db.prepare('PRAGMA table_info(conversations)').all().some(row => row.name === 'titleSource')) {
      db.exec("ALTER TABLE conversations ADD COLUMN titleSource TEXT NOT NULL DEFAULT 'manual'");
    }
    if (!db.prepare('PRAGMA table_info(conversations)').all().some(row => row.name === 'titleRevision')) {
      db.exec('ALTER TABLE conversations ADD COLUMN titleRevision INTEGER NOT NULL DEFAULT 0');
    }
    db.exec(`CREATE TABLE IF NOT EXISTS native_history_bindings (
      provider TEXT NOT NULL, sessionId TEXT NOT NULL, conversationId TEXT, workspaceId TEXT NOT NULL,
      version TEXT NOT NULL DEFAULT '', revision INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(provider,sessionId));
      CREATE UNIQUE INDEX IF NOT EXISTS native_history_conversation ON native_history_bindings(conversationId) WHERE conversationId IS NOT NULL;
      CREATE TABLE IF NOT EXISTS native_history_messages (
      conversationId TEXT NOT NULL, nativeId TEXT NOT NULL, position INTEGER NOT NULL, role TEXT NOT NULL,
      text TEXT NOT NULL, createdAt TEXT, localMessageId TEXT, PRIMARY KEY(conversationId,nativeId));
      CREATE TABLE IF NOT EXISTS native_history_runs (
      runId TEXT PRIMARY KEY, conversationId TEXT NOT NULL, beforeCount INTEGER NOT NULL, version TEXT NOT NULL, status TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS history_sync_jobs (
      id TEXT PRIMARY KEY, workspaceId TEXT NOT NULL, deviceId TEXT NOT NULL, clientRequestId TEXT NOT NULL, data TEXT NOT NULL,
      UNIQUE(deviceId,clientRequestId));`);
    if (!db.prepare('PRAGMA table_info(native_history_bindings)').all().some(row => row.name === 'updatedAt')) {
      db.exec('ALTER TABLE native_history_bindings ADD COLUMN updatedAt TEXT');
    }
    db.exec(`CREATE TABLE IF NOT EXISTS assistant_sessions (
      id TEXT PRIMARY KEY, conversationId TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
      deviceId TEXT NOT NULL, UNIQUE(conversationId,deviceId));
      CREATE TABLE IF NOT EXISTS assistant_turns (
        sessionId TEXT NOT NULL REFERENCES assistant_sessions(id) ON DELETE CASCADE, id TEXT NOT NULL, data TEXT NOT NULL, PRIMARY KEY(sessionId,id));
      CREATE TABLE IF NOT EXISTS assistant_tasks (
        id TEXT PRIMARY KEY, sessionId TEXT NOT NULL REFERENCES assistant_sessions(id) ON DELETE CASCADE,
        deviceId TEXT NOT NULL, status TEXT NOT NULL, data TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS assistant_runs (
        runId TEXT PRIMARY KEY REFERENCES runs(id) ON DELETE CASCADE, taskId TEXT NOT NULL REFERENCES assistant_tasks(id) ON DELETE CASCADE);
      CREATE TABLE IF NOT EXISTS assistant_calls (
        id TEXT PRIMARY KEY, taskId TEXT NOT NULL REFERENCES assistant_tasks(id) ON DELETE CASCADE,
        deviceId TEXT NOT NULL, source TEXT NOT NULL, data TEXT NOT NULL, UNIQUE(taskId,source));
      CREATE TABLE IF NOT EXISTS assistant_answers (
        id TEXT PRIMARY KEY, taskId TEXT NOT NULL REFERENCES assistant_tasks(id) ON DELETE CASCADE, data TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS assistant_events (seq INTEGER PRIMARY KEY AUTOINCREMENT, deviceId TEXT NOT NULL);
      CREATE INDEX IF NOT EXISTS assistant_events_device ON assistant_events(deviceId,seq);
      CREATE INDEX IF NOT EXISTS assistant_tasks_session ON assistant_tasks(sessionId,status);
      CREATE INDEX IF NOT EXISTS assistant_calls_device ON assistant_calls(deviceId);`);
    db.exec(`CREATE TABLE IF NOT EXISTS run_file_diffs (
      runId TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
      fileIndex INTEGER NOT NULL, deviceId TEXT NOT NULL, expiresAt INTEGER NOT NULL,
      patch TEXT, PRIMARY KEY(runId,fileIndex));
      CREATE INDEX IF NOT EXISTS run_file_diffs_expiry ON run_file_diffs(expiresAt) WHERE patch IS NOT NULL;`);
    db.exec(`PRAGMA user_version=${schemaVersion}`);
    db.exec('COMMIT');
  } catch (error) {
    db.exec('ROLLBACK');
    throw error;
  }
}
