import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { WebSocket } from 'ws';
import { createRelay } from '../src/server.js';
import { hostIdentity, proofText } from '../src/protocol.js';

async function fixture(t: test.TestContext) {
  let url = '';
  const relay = createRelay(() => url);
  relay.server.listen(0, '127.0.0.1'); await once(relay.server, 'listening');
  url = `http://127.0.0.1:${(relay.server.address() as { port: number }).port}`;
  t.after(() => relay.close());
  async function socket(path: string, headers?: Record<string, string>) {
    const ws = new WebSocket(url.replace('http:', 'ws:') + path, { headers });
    ws.on('error', () => {}); t.after(() => ws.terminate());
    await once(ws, 'open');
    return ws;
  }
  async function register() {
    const keys = generateKeyPairSync('ed25519');
    const publicKey = keys.publicKey.export({ type: 'spki', format: 'der' }).toString('base64');
    const hostId = hostIdentity(publicKey).id;
    const ws = await socket('/v1/host');
    const challenge = once(ws, 'message');
    ws.send(JSON.stringify({ type: 'hello', v: 1, publicKey }));
    const value = JSON.parse(String((await challenge)[0]));
    const registered = once(ws, 'message');
    ws.send(JSON.stringify({ type: 'proof', signature: sign(null, Buffer.from(proofText(url, hostId, value.nonce, value.expiresAt)), keys.privateKey).toString('base64') }));
    assert.equal(JSON.parse(String((await registered)[0])).type, 'registered');
    return { ws, hostId, publicKey };
  }
  return { socket, register };
}

test('unproved host replacement cannot evict an authenticated host', async t => {
  const f = await fixture(t), host = await f.register();
  const attacker = await f.socket('/v1/host');
  const challenge = once(attacker, 'message');
  attacker.send(JSON.stringify({ type: 'hello', v: 1, publicKey: host.publicKey }));
  await challenge;
  const rejected = once(attacker, 'close');
  attacker.send(JSON.stringify({ type: 'proof', signature: randomBytes(64).toString('base64') }));
  assert.equal((await rejected)[0], 4401);
  const phone = await f.socket('/v1/connect');
  const notified = once(host.ws, 'message');
  phone.send(JSON.stringify({ type: 'connect', v: 1, hostId: host.hostId, credential: randomBytes(32).toString('base64url') }));
  assert.equal(JSON.parse(String((await notified)[0])).type, 'connect');
});

test('host tickets are single use and only binary frames traverse a paired tunnel', async t => {
  const f = await fixture(t), host = await f.register();
  const phone = await f.socket('/v1/connect');
  const notified = once(host.ws, 'message');
  phone.send(JSON.stringify({ type: 'connect', v: 1, hostId: host.hostId, credential: randomBytes(32).toString('base64url') }));
  const connection = JSON.parse(String((await notified)[0]));
  const forged = await f.socket('/v1/data');
  const forgedClosed = once(forged, 'close');
  forged.send(JSON.stringify({ type: 'attach', id: connection.id, ticket: randomBytes(32).toString('base64url') }));
  assert.equal((await forgedClosed)[0], 4401);
  const data = await f.socket('/v1/data');
  const phoneReady = once(phone, 'message'), dataReady = once(data, 'message');
  data.send(JSON.stringify({ type: 'attach', id: connection.id, ticket: connection.ticket }));
  await Promise.all([phoneReady, dataReady]);
  const forwarded = once(data, 'message');
  phone.send(Buffer.from([0, 255, 17]));
  assert.deepEqual((await forwarded)[0], Buffer.from([0, 255, 17]));
  const duplicate = await f.socket('/v1/data');
  const rejected = once(duplicate, 'close');
  duplicate.send(JSON.stringify({ type: 'attach', id: connection.id, ticket: connection.ticket }));
  assert.equal((await rejected)[0], 4401);
  const closed = once(data, 'close');
  phone.send('plaintext is not a data frame');
  await closed;
});

test('untrusted forwarding headers cannot bypass per-IP admission limits', async t => {
  const f = await fixture(t);
  for (let index = 0; index < 60; index++) await f.socket('/v1/host', { 'x-forwarded-for': `198.51.100.${index + 1}` });
  await assert.rejects(f.socket('/v1/host', { 'x-forwarded-for': '203.0.113.1' }), /429/);
});

test('unknown host and a host-rejected credential fail without a data connection', async t => {
  const f = await fixture(t);
  const unknown = await f.socket('/v1/connect');
  const unavailable = once(unknown, 'close');
  unknown.send(JSON.stringify({ type: 'connect', v: 1, hostId: '0'.repeat(64), credential: randomBytes(32).toString('base64url') }));
  assert.equal((await unavailable)[0], 4404);
  const host = await f.register(), phone = await f.socket('/v1/connect');
  const notified = once(host.ws, 'message'), closed = once(phone, 'close');
  phone.send(JSON.stringify({ type: 'connect', v: 1, hostId: host.hostId, credential: randomBytes(32).toString('base64url') }));
  const { id } = JSON.parse(String((await notified)[0]));
  host.ws.send(JSON.stringify({ type: 'reject', id }));
  await closed;
});
