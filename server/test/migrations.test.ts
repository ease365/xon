import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { join } from 'node:path';
import { migrate, schemaVersion } from '../src/storage/migrations.js';
import { Store } from '../src/storage/store.js';
import { testWorkspace } from './helpers.js';

function legacy(db: DatabaseSync) {
  db.exec(`CREATE TABLE conversations (id TEXT PRIMARY KEY, workspaceId TEXT NOT NULL, title TEXT NOT NULL, provider TEXT NOT NULL, providerSessionId TEXT, createdAt TEXT NOT NULL);
    CREATE TABLE runs (id TEXT PRIMARY KEY, conversationId TEXT NOT NULL REFERENCES conversations(id), requestId TEXT NOT NULL, prompt TEXT NOT NULL, status TEXT NOT NULL, error TEXT, createdAt TEXT NOT NULL, UNIQUE(conversationId,requestId));
    INSERT INTO conversations VALUES('c','p','保留原题','claude','native-session','2020-01-01');
    INSERT INTO runs VALUES('r','c','request','原始提问','running',NULL,'2020-01-01');
    PRAGMA user_version=1`);
}

test('migration failure rolls back DDL and version together, then retry preserves legacy IDs and recovery', async t => {
  const path = join(await testWorkspace(t), 'legacy.sqlite');
  const db = new DatabaseSync(path);
  legacy(db);
  const exec = db.exec.bind(db);
  db.exec = sql => {
    if (sql.includes('ADD COLUMN attachments')) throw new Error('injected_upgrade_failure');
    return exec(sql);
  };
  try {
    assert.throws(() => migrate(db), /injected_upgrade_failure/);
    assert.equal(db.prepare('PRAGMA user_version').get()!.user_version, 1);
    assert.equal(db.prepare('PRAGMA table_info(runs)').all().some(row => row.name === 'inputSource'), false);
    assert.equal(db.prepare("SELECT name FROM sqlite_master WHERE name='attachments'").get(), undefined);
    assert.equal(db.prepare('SELECT prompt FROM runs').get()!.prompt, '原始提问');
  } finally { db.exec = exec; db.close(); }
  const store = new Store(path); t.after(() => store.close());
  assert.equal(store.db.prepare('PRAGMA user_version').get()!.user_version, schemaVersion);
  assert.equal(store.conversation('c').title, '保留原题');
  assert.equal(store.conversation('c').providerSessionId, 'native-session');
  assert.equal(store.conversation('c').titleSource, 'manual');
  assert.equal(store.run('r').inputSource, 'unknown');
  assert.deepEqual(store.run('r').attachments, []);
  store.recover();
  assert.equal(store.run('r').status, 'interrupted');
  assert.equal(store.submit('c', 'request', '原始提问').run.id, 'r');
  assert.equal(store.snapshot('c').runs[0]!.endedAt, null);
  assert.equal(store.trace('native-session', 'request').events.at(-1)!.type, 'run.interrupted');
});

test('reapplying current schema keeps records, event cursor and indexes unchanged', t => {
  const store = new Store(':memory:'); t.after(() => store.close());
  const c = store.createConversation('p', 'Keep');
  const { run } = store.submit(c.id, 'one', 'Question');
  store.record(c.id, run.id, { type: 'message.completed', payload: { messageId: 'm', text: 'Reply' } });
  const before = store.trace(c.id, run.id);
  migrate(store.db); migrate(store.db);
  assert.deepEqual(store.trace(c.id, run.id), before);
  assert.equal(store.db.prepare('PRAGMA foreign_keys').get()!.foreign_keys, 1);
  const indexes = store.db.prepare("SELECT name FROM sqlite_master WHERE type='index'").all().map(row => row.name);
  assert.ok(indexes.includes('events_by_run_type'));
  assert.equal(store.db.prepare('PRAGMA user_version').get()!.user_version, schemaVersion);
});

test('opening a newer database leaves its schema and version untouched', async t => {
  const path = join(await testWorkspace(t), 'future.sqlite');
  const db = new DatabaseSync(path);
  t.after(() => db.close());
  db.exec(`CREATE TABLE future_data (value TEXT); INSERT INTO future_data VALUES('keep'); PRAGMA user_version=${schemaVersion + 1}`);
  assert.throws(() => new Store(path), /Database schema is newer/);
  assert.equal(db.prepare('PRAGMA user_version').get()!.user_version, schemaVersion + 1);
  assert.equal(db.prepare('PRAGMA journal_mode').get()!.journal_mode, 'delete');
  assert.deepEqual(db.prepare("SELECT name FROM sqlite_master WHERE type='table'").all().map(row => row.name), ['future_data']);
  assert.equal(db.prepare('SELECT value FROM future_data').get()!.value, 'keep');
});
