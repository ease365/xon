import { homedir } from 'node:os';
import { join, isAbsolute } from 'node:path';
import { readFile, realpath, stat, writeFile, rename, unlink } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { providers, workspaceProvider, type Workspace, type WorkspaceAgentMove } from './domain/types.js';
import { relayOrigin } from './relay/identity.js';
import { withFileLock } from './storage/file-lock.mjs';

export interface Config {
  host: string;
  port: number;
  claudeBinary: string;
  codexBinary?: string;
  opencodeBinary?: string;
  piBinary?: string;
  traeBinary?: string;
  dataDir: string;
  tls: { key: string; cert: string };
  relay?: { url: string };
  workspaces: Workspace[];
  pendingWorkspaceAgentMoves?: WorkspaceAgentMove[];
  pendingWorkspaceDeletions?: string[];
  deletedWorkspaceIds?: string[];
}
export const configPath = () => process.env.XON_CONFIG ?? join(process.env.XDG_CONFIG_HOME ?? join(homedir(), '.config'), 'xon', 'config.json');

export async function withConfigTransaction<T>(path: string, update: (config: Config, save: () => Promise<void>) => T | Promise<T>, { validateDirectories = true } = {}) {
  const canonical = await realpath(path);
  return withFileLock(canonical + '.lock.sqlite', async () => {
    const config = await loadConfig(canonical, validateDirectories);
    const save = async () => {
      const temporary = canonical + '.' + randomUUID() + '.tmp';
      try {
        await writeFile(temporary, JSON.stringify(config, null, 2) + '\n', { mode: 0o600, flag: 'wx' });
        await rename(temporary, canonical);
      } finally { await unlink(temporary).catch(() => {}); }
    };
    return update(config, save);
  }, { waitMs: 10000 });
}
export async function loadConfig(path = configPath(), validateDirectories = true): Promise<Config> {
  const value = JSON.parse(await readFile(path, 'utf8')) as Config;
  if (!value || typeof value.host !== 'string' || !Number.isInteger(value.port) || value.port < 1 || value.port > 65535 || typeof value.claudeBinary !== 'string' || !isAbsolute(value.claudeBinary) || typeof value.dataDir !== 'string' || !isAbsolute(value.dataDir) || !value.tls || !isAbsolute(value.tls.key) || !isAbsolute(value.tls.cert) || !Array.isArray(value.workspaces)) throw new Error('Invalid Xon configuration');
  for (const binary of [value.codexBinary, value.opencodeBinary, value.piBinary, value.traeBinary]) if (binary !== undefined && (typeof binary !== 'string' || !isAbsolute(binary))) throw new Error('Invalid agent binary');
  if (value.relay !== undefined) {
    if (!value.relay || typeof value.relay.url !== 'string') throw new Error('Invalid relay configuration');
    relayOrigin(value.relay.url);
  }
  const ids = new Set<string>(), paths = new Set<string>();
  for (const list of [value.pendingWorkspaceDeletions, value.deletedWorkspaceIds]) {
    if (list !== undefined && (!Array.isArray(list) || list.some(id => typeof id !== 'string' || !/^[a-zA-Z0-9_-]{1,80}$/.test(id)))) throw new Error('Invalid workspace deletion journal');
  }
  for (const workspace of value.workspaces) {
    if (!workspace || typeof workspace.id !== 'string' || !/^[a-zA-Z0-9_-]{1,80}$/.test(workspace.id) || typeof workspace.name !== 'string' || !workspace.name || typeof workspace.path !== 'string' || !isAbsolute(workspace.path) || ids.has(workspace.id) || paths.has(`${workspaceProvider(workspace)}:${workspace.path}`) || (workspace.provider !== undefined && !providers.includes(workspace.provider))) throw new Error('Invalid or duplicate workspace');
    if (validateDirectories && (await realpath(workspace.path) !== workspace.path || !(await stat(workspace.path)).isDirectory())) throw new Error('Workspace must be an existing canonical directory');
    if (workspace.fileDiff !== undefined && typeof workspace.fileDiff !== 'boolean') throw new Error('Invalid workspace fileDiff setting');
    ids.add(workspace.id); paths.add(`${workspaceProvider(workspace)}:${workspace.path}`);
  }
  if (value.pendingWorkspaceDeletions?.some(id => ids.has(id))) throw new Error('Workspace deletion journal conflicts with registration');
  if (value.pendingWorkspaceAgentMoves !== undefined) {
    if (!Array.isArray(value.pendingWorkspaceAgentMoves)) throw new Error('Invalid workspace agent journal');
    const moved = new Set<string>();
    for (const move of value.pendingWorkspaceAgentMoves) {
      if (!move || typeof move.fromId !== 'string' || typeof move.toId !== 'string' || !providers.includes(move.provider)) throw new Error('Invalid workspace agent journal');
      const from = value.workspaces.find(w => w.id === move.fromId), to = value.workspaces.find(w => w.id === move.toId);
      const key = `${move.fromId}:${move.provider}`;
      if (!from || !to || from.id === to.id || from.path !== to.path || workspaceProvider(to) !== move.provider || moved.has(key) || !providers.includes(move.provider)) throw new Error('Invalid workspace agent journal');
      moved.add(key);
    }
  }
  return value;
}
