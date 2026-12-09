import { createServer } from 'node:https';
import { once } from 'node:events';
import { generateKeyPairSync, X509Certificate } from 'node:crypto';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';
import { WebSocketServer } from 'ws';
import { createRelay } from '../relay/dist/src/server.js';
import { Store } from '../server/dist/src/storage/store.js';
import { RelayAccess } from '../server/dist/src/relay/identity.js';
import { RelayConnector } from '../server/dist/src/relay/connector.js';
import { P2pService } from '../server/dist/src/relay/p2p.js';

export async function relayFixture(p2pPolicy) {
  const root = await mkdtemp(join(tmpdir(), 'xon-relay-fixture-'));
  const keyPath = join(root, 'key.pem'), certPath = join(root, 'cert.pem');
  const generated = spawnSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', keyPath, '-out', certPath, '-days', '1', '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost,IP:127.0.0.1'], { stdio: 'ignore' });
  if (generated.status !== 0) throw new Error('fixture_certificate_failed');
  const cert = await readFile(certPath), key = await readFile(keyPath);
  let url = '';
  const relay = createRelay(() => url, [], p2pPolicy);
  relay.server.listen(0, '127.0.0.1'); await once(relay.server, 'listening');
  url = `http://127.0.0.1:${relay.server.address().port}`;
  const store = new Store(':memory:');
  const pem = generateKeyPairSync('ed25519').privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
  const access = new RelayAccess(url, pem, store);
  const device = store.pair(store.newPairing().secret, 'Fixture phone');
  const pairing = store.newPairing();
  let requests = 0;
  let p2p;
  const events = [], subscribers = new Set();
  const app = createServer({ key, cert }, async (request, response) => {
    requests++;
    const path = request.url;
    const deviceId = store.authenticate((request.headers.authorization ?? '').replace(/^Bearer /, ''));
    response.setHeader('content-type', 'application/json');
    const chunks = [];
    try { for await (const chunk of request) chunks.push(chunk); }
    catch { response.destroy(); return; }
    const body = Buffer.concat(chunks).toString('utf8');
    if (path === '/v1/pair') {
      try {
        const paired = store.pair(JSON.parse(body).secret, 'Fixture phone');
        response.end(JSON.stringify({ ...paired, relay: access.device(paired.deviceId) }));
      } catch { response.writeHead(401); response.end('{"error":"invalid_pairing_secret"}'); }
    } else if (!deviceId) { response.writeHead(401); response.end('{"error":"unauthorized"}'); }
    else if (path === '/v1/relay') {
      access.confirmPairingTunnel(request.socket);
      response.end(JSON.stringify(access.device(deviceId)));
    }
    else if (path === '/v1/metrics') response.end(JSON.stringify({ requests }));
    else if (path === '/v1/echo') response.end(body);
    else if (path === '/v1/workspaces') response.end('{"workspaces":[{"id":"fixture-project","name":"Fixture project"}]}');
    else if (path === '/v1/conversations') response.end('{"conversations":[{"id":"fixture-conversation","workspaceId":"fixture-project","title":"Fixture chat"}]}');
    else if (path === '/v1/conversations/fixture-conversation/snapshot') response.end(JSON.stringify({
      conversation: { id: 'fixture-conversation', workspaceId: 'fixture-project' }, seq: events.length,
      runs: [], messages: [], interactions: [],
    }));
    else if (path === '/v1/test-close-peer' && p2p) {
      p2p.close(); response.end('{}');
    } else if (path === '/v1/test-event' && p2p) {
      const event = JSON.stringify({ type: 'fixture.delta', conversationId: 'fixture-conversation', seq: events.length + 1, payload: {} });
      events.push(event);
      for (const ws of subscribers) if (ws.readyState === ws.OPEN) ws.send(event);
      response.end('{}');
    }
    else if (path === '/v1/speech/synthesize') response.end(JSON.stringify({ audio: Buffer.from('fixture-audio').toString('base64') }));
    else response.end(JSON.stringify({ name: 'Xon fixture', protocolVersion: 1, p2p: p2p?.info() }));
  });
  const wss = new WebSocketServer({ noServer: true, maxPayload: 1000000 });
  app.on('upgrade', (request, socket, head) => {
    if (!store.authenticate((request.headers.authorization ?? '').replace(/^Bearer /, ''))) { socket.destroy(); return; }
    wss.handleUpgrade(request, socket, head, ws => {
      ws.on('error', () => {});
      if (request.url === '/v1/p2p' && p2p) {
        const token = request.headers.authorization.slice(7);
        p2p.signal(ws, store.authenticate(token), () => !!store.authenticate(token));
      } else if (request.url === '/v1/events') ws.on('message', raw => {
        const subscription = JSON.parse(String(raw));
        if (p2p) {
          subscribers.add(ws);
          ws.once('close', () => subscribers.delete(ws));
          for (const event of events.slice(subscription.afterSeq)) ws.send(event);
        }
        ws.send(JSON.stringify({ type: 'subscribed', conversationId: subscription.conversationId, afterSeq: subscription.afterSeq, seq: events.length }));
      });
      else if (request.url === '/v1/speech/recognize') {
        ws.send('{"type":"ready"}');
        ws.on('message', (raw, binary) => {
          if (!binary && JSON.parse(String(raw)).type === 'finish') ws.send('{"type":"final","text":"测试听写"}');
        });
      } else ws.on('message', (raw, binary) => ws.send(raw, { binary }));
    });
  });
  app.listen(0, '127.0.0.1'); await once(app, 'listening');
  const target = { host: '127.0.0.1', port: app.address().port };
  const connector = new RelayConnector(access, target);
  if (p2pPolicy) p2p = new P2pService(target, () => connector.p2pPolicy);
  connector.start();
  for (let count = 0; !connector.online; count++) {
    if (count > 200) throw new Error('fixture_registration_timeout');
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  const fingerprint = new X509Certificate(cert).fingerprint256.replaceAll(':', '');
  const endpoint = `https://127.0.0.1:${app.address().port}`;
  const identity = { url: endpoint, fingerprint, token: device.token, deviceId: device.deviceId, transport: 'relay', relay: access.device(device.deviceId) };
  return {
    identity, access, store, relay, connector, cert, get requests() { return requests; },
    pairing: { type: 'xon-pair', protocolVersion: 1, url: endpoint, fingerprint, ...pairing, transport: 'relay', relay: access.pairing(pairing.secret) },
    async close() {
      p2p?.close();
      connector.stop(); for (const ws of wss.clients) ws.terminate();
      await new Promise(resolve => wss.close(resolve));
      app.closeAllConnections(); await new Promise(resolve => app.close(resolve));
      await relay.close(); store.close(); await rm(root, { recursive: true, force: true });
    },
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const fixture = await relayFixture(process.argv.includes('--p2p') ? { enabled: true } : undefined);
  // Test-only identities are consumed by the Flutter test process, never logged by the relay.
  process.stdout.write(JSON.stringify({ identity: fixture.identity, pairing: fixture.pairing }) + '\n');
  let closing = false;
  for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => {
    if (closing) return; closing = true;
    void fixture.close().catch(() => { process.exitCode = 1; });
  });
}
