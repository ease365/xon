import { createHash, createHmac, createPrivateKey, createPublicKey, generateKeyPairSync, sign } from 'node:crypto';
import { readFile, writeFile, mkdir } from 'node:fs/promises';
import { dirname } from 'node:path';
import type { Socket } from 'node:net';
import type { Store } from '../storage/store.js';

export function relayOrigin(value: string) {
  const url = new URL(value);
  if (url.origin !== value || url.username || url.password || (url.protocol !== 'https:' && !(url.protocol === 'http:' && ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)))) throw new Error('invalid_relay_origin');
  return url.origin;
}
export async function loadRelayKey(path: string, create = false): Promise<string> {
  try {
    const pem = await readFile(path, 'utf8');
    if (createPrivateKey(pem).asymmetricKeyType !== 'ed25519') throw new Error();
    return pem;
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ENOENT' || !create) throw new Error('relay_identity_unavailable');
    await mkdir(dirname(path), { recursive: true, mode: 0o700 });
    const pem = generateKeyPairSync('ed25519').privateKey.export({ format: 'pem', type: 'pkcs8' }).toString();
    try { await writeFile(path, pem, { mode: 0o600, flag: 'wx' }); } catch (failure) {
      if ((failure as NodeJS.ErrnoException).code === 'EEXIST') return loadRelayKey(path);
      throw failure;
    }
    return pem;
  }
}
export class RelayAccess {
  readonly url: string;
  readonly publicKey: string;
  readonly hostId: string;
  private readonly privateKey;
  private readonly accessKey: Buffer;
  private readonly pairingTunnels = new Map<string, { subject: string }>();
  constructor(url: string, pem: string, private readonly store: Store) {
    this.url = relayOrigin(url);
    this.privateKey = createPrivateKey(pem);
    const der = createPublicKey(this.privateKey).export({ format: 'der', type: 'spki' });
    this.publicKey = der.toString('base64');
    this.hostId = createHash('sha256').update(der).digest('hex');
    this.accessKey = createHash('sha256').update(this.privateKey.export({ format: 'der', type: 'pkcs8' })).update('xon-relay/access-key/v1').digest();
  }
  private credential(kind: string, subject: string) {
    return createHmac('sha256', this.accessKey).update(`xon-relay/access/v1\0${this.url}\0${kind}\0${subject}`).digest('base64url');
  }
  device(deviceId: string) { return { url: this.url, hostId: this.hostId, credential: this.credential('device', deviceId) }; }
  pairing(secret: string) {
    const subject = createHash('sha256').update(secret).digest('hex');
    return { url: this.url, hostId: this.hostId, credential: this.credential('pairing', subject) };
  }
  credentialSubject(credentialHash: string) {
    if (!/^[a-f0-9]{64}$/.test(credentialHash)) return undefined;
    return this.store.relaySubjects().find(({ kind, subject }) => createHash('sha256').update(this.credential(kind, subject)).digest('hex') === credentialHash);
  }
  authorized(credentialHash: string) { return !!this.credentialSubject(credentialHash); }
  trackPairingTunnel(socket: Socket, subject: string) {
    if (!socket.localAddress || !socket.localPort) return;
    const key = `${socket.localAddress.replace(/^::ffff:/, '')}:${socket.localPort}`;
    // Use the connector's own TCP endpoint to match the authenticated HTTPS request.
    const tunnel = { subject };
    this.pairingTunnels.set(key, tunnel);
    socket.once('close', () => { if (this.pairingTunnels.get(key) === tunnel) this.pairingTunnels.delete(key); });
  }
  confirmPairingTunnel(socket: Socket) {
    if (!socket.remoteAddress || !socket.remotePort) return;
    const key = `${socket.remoteAddress.replace(/^::ffff:/, '')}:${socket.remotePort}`;
    const tunnel = this.pairingTunnels.get(key);
    if (tunnel) this.store.confirmRelayPairing(tunnel.subject);
  }
  proof(nonce: string, expiresAt: number) {
    if (!/^[A-Za-z0-9_-]{43}$/.test(nonce) || !Number.isSafeInteger(expiresAt) || expiresAt < Date.now() - 30000 || expiresAt > Date.now() + 35000) throw new Error('invalid_relay_challenge');
    return sign(null, Buffer.from(`xon-relay/host/v1\n${this.url}\n${this.hostId}\n${nonce}\n${expiresAt}`), this.privateKey).toString('base64');
  }
}
