import { createServer } from 'node:http';
import { randomBytes, randomUUID, timingSafeEqual, verify } from 'node:crypto';
import { isIP } from 'node:net';
import { WebSocket, WebSocketServer } from 'ws';
import { digest, hostIdentity, limits, message, origin, proofText } from './protocol.js';

type Budget = { bytes: number; at: number };
type Host = { socket: WebSocket; tunnels: Set<string>; budget: Budget };
type Tunnel = { id: string; host: Host; phone: WebSocket; data?: WebSocket; ticket: string; timer: NodeJS.Timeout; waiting: Set<NodeJS.Timeout>; ended: Set<WebSocket> };
export function createRelay(publicOrigin: string | (() => string), trustedProxies: readonly string[] = [], p2p: { enabled: boolean; stun?: string } = { enabled: true }) {
  if (typeof publicOrigin === 'string') origin(publicOrigin);
  if (trustedProxies.some(ip => !isIP(ip))) throw new Error('invalid_trusted_proxy');
  const hosts = new Map<string, Host>(), tunnels = new Map<string, Tunnel>();
  const ips = new Map<string, { active: number; attempts: number; since: number; budget: Budget }>();
  const sockets = new Set<WebSocket>();
  const bandwidth = new WeakMap<WebSocket, Budget>();
  const globalBudget: Budget = { bytes: 64 * 1048576, at: Date.now() };
  const take = (budget: Budget, bytes: number, rate: number) => {
    const now = Date.now();
    budget.bytes = Math.min(rate * 2, budget.bytes + (now - budget.at) * rate / 1000); budget.at = now;
    if (budget.bytes < bytes) return false;
    budget.bytes -= bytes; return true;
  };
  const delayFor = (budget: Budget, bytes: number, rate: number) => {
    const available = Math.min(rate * 2, budget.bytes + Math.max(0, Date.now() - budget.at) * rate / 1000);
    return Math.max(0, Math.ceil((bytes - available) * 1000 / rate));
  };
  const server = createServer({ maxHeaderSize: 8192 }, (request, response) => {
    response.writeHead(request.url === '/health' && request.method === 'GET' ? 200 : 404, { 'content-type': 'application/json' });
    response.end(request.url === '/health' && request.method === 'GET' ? '{"status":"ok"}' : '{"error":"not_found"}');
  });
  server.maxConnections = limits.connections;
  server.maxHeadersCount = 32;
  server.headersTimeout = 10000;
  server.requestTimeout = 10000;
  server.on('clientError', (_, socket) => socket.destroy());
  const wss = new WebSocketServer({ noServer: true, maxPayload: limits.frame, perMessageDeflate: false });
  const send = (ws: WebSocket, value: object) => {
    if (ws.readyState !== WebSocket.OPEN || ws.bufferedAmount > limits.buffer) { ws.terminate(); return; }
    ws.send(JSON.stringify(value));
  };
  function closeTunnel(id: string, graceful = false) {
    const tunnel = tunnels.get(id);
    if (!tunnel) return;
    tunnels.delete(id); tunnel.host.tunnels.delete(id); clearTimeout(tunnel.timer);
    for (const timer of tunnel.waiting) clearTimeout(timer);
    if (graceful) {
      tunnel.phone.close(1000); tunnel.data?.close(1000);
      setTimeout(() => { tunnel.phone.terminate(); tunnel.data?.terminate(); }, 5000).unref();
    } else { tunnel.phone.terminate(); tunnel.data?.terminate(); }
  }
  function first(ws: WebSocket, accept: (value: Record<string, unknown>) => void) {
    const timer = setTimeout(() => ws.terminate(), limits.firstFrameMs);
    ws.once('close', () => clearTimeout(timer));
    ws.once('message', (raw, binary) => {
      clearTimeout(timer);
      try { accept(message(Buffer.from(raw as Buffer), binary)); } catch { ws.close(4401, 'unauthorized'); }
    });
  }
  function forward(source: WebSocket, target: WebSocket, id: string) {
    let pendingBytes = 0, sending = false, ended = false;
    const queue: Buffer[] = [];
    const drain = () => {
      if (sending || !queue.length) return;
      const raw = queue[0]!, size = raw.length, tunnel = tunnels.get(id), budget = bandwidth.get(source);
      if (!tunnel || !budget) return;
      sending = true;
      const budgets: [Budget, number][] = [[globalBudget, 32 * 1048576], [budget, 8 * 1048576], [tunnel.host.budget, 4 * 1048576]];
      const transfer = () => {
        if (!tunnels.has(id)) return;
        const delay = Math.max(...budgets.map(([bucket, rate]) => delayFor(bucket, size, rate)));
        if (delay > 0) {
          const timer = setTimeout(() => { tunnel.waiting.delete(timer); transfer(); }, delay);
          tunnel.waiting.add(timer); return;
        }
        for (const [bucket, rate] of budgets) take(bucket, size, rate);
        if (target.readyState !== WebSocket.OPEN) { closeTunnel(id); return; }
        target.send(raw, { binary: true }, error => {
          pendingBytes -= size; queue.shift(); sending = false;
          if (error) { closeTunnel(id); return; }
          if (!size) {
            tunnel.ended.add(source);
            if (tunnel.ended.size === 2) { closeTunnel(id, true); return; }
          }
          if (queue.length) drain(); else source.resume();
        });
      };
      transfer();
    };
    source.on('message', (raw, binary) => {
      const bytes = Buffer.from(raw as Buffer);
      pendingBytes += bytes.length;
      if (!binary || ended || !tunnels.has(id) || pendingBytes > limits.buffer || target.readyState !== WebSocket.OPEN || target.bufferedAmount > limits.buffer || source.bufferedAmount > limits.buffer) { closeTunnel(id); return; }
      if (!bytes.length) ended = true;
      source.pause(); queue.push(bytes); drain();
    });
  }
  function host(ws: WebSocket) {
    first(ws, hello => {
      if (hello.type !== 'hello' || hello.v !== 1 || typeof hello.publicKey !== 'string') throw new Error();
      const identity = hostIdentity(hello.publicKey), nonce = randomBytes(32).toString('base64url'), expiresAt = Date.now() + limits.firstFrameMs;
      const expectedOrigin = origin(typeof publicOrigin === 'string' ? publicOrigin : publicOrigin());
      send(ws, { type: 'challenge', nonce, expiresAt });
      first(ws, proof => {
        if (proof.type !== 'proof' || typeof proof.signature !== 'string' || proof.signature.length > 128 || Date.now() > expiresAt || !verify(null, Buffer.from(proofText(expectedOrigin, identity.id, nonce, expiresAt)), identity.key, Buffer.from(proof.signature, 'base64'))) throw new Error();
        // Only a verified successor can replace a stale control connection.
        hosts.get(identity.id)?.socket.terminate();
        const current: Host = { socket: ws, tunnels: new Set(), budget: { bytes: 8 * 1048576, at: Date.now() } };
        hosts.set(identity.id, current);
        ws.on('close', () => {
          if (hosts.get(identity.id) === current) hosts.delete(identity.id);
          for (const id of current.tunnels) closeTunnel(id);
        });
        ws.on('message', (raw, binary) => {
          try {
            const command = message(Buffer.from(raw as Buffer), binary);
            if (command.type !== 'reject' || typeof command.id !== 'string') throw new Error();
            if (tunnels.get(command.id)?.host === current) closeTunnel(command.id);
          } catch { ws.close(4400, 'invalid_control'); }
        });
        send(ws, { type: 'registered', hostId: identity.id, p2p });
      });
    });
  }
  function phone(ws: WebSocket) {
    first(ws, auth => {
      if (auth.type !== 'connect' || auth.v !== 1 || typeof auth.hostId !== 'string' || typeof auth.credential !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(auth.credential)) throw new Error();
      const target = hosts.get(auth.hostId);
      if (!target) { ws.close(4404, 'host_offline'); return; }
      if (target.tunnels.size >= limits.tunnelsPerHost) { ws.close(4429, 'limit_exceeded'); return; }
      const id = randomUUID(), ticket = randomBytes(32).toString('base64url');
      const tunnel: Tunnel = { id, host: target, phone: ws, ticket, timer: setTimeout(() => closeTunnel(id), limits.attachMs), waiting: new Set(), ended: new Set() };
      tunnels.set(id, tunnel); target.tunnels.add(id);
      ws.once('close', () => closeTunnel(id));
      ws.on('message', () => { if (!tunnel.data) closeTunnel(id); });
      send(target.socket, { type: 'connect', id, ticket, credentialHash: digest(auth.credential) });
    });
  }
  function data(ws: WebSocket) {
    first(ws, auth => {
      if (auth.type !== 'attach' || typeof auth.id !== 'string' || typeof auth.ticket !== 'string') throw new Error();
      const tunnel = tunnels.get(auth.id);
      const expected = Buffer.from(tunnel?.ticket ?? ''), received = Buffer.from(auth.ticket);
      if (!tunnel || tunnel.data || expected.length !== received.length || !timingSafeEqual(expected, received)) throw new Error();
      tunnel.data = ws; tunnel.ticket = ''; clearTimeout(tunnel.timer);
      ws.once('close', () => closeTunnel(tunnel.id));
      forward(ws, tunnel.phone, tunnel.id); forward(tunnel.phone, ws, tunnel.id);
      send(ws, { type: 'ready' }); send(tunnel.phone, { type: 'ready' });
    });
  }
  server.on('upgrade', (request, socket, head) => {
    const path = request.url;
    const peer = (request.socket.remoteAddress ?? 'unknown').replace(/^::ffff:/, '');
    const forwarded = request.headers['x-forwarded-for'];
    const ip = trustedProxies.includes(peer) && typeof forwarded === 'string' && isIP(forwarded) ? forwarded : peer;
    const now = Date.now();
    for (const [address, record] of ips) if (!record.active && now - record.since >= 60000) ips.delete(address);
    let record = ips.get(ip);
    if (!record) { record = { active: 0, attempts: 0, since: now, budget: { bytes: 16 * 1048576, at: now } }; ips.set(ip, record); }
    if (now - record.since >= 60000) { record.since = now; record.attempts = 0; }
    record.attempts++;
    if (request.headers.origin || !['/v1/host', '/v1/connect', '/v1/data'].includes(path ?? '') || sockets.size >= limits.connections || record.active >= limits.connectionsPerIp || record.attempts > limits.registrationsPerMinute || ips.size > 4096) {
      socket.end('HTTP/1.1 429 Too Many Requests\r\nConnection: close\r\n\r\n'); return;
    }
    const activeRecord = record;
    wss.handleUpgrade(request, socket, head, ws => {
      sockets.add(ws); activeRecord.active++; bandwidth.set(ws, activeRecord.budget);
      let alive = true;
      ws.on('pong', () => { alive = true; });
      const heartbeat = setInterval(() => { if (!alive) ws.terminate(); else { alive = false; ws.ping(); } }, 30000);
      heartbeat.unref();
      ws.on('error', () => ws.terminate());
      ws.once('close', () => { clearInterval(heartbeat); sockets.delete(ws); activeRecord.active--; });
      if (path === '/v1/host') host(ws); else if (path === '/v1/connect') phone(ws); else data(ws);
    });
  });
  return {
    server,
    async close() {
      for (const ws of sockets) ws.terminate();
      await new Promise<void>(resolve => wss.close(() => resolve()));
      await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()));
    },
  };
}
