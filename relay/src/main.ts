import { createRelay } from './server.js';

const relay = createRelay(process.env.XON_RELAY_PUBLIC_URL ?? '', (process.env.XON_RELAY_TRUST_PROXY ?? '').split(',').filter(Boolean));
const port = Number(process.env.XON_RELAY_PORT ?? 8787);
if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('invalid_relay_port');
relay.server.listen(port, process.env.XON_RELAY_BIND ?? '127.0.0.1', () => console.log('Xon relay ready'));
let closing = false;
for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => {
  if (closing) return;
  closing = true;
  void relay.close().catch(() => { process.exitCode = 1; });
});
