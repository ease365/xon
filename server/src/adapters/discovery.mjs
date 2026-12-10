import { spawnSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, isAbsolute, join, resolve } from 'node:path';

const definitions = /** @type {const} */ ({
  claude: { name: 'Claude Code', commands: ['claude'], option: 'claudeBinary', variable: 'XON_CLAUDE_BIN', directory: '.local/bin' },
  codex: { name: 'Codex', commands: ['codex'], option: 'codexBinary', variable: 'XON_CODEX_BIN', directory: '.local/bin' },
  opencode: { name: 'OpenCode', commands: ['opencode'], option: 'opencodeBinary', variable: 'XON_OPENCODE_BIN', directory: '.opencode/bin' },
  pi: { name: 'Pi', commands: ['pi'], option: 'piBinary', variable: 'XON_PI_BIN', directory: '.local/bin' },
  trae: { name: 'TRAE', commands: ['traecli', 'traex'], option: 'traeBinary', variable: 'XON_TRAE_BIN', directory: '.local/bin' },
});

/** @typedef {keyof typeof definitions} AgentId */
/** @typedef {Partial<Record<(typeof definitions)[AgentId]['option'], string>>} AgentConfig */

/** @param {AgentId} id */
export function agentName(id) { return definitions[id].name; }

/** @param {string} version */
function supportedClaudeVersion(version) {
  const [major, minor, patch] = version.split('.').map(Number);
  return major > 2 || (major === 2 && (minor > 1 || (minor === 1 && patch >= 295)));
}

/**
 * @param {AgentId} id
 * @param {AgentConfig} config
 * @param {NodeJS.ProcessEnv} env
 * @param {{ checkAuth?: boolean }} [options]
 */
export function probeAgent(id, config, env, { checkAuth = true } = {}) {
  const { name, commands, option, variable, directory } = definitions[id];
  const paths = (env.PATH ?? '').split(delimiter).filter(Boolean);
  const fallbacks = commands.map(command => join(homedir(), directory, command));
  const fixed = env[variable] ?? config[option];
  const candidates = fixed !== undefined ? [fixed] : [
    ...commands.flatMap(command => paths.map(path => resolve(path, command))),
    ...fallbacks,
  ];
  const args = id === 'trae' ? ['acp', 'serve', '--help'] : ['--version'];
  let binary = fixed !== undefined && isAbsolute(fixed) ? fixed : join(homedir(), directory, commands[0]);
  let found = false;
  let runnable = false;
  let version = 'unavailable';
  for (const candidate of new Set(candidates)) {
    if (!isAbsolute(candidate) || !existsSync(candidate)) continue;
    if (!found) binary = candidate;
    found = true;
    const result = spawnSync(candidate, args, {
      env, encoding: 'utf8', timeout: 10000,
      stdio: id === 'claude' ? ['ignore', 'pipe', 'ignore'] : 'ignore',
    });
    if (result.status !== 0) continue;
    binary = candidate;
    runnable = true;
    if (id === 'claude') version = /^\d+\.\d+\.\d+/.exec(result.stdout?.trim() ?? '')?.[0] ?? 'unavailable';
    break;
  }
  const supported = id === 'claude' ? supportedClaudeVersion(version) : runnable;
  let authenticated = null;
  if (id === 'claude' && supported && checkAuth) {
    const result = spawnSync(binary, ['auth', 'status'], {
      env, encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'],
    });
    authenticated = false;
    if (result.status === 0) {
      try { authenticated = JSON.parse(result.stdout)?.loggedIn === true; }
      catch { /* Keep CLI output private. */ }
    }
  }
  const available = runnable && supported && (id !== 'claude' || !checkAuth || authenticated === true);
  return { id, name, option, binary, found, runnable, version, supported, authenticated, available };
}

/**
 * @param {AgentConfig} config
 * @param {NodeJS.ProcessEnv} env
 * @param {{ checkAuth?: boolean }} [options]
 */
export function discoverAgents(config, env, options) {
  const ids = /** @type {AgentId[]} */ (Object.keys(definitions));
  return ids.map(id => probeAgent(id, config, env, options));
}
