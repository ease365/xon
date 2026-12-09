import { connect, type Socket } from 'node:net';
import { WebSocket } from 'ws';
import type { RelayAccess } from './identity.js';

export class RelayConnector {
  private control?: WebSocket;
  private stopped = true;
  private retry?: NodeJS.Timeout;
  private attempts = 0;
  private registered = false;
  get online() { return this.registered; }
  p2pPolicy: { enabled: boolean; stun?: string } = { enabled: true };
  private tunnels = new Set<() => void>();
  constructor(private readonly access: RelayAccess, private readonly target: { host: string; port: number }) {}
  start() { if (!this.stopped) return; this.stopped = false; this.open(); }
  stop() {
    this.stopped = true; this.registered = false; clearTimeout(this.retry);
    const control = this.control; this.control = undefined; control?.terminate();
    for (const close of this.tunnels) close();
  }
  private socket(path: string) {
    const url = new URL(this.access.url); url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:'; url.pathname = path;
    return new WebSocket(url, { handshakeTimeout: 10000, maxPayload: 65536, perMessageDeflate: false, followRedirects: false });
  }
  private open() {
    if (this.stopped) return;
    const ws = this.control = this.socket('/v1/host');
    let phase: 'challenge' | 'registered' | 'active' = 'challenge';
    let alive = true;
    const deadline = setTimeout(() => ws.terminate(), 15000);
    const heartbeat = setInterval(() => { if (!alive) ws.terminate(); else { alive = false; if (ws.readyState === WebSocket.OPEN) ws.ping(); } }, 30000);
    heartbeat.unref();
    ws.on('pong', () => { alive = true; });
    ws.on('open', () => ws.send(JSON.stringify({ type: 'hello', v: 1, publicKey: this.access.publicKey })));
    ws.on('error', () => ws.terminate());
    ws.on('message', (raw, binary) => {
      if (this.stopped || this.control !== ws) return;
      try {
        if (binary || raw.toString().length > 4096) throw new Error();
        const value = JSON.parse(raw.toString());
        if (phase === 'challenge' && value.type === 'challenge') {
          const signature = this.access.proof(value.nonce, value.expiresAt);
          phase = 'registered'; ws.send(JSON.stringify({ type: 'proof', signature }));
        } else if (phase === 'registered' && value.type === 'registered' && value.hostId === this.access.hostId) {
          const stun = value.p2p?.stun;
          this.p2pPolicy = {
            enabled: value.p2p === undefined || value.p2p?.enabled === true,
            ...(typeof stun === 'string' && stun.length <= 512 && /^stun:(?:[a-z0-9.-]+|\[[a-f0-9:]+\]):([1-9][0-9]{0,4})$/i.test(stun) && URL.canParse('http://' + stun.slice(5)) ? { stun } : {}),
          };
          clearTimeout(deadline); this.attempts = 0; this.registered = true; phase = 'active';
        } else if (phase === 'active' && value.type === 'connect' && typeof value.id === 'string' && typeof value.ticket === 'string' && typeof value.credentialHash === 'string') {
          const credential = this.tunnels.size < 16 ? this.access.credentialSubject(value.credentialHash) : undefined;
          if (!credential) ws.send(JSON.stringify({ type: 'reject', id: value.id }));
          else this.attach(value.id, value.ticket, value.credentialHash, credential.kind === 'pairing' ? credential.subject : undefined);
        } else throw new Error();
      } catch { ws.terminate(); }
    });
    ws.once('close', () => {
      clearTimeout(deadline); clearInterval(heartbeat);
      if (this.control !== ws) return;
      this.registered = false;
      for (const close of this.tunnels) close();
      if (!this.stopped) this.retry = setTimeout(() => this.open(), Math.min(30000, 1000 * 2 ** Math.min(this.attempts++, 5)) + Math.floor(Math.random() * 500));
    });
  }
  private attach(id: string, ticket: string, credentialHash: string, pairingSubject?: string) {
    const ws = this.socket('/v1/data');
    let local: Socket | undefined, ready = false, sending = false, localEnded = false, eofSent = false, remoteEnded = false;
    const deadline = setTimeout(() => close(), 10000);
    const authorization = setInterval(() => { if (!this.access.authorized(credentialHash)) close(); }, 1000);
    authorization.unref();
    const close = () => { this.tunnels.delete(close); clearTimeout(deadline); clearInterval(authorization); ws.terminate(); local?.destroy(); };
    const finish = () => {
      if (localEnded && !sending && !eofSent && ws.readyState === WebSocket.OPEN) {
        eofSent = true; ws.send(Buffer.alloc(0), { binary: true }, error => { if (error) close(); });
      }
    };
    this.tunnels.add(close);
    ws.on('error', close); ws.once('close', close);
    ws.on('open', () => ws.send(JSON.stringify({ type: 'attach', id, ticket })));
    ws.on('message', (raw, binary) => {
      if (!ready) {
        try {
          if (binary || JSON.parse(raw.toString()).type !== 'ready') { close(); return; }
        } catch { close(); return; }
        ready = true; clearTimeout(deadline);
        const socket = local = connect({ ...this.target, allowHalfOpen: true });
        if (pairingSubject) socket.once('connect', () => this.access.trackPairingTunnel(socket, pairingSubject));
        local.on('error', close);
        local.once('close', () => { if (!local?.readableEnded || !local.writableEnded) close(); });
        local.once('end', () => { localEnded = true; finish(); });
        local.on('data', raw => {
          const data = typeof raw === 'string' ? Buffer.from(raw) : raw;
          if (ws.readyState !== WebSocket.OPEN || ws.bufferedAmount > 1048576) { close(); return; }
          local!.pause();
          sending = true;
          let offset = 0;
          const next = () => {
            if (offset >= data.length) { sending = false; finish(); local?.resume(); return; }
            const chunk = data.subarray(offset, offset + 65536); offset += chunk.length;
            ws.send(chunk, { binary: true }, error => { if (error) close(); else next(); });
          };
          next();
        });
      } else {
        if (!binary || !local || remoteEnded || local.writableLength > 1048576) { close(); return; }
        const bytes = Buffer.from(raw as Buffer);
        if (!bytes.length) { remoteEnded = true; local.end(); return; }
        ws.pause(); local.write(bytes, error => { if (error) close(); else ws.resume(); });
      }
    });
  }
}
