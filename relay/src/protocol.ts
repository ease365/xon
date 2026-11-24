import { createHash, createPublicKey } from 'node:crypto';

export const limits = { frame: 65536, buffer: 1048576, firstFrameMs: 5000, attachMs: 10000, tunnelsPerHost: 16, connections: 512, connectionsPerIp: 64, registrationsPerMinute: 60 };
export const digest = (value: string | Buffer) => createHash('sha256').update(value).digest('hex');
export function origin(value: string): string {
  const url = new URL(value);
  if (url.origin !== value || url.username || url.password || (url.protocol !== 'https:' && !(url.protocol === 'http:' && ['127.0.0.1', '[::1]', 'localhost'].includes(url.hostname)))) throw new Error('invalid_relay_origin');
  return url.origin;
}
export function hostIdentity(publicKey: string) {
  const der = Buffer.from(publicKey, 'base64');
  if (der.length !== 44 || der.toString('base64') !== publicKey) throw new Error('invalid_key');
  const key = createPublicKey({ key: der, type: 'spki', format: 'der' });
  if (key.asymmetricKeyType !== 'ed25519') throw new Error('invalid_key');
  return { key, id: digest(der) };
}
export const proofText = (relay: string, hostId: string, nonce: string, expiresAt: number) => `xon-relay/host/v1\n${relay}\n${hostId}\n${nonce}\n${expiresAt}`;
export function message(raw: Buffer, binary: boolean): Record<string, unknown> {
  if (binary || raw.length > 4096) throw new Error('invalid_control');
  const value: unknown = JSON.parse(raw.toString());
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('invalid_control');
  return value as Record<string, unknown>;
}
