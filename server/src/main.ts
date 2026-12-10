import { mkdir, readFile, writeFile, realpath, stat, chmod } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { homedir } from 'node:os';
import { isIP } from 'node:net';
import { spawnSync } from 'node:child_process';
import { LiveKitProcess } from './speech/livekit-process.js';
import { liveKitConfig } from './speech/livekit-config.js';
import { X509Certificate } from 'node:crypto';
import { configPath, loadConfig, withConfigTransaction } from './config.js';
import type { Config } from './config.js';
import { Store } from './storage/store.js';
import { Coordinator } from './domain/coordinator.js';
import { providers, workspaceProvider, type Provider } from './domain/types.js';
import { configuredAgents } from './adapters/registry.js';
import { buildServer } from './api/server.js';
import { listenForIdleShutdown } from './api/management.js';
import { checkClaude } from './doctor.js';
import { showPairing } from './pairing-terminal.js';
import { WorkspaceRegistry } from './workspaces.js';
import { loadRelayKey, RelayAccess, relayOrigin } from './relay/identity.js';
import { RelayConnector } from './relay/connector.js';
import { P2pService } from './relay/p2p.js';

async function main() {
  const command = process.argv[2] ?? 'serve';
  const path = configPath();
  if (command === 'init') {
    try { await stat(path); throw new Error('Configuration already exists'); }
    catch (error) { if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error; }
    const configDir = dirname(path);
    const dataDir = join(process.env.XDG_STATE_HOME ?? join(homedir(), '.local/state'), 'xon');
    await mkdir(configDir, { recursive: true, mode: 0o700 });
    await mkdir(dataDir, { recursive: true, mode: 0o700 });
    const tls = { key: join(configDir, 'host.key'), cert: join(configDir, 'host.crt') };
    // Existing key material is never replaced by init.
    for (const file of [tls.key, tls.cert]) {
      try { await stat(file); throw new Error('TLS files already exist; inspect them before initialization'); }
      catch (error) { if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error; }
    }
    const generated = spawnSync('openssl', ['req', '-x509', '-newkey', 'rsa:3072', '-nodes', '-keyout', tls.key, '-out', tls.cert, '-days', '3650', '-subj', '/CN=Xon Server', '-addext', 'subjectAltName=DNS:localhost,IP:127.0.0.1'], { stdio: 'ignore' });
    if (generated.status !== 0) throw new Error('TLS generation failed; openssl is required');
    await chmod(tls.key, 0o600);
    const binary = process.env.XON_CLAUDE_BIN ?? join(homedir(), '.local/bin/claude');
    const config: Config = { host: process.env.XON_BIND_ADDRESS ?? '127.0.0.1', port: 8765, claudeBinary: binary, dataDir, tls, workspaces: [] };
    await writeFile(path, JSON.stringify(config, null, 2) + '\n', { mode: 0o600, flag: 'wx' });
    console.log(`Initialized ${path}. Register a trusted workspace and set host to the desired LAN interface before starting.`);
    return;
  }
  const relayKeyPath = join(dirname(path), 'relay-identity.pem');
  if (command === 'relay') {
    const [action, url, ...extra] = process.argv.slice(3);
    if (extra.length) throw new Error('Usage: relay enable HTTPS_ORIGIN | disable | status');
    if (action === 'enable' && url) {
      relayOrigin(url);
      await withConfigTransaction(path, async (config, save) => {
        await loadRelayKey(relayKeyPath, !config.relay);
        config.relay = { url };
        await save();
      });
      console.log('中继配置已保存。服务下次启动生效；未重启当前服务。');
    } else if (action === 'disable' && !url) {
      await withConfigTransaction(path, async (config, save) => {
        delete config.relay;
        await save();
      });
      console.log('中继已配置为关闭，服务下次启动生效；原身份和配对保留。');
    } else if (action === 'status' && !url) {
      const { relay } = await loadConfig(path);
      console.log(relay ? `已配置中继：${relay.url}（运行状态需检查服务）` : '未配置中继');
    }
    else throw new Error('Usage: relay enable HTTPS_ORIGIN | disable | status');
    return;
  }
  if (command === 'workspace') {
    const [operation, id, directory, agent] = process.argv.slice(3);
    if (operation !== 'add' || !id || !/^[a-zA-Z0-9_-]{1,80}$/.test(id) || !directory) throw new Error(`Usage: workspace add <id> <trusted-directory> [${providers.join('|')}]`);
    if (agent !== undefined && !providers.includes(agent as Provider)) throw new Error('Invalid agent');
    const provider = (agent ?? 'claude') as Provider;
    const canonicalPath = await realpath(directory);
    if (!(await stat(canonicalPath)).isDirectory()) throw new Error('Workspace is not a directory');
    await withConfigTransaction(path, async (config, save) => {
      if (config.workspaces.some(w => w.id === id || (w.path === canonicalPath && workspaceProvider(w) === provider))) throw new Error('Workspace is already registered');
      if (config.deletedWorkspaceIds?.includes(id)) throw new Error('Workspace ID was deleted; use a new registration ID');
      config.workspaces.push({ id, name: id, path: canonicalPath, provider });
      await save();
    });
    console.log('Workspace registered. Restart Server to load the new configuration.'); return;
  }
  const config = await loadConfig(path);
  await mkdir(config.dataDir, { recursive: true, mode: 0o700 });
  const store = new Store(join(config.dataDir, 'xon.sqlite'));
  const relay = config.relay && command !== 'revoke' ? new RelayAccess(config.relay.url, await loadRelayKey(relayKeyPath), store) : undefined;
  if (command === 'pair') {
    try {
      const args = process.argv.slice(3);
      const transportIndex = args.indexOf('--transport');
      const transport = transportIndex < 0 ? 'lan' : args.splice(transportIndex, 2)[1];
      if (!['lan', 'relay'].includes(transport ?? '') || args.length > 1 || args[0]?.startsWith('--')) throw new Error('Usage: pair [HTTPS_ORIGIN] [--transport lan|relay]');
      if (transport === 'relay' && !relay) throw new Error('请先运行 xon relay enable HTTPS_ORIGIN 并在没有活动任务后重启服务。');
      const endpoint = new URL(args[0] ?? `https://127.0.0.1:${config.port}`);
      if (endpoint.protocol !== 'https:' || endpoint.username || endpoint.password || endpoint.pathname !== '/' || endpoint.search || endpoint.hash) throw new Error('Pairing requires a plain HTTPS origin');
      const fingerprint = new X509Certificate(await readFile(config.tls.cert)).fingerprint256;
      const pairing = store.newPairing();
      // Interactive command only: never run this command in the systemd service.
      const payload = { type: 'xon-pair', protocolVersion: 1, url: endpoint.origin, fingerprint, ...pairing, ...(transport === 'relay' ? { transport, relay: relay!.pairing(pairing.secret) } : {}) };
      await showPairing(payload, () => store.pairingStatus(pairing.secret, pairing.expiresAt));
    } finally { store.close(); }
    return;
  }
  if (command === 'revoke') {
    try { if (!process.argv[3]) throw new Error('Usage: revoke <device-id>'); store.revokeDevice(process.argv[3]); console.log('Device revoked.'); }
    finally { store.close(); }
    return;
  }
  if (command !== 'serve') { store.close(); throw new Error('Unknown command'); }
  const doctor = checkClaude(config.claudeBinary);
  const agents = configuredAgents(config, doctor.ok);
  if (!agents.agents().some(agent => agent.available)) { store.close(); throw new Error('No available agent CLI. Run doctor in the Server environment.'); }
  const registry = new WorkspaceRegistry(path, config.workspaces);
  await registry.finishPendingDeletions(id => store.deleteWorkspaceConversations(id));
  await registry.isolateAgents(() => store.workspaceAgentUsage(), moves => store.moveWorkspaceAgents(moves));
  const coordinator = new Coordinator(store, config.workspaces, agents);
  const livekit = new LiveKitProcess();
  const voiceConfig = liveKitConfig();
  await livekit.start(voiceConfig);
  const target = { host: config.host === '::' ? '::1' : (config.host === '0.0.0.0' ? '127.0.0.1' : config.host), port: config.port };
  const connector = relay ? new RelayConnector(relay, target) : undefined;
  const hostIp = isIP(config.host);
  const directOrigin = hostIp && !['0.0.0.0', '::'].includes(config.host) && !config.host.includes('%')
    ? new URL('https://' + (hostIp === 6 ? '[' + config.host + ']' : config.host) + ':' + config.port).origin : undefined;
  const p2p = connector ? new P2pService(target, () => connector.online ? connector.p2pPolicy : { enabled: false }, directOrigin) : undefined;
  const app = await buildServer(coordinator, { key: await readFile(config.tls.key), cert: await readFile(config.tls.cert) }, undefined, registry, relay, p2p)
    .catch(async error => { await livekit.stop(); store.close(); throw error; });
  app.addHook('onClose', () => livekit.stop());
  app.addHook('preClose', () => { connector?.stop(); });
  let closeManagement: (() => void) | undefined;
  let shutdownTask: Promise<void> | undefined;
  const shutdown = () => shutdownTask ??= (async () => {
    coordinator.beginShutdown();
    closeManagement?.();
    await app.close();
    store.close();
    if (voiceConfig) {
      const { dispose } = await import('@livekit/rtc-node');
      await dispose();
    }
  })();
  process.once('SIGTERM', () => { void shutdown(); });
  process.once('SIGINT', () => { void shutdown(); });
  const managementPath = process.argv.slice(3).find(arg => arg.startsWith('--xon-control='))?.slice('--xon-control='.length);
  try {
    if (managementPath) closeManagement = await listenForIdleShutdown(managementPath, coordinator);
    await app.listen({ host: config.host, port: config.port });
  } catch (error) {
    await shutdown();
    throw error;
  }
  connector?.start();
  console.log(`Xon Server ready on ${config.host}:${config.port}; Agents: ${agents.agents().filter(agent => agent.available).map(agent => agent.name).join(', ')}`);
}

try { await main(); }
catch (error) {
  // Configuration failures never print file contents, auth stderr, or environment.
  console.error(error instanceof Error ? error.message : 'Xon failed to start');
  process.exitCode = 1;
}
