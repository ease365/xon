import { spawnSync } from 'node:child_process';
import { loadConfig } from './config.js';

export function checkClaude(binary: string) {
  const versionResult = spawnSync(binary, ['--version'], { encoding: 'utf8', timeout: 10000 });
  const version = versionResult.stdout?.trim() ?? '';
  const match = /^(\d+)\.(\d+)\.(\d+)/.exec(version);
  const supported = !!match && (Number(match[1]) > 2 || (Number(match[1]) === 2 && (Number(match[2]) > 1 || (Number(match[2]) === 1 && Number(match[3]) >= 295))));
  const authResult = spawnSync(binary, ['auth', 'status'], { encoding: 'utf8', timeout: 10000 });
  let authenticated = false;
  try { authenticated = JSON.parse(authResult.stdout).loggedIn === true; } catch { /* No raw stderr/config output. */ }
  return { version: version || 'unavailable', supported, authenticated, ok: versionResult.status === 0 && supported && authenticated };
}

if (process.argv[1]?.endsWith('/doctor.ts') || process.argv[1]?.endsWith('/doctor.js')) {
  try {
    const config = await loadConfig();
    const result = checkClaude(config.claudeBinary);
    console.log(JSON.stringify({ node: process.version, ...result, workspaceCount: config.workspaces.length }, null, 2));
    if (!result.ok) process.exitCode = 1;
  } catch { console.error('Xon doctor failed: initialize or check XON_CONFIG first.'); process.exitCode = 1; }
}
