import { createRelay } from './server.js';

const p2pEnabled = process.env.XON_RELAY_P2P_ENABLED ?? 'true';
const stun = process.env.XON_RELAY_P2P_STUN || undefined;
if (!['true', 'false'].includes(p2pEnabled)) throw new Error('invalid_relay_p2p_enabled');
if (stun && !validStun(stun)) throw new Error('invalid_relay_p2p_stun');
const relay = createRelay(process.env.XON_RELAY_PUBLIC_URL ?? '', (process.env.XON_RELAY_TRUST_PROXY ?? '').split(',').filter(Boolean), {
  enabled: p2pEnabled === 'true', ...(p2pEnabled === 'true' && stun ? { stun } : {}),
});

function validStun(value: string) {
  const match = /^stun:(?:[a-z0-9.-]+|\[[a-f0-9:]+\]):([1-9][0-9]{0,4})$/i.exec(value);
  return value.length <= 512 && !!match && Number(match[1]) <= 65535 && URL.canParse(`http://${value.slice(5)}`);
}
const port = Number(process.env.XON_RELAY_PORT ?? 8787);
if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('invalid_relay_port');
relay.server.listen(port, process.env.XON_RELAY_BIND ?? '127.0.0.1', () => console.log('Xon relay ready'));
let closing = false;
for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => {
  if (closing) return;
  closing = true;
  void relay.close().catch(() => { process.exitCode = 1; });
});
