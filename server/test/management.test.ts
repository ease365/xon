import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import { createConnection } from 'node:net';
import { join } from 'node:path';
import { listenForIdleShutdown } from '../src/api/management.js';
import { buildServer } from '../src/api/server.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { Store } from '../src/storage/store.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

test('managed shutdown rejects busy services and reserves new work only while the manager is connected', async t => {
  const directory = await mkdtemp('/tmp/xon-ctl-test-');
  const socketPath = join(directory, 'stop.sock');
  const store = new Store(':memory:');
  const adapter = new FakeAdapter();
  const workspace = { id: 'project', name: 'Project', path: await testWorkspace(t) };
  const coordinator = new Coordinator(store, [workspace], adapter);
  const app = await buildServer(coordinator);
  const closeManagement = await listenForIdleShutdown(socketPath, coordinator);
  t.after(async () => {
    closeManagement();
    await app.close();
    store.close();
    await rm(directory, { recursive: true, force: true });
  });
  const phone = store.pair(store.newPairing().secret, 'Test phone');
  const conversation = store.createConversation(workspace.id, 'Hello');
  const submit = (id: string) => app.inject({
    method: 'POST', url: `/v1/conversations/${conversation.id}/runs`,
    headers: { authorization: `Bearer ${phone.token}` },
    payload: { clientRequestId: id, text: 'Hello' },
  });
  async function connect() {
    const socket = createConnection(socketPath);
    const [reply] = await once(socket, 'data');
    return { socket, reply: String(reply) };
  }

  const first = await submit('first');
  assert.equal(first.statusCode, 202);
  const busy = await connect();
  assert.equal(busy.reply, 'b');
  busy.socket.destroy();
  await until(() => adapter.calls.length === 1);
  adapter.finish({ cancelled: false });
  await until(() => store.run(first.json().run.id).status === 'completed');

  const reserved = await connect();
  assert.equal(reserved.reply, 'r');
  assert.equal((await submit('first')).statusCode, 200);
  const rejected = await submit('second');
  assert.equal(rejected.statusCode, 503);
  assert.equal(rejected.json().error, 'host_stopping');
  assert.equal(store.runQueries.byRequest(conversation.id, 'second'), undefined);
  assert.throws(() => coordinator.history.start(workspace, phone.deviceId, 'sync'), { code: 'host_stopping' });
  const assistantSession = store.assistant.session(conversation.id, phone.deviceId);
  assert.throws(() => coordinator.assistant.receive(assistantSession, 'turn', 'Hello'), { code: 'host_stopping' });
  reserved.socket.end();
  await once(reserved.socket, 'close');
  assert.equal((await submit('second')).statusCode, 202);
});
