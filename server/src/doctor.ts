import { probeAgent } from './adapters/discovery.mjs';
import { loadConfig } from './config.js';

try {
  const config = await loadConfig();
  const { version, supported, authenticated, available: ok } = probeAgent('claude', config, process.env);
  console.log(JSON.stringify({ node: process.version, version, supported, authenticated, ok, workspaceCount: config.workspaces.length }, null, 2));
  if (!ok) process.exitCode = 1;
} catch { console.error('Xon doctor failed: initialize or check XON_CONFIG first.'); process.exitCode = 1; }
