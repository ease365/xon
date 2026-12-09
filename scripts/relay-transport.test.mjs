import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { connect as tlsConnect } from 'node:tls';
import { randomBytes } from 'node:crypto';
import { Duplex } from 'node:stream';
import { WebSocket } from 'ws';
import { relayFixture } from './relay-fixture.mjs';

async function tunnel(f, credential = f.identity.relay.credential, fingerprint = f.identity.fingerprint) {
  const ws = new WebSocket(f.identity.relay.url.replace('http:', 'ws:') + '/v1/connect');
  ws.on('error', () => {});
  await once(ws, 'open', { signal: AbortSignal.timeout(5000) });
  const ready = once(ws, 'message');
  ws.send(JSON.stringify({ type: 'connect', v: 1, hostId: f.identity.relay.hostId, credential }));
  await ready;
  const stream = new Duplex({
    read() { ws.resume(); },
    write(bytes, _, callback) {
      let offset = 0;
      const next = () => {
        if (offset >= bytes.length) { callback(); return; }
        const chunk = bytes.subarray(offset, offset + 65536); offset += chunk.length;
        ws.send(chunk, { binary: true }, error => error ? callback(error) : next());
      };
      next();
    },
    destroy(error, callback) { ws.terminate(); callback(error); },
  });
  ws.on('message', data => { if (!data.length) stream.push(null); else if (!stream.push(data)) ws.pause(); });
  ws.once('close', () => stream.push(null));
  stream.on('error', () => {});
  const socket = tlsConnect({ socket: stream, servername: 'localhost', ca: f.cert, checkServerIdentity: (_, cert) => cert.fingerprint256.replaceAll(':', '') === fingerprint ? undefined : new Error('pin_rejected') });
  socket.on('error', () => {});
  socket.once('close', () => ws.terminate());
  await once(socket, 'secureConnect');
  return socket;
}
async function request(f, path, body, options = {}) {
  const socket = await tunnel(f, options.credential, options.fingerprint);
  const chunks = [];
  socket.on('data', chunk => chunks.push(chunk));
  const end = once(socket, 'end');
  const payload = body === undefined ? '' : JSON.stringify(body);
  socket.write(`${body === undefined ? 'GET' : 'POST'} ${path} HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer ${options.token ?? f.identity.token}\r\nContent-Type: application/json\r\nContent-Length: ${Buffer.byteLength(payload)}\r\nConnection: close\r\n\r\n${payload}`);
  await end; socket.destroy();
  return Buffer.concat(chunks).toString();
}

test('real TLS over relay preserves the computer pin, business authentication and large payloads', { timeout: 20000 }, async t => {
  const f = await relayFixture(); t.after(() => f.close());
  const before = f.requests;
  await assert.rejects(tunnel(f, undefined, '0'.repeat(64)), /pin_rejected/);
  assert.equal(f.requests, before);
  const unauthenticated = await request(f, '/v1/host', undefined, { token: 'invalid-business-token' });
  assert.match(unauthenticated, /401 Unauthorized/);
  const payload = { text: 'x'.repeat(10 * 1048576) };
  const echo = await request(f, '/v1/echo', payload);
  assert.ok(echo.startsWith('HTTP/1.1 200 OK')); assert.ok(echo.endsWith(JSON.stringify(payload)));
});

test('relay pairing returns a separate device credential and existing pairing can acquire relay access', { timeout: 20000 }, async t => {
  const f = await relayFixture(); t.after(() => f.close());
  const status = () => f.store.pairingStatus(f.pairing.secret, f.pairing.expiresAt);
  assert.match(await request(f, '/v1/relay'), /200 OK/);
  assert.match(await request(f, '/v1/relay', undefined, { credential: f.pairing.relay.credential, token: 'invalid-business-token' }), /401 Unauthorized/);
  assert.equal(status(), 'waiting');
  assert.match(await request(f, '/v1/relay', undefined, { credential: f.pairing.relay.credential }), /200 OK/);
  assert.equal(status(), 'paired');
  const paired = await request(f, '/v1/pair', { secret: f.pairing.secret }, { credential: f.pairing.relay.credential });
  assert.match(paired, /200 OK/);
  const result = JSON.parse(paired.split('\r\n\r\n')[1]);
  assert.notEqual(result.relay.credential, result.token);
  assert.notEqual(result.relay.credential, f.pairing.relay.credential);
  const identity = f.identity; f.identity = { ...identity, token: result.token, relay: result.relay };
  assert.match(await request(f, '/v1/relay'), /200 OK/);
});

test('a relay can disable P2P independently of its authenticated TLS tunnels', { timeout: 20000 }, async t => {
  const disabled = await relayFixture({ enabled: false });
  t.after(() => disabled.close());
  assert.deepEqual(disabled.connector.p2pPolicy, { enabled: false });
  assert.ok((await request(disabled, '/v1/host')).endsWith('{"name":"Xon fixture","protocolVersion":1}'));
  assert.match(await request(disabled, '/v1/echo', { ok: true }), /200 OK/);

  const enabled = await relayFixture({ enabled: true, stun: 'stun:stun.example.test:3478' });
  t.after(() => enabled.close());
  const response = await request(enabled, '/v1/host');
  assert.deepEqual(JSON.parse(response.split('\r\n\r\n')[1]).p2p, { v: 1, stun: 'stun:stun.example.test:3478' });
});

test('WSS binary streams traverse the tunnel and revocation closes existing relay sockets', { timeout: 20000 }, async t => {
  const f = await relayFixture(); t.after(() => f.close());
  const socket = await tunnel(f);
  const ws = new WebSocket('wss://localhost/v1/echo-ws', { createConnection: () => socket, headers: { authorization: `Bearer ${f.identity.token}` } });
  ws.on('error', () => {}); t.after(() => ws.terminate());
  await once(ws, 'open');
  const echoed = once(ws, 'message'), bytes = randomBytes(200000);
  ws.send(bytes); assert.deepEqual((await Promise.race([echoed, new Promise((_, reject) => setTimeout(() => reject(new Error('echo_timeout')), 5000).unref())]))[0], bytes);
  const closed = once(ws, 'close');
  f.store.revokeDevice(f.identity.deviceId);
  await closed;
});
