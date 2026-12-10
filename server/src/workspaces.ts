import { mkdir, readdir, realpath, rmdir, stat, lstat } from 'node:fs/promises';
import { basename, dirname, isAbsolute, join, normalize } from 'node:path';
import { homedir } from 'node:os';
import { randomUUID, createHash } from 'node:crypto';
import { withConfigTransaction, type Config } from './config.js';
import { DomainError, workspaceProvider, providers, type Workspace, type Provider, type WorkspaceAgentMove } from './domain/types.js';

export type WorkspaceInput = Workspace & { create: boolean; ensure?: boolean; planKey?: string };

function directoryError(error: unknown): never {
  if (error instanceof DomainError) throw error;
  const code = (error as NodeJS.ErrnoException).code;
  if (code === 'ENOENT' || code === 'ENOTDIR') throw new DomainError('directory_not_found', 404);
  if (code === 'EACCES' || code === 'EPERM') throw new DomainError('directory_access_denied', 403);
  if (code === 'EEXIST') throw new DomainError('directory_exists', 409);
  throw error;
}

async function directory(path: string) {
  if (!isAbsolute(path) || path.includes('\0')) throw new DomainError('invalid_directory');
  const canonical = await realpath(path);
  if (!(await stat(canonical)).isDirectory()) throw new DomainError('directory_not_found', 404);
  return canonical;
}

export class WorkspaceRegistry {
  private updates: Promise<unknown> = Promise.resolve();
  constructor(private configFile: string, readonly workspaces: Workspace[]) {}

  private updateConfig<T>(update: (config: Config, save: () => Promise<void>) => Promise<T>, validateDirectories = true) {
    // Preserve arrival order within this server, including retries of the
    // same registration. The configuration lock also orders other processes.
    const task = this.updates.then(() => withConfigTransaction(this.configFile, update, { validateDirectories }));
    this.updates = task.catch(() => {});
    return task;
  }

  async browse(path = homedir()) {
    try {
      const canonical = await directory(path);
      const entries = (await readdir(canonical, { withFileTypes: true }))
        .filter(entry => entry.isDirectory() && !entry.name.startsWith('.'))
        .sort((a, b) => a.name.localeCompare(b.name));
      return {
        path: canonical, parent: dirname(canonical) === canonical ? null : dirname(canonical),
        directories: entries.slice(0, 1000).map(entry => ({ name: entry.name, path: join(canonical, entry.name) })),
        truncated: entries.length > 1000,
      };
    } catch (error) { directoryError(error); }
  }

  async createDirectory(parent: string, input: string) {
    const name = input.trim();
    if (!name || name === '.' || name === '..' || /[/\\\x00-\x1f\x7f]/.test(input) || Buffer.byteLength(name) > 255) {
      throw new DomainError('invalid_directory_name');
    }
    try {
      const path = join(await directory(parent), name);
      if (path.length > 4096) throw new DomainError('invalid_directory');
      await mkdir(path);
      return { name, path };
    } catch (error) { directoryError(error); }
  }

  private async pathPlan(input: string) {
    if (!isAbsolute(input) || input.length > 4096 || /[\x00-\x1f\x7f]/.test(input)) throw new DomainError('invalid_directory');
    let cursor = normalize(input);
    const missingSegments: string[] = [];
    while (true) {
      try {
        const existingPath = await directory(cursor);
        const info = await stat(existingPath);
        const path = join(existingPath, ...missingSegments);
        const planKey = createHash('sha256').update(JSON.stringify([path, existingPath, missingSegments, info.dev, info.ino])).digest('hex');
        return { path, existingPath, missingSegments, exists: missingSegments.length === 0, planKey };
      } catch (error) {
        // Only an absent component is new. Files, denied access and dangling
        // symlinks must never be described as directories that can be created.
        if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
        try {
          await lstat(cursor);
          throw new DomainError('directory_not_found', 404);
        } catch (entryError) {
          if ((entryError as NodeJS.ErrnoException).code !== 'ENOENT') throw entryError;
        }
        if (dirname(cursor) === cursor || missingSegments.length >= 50) throw new DomainError('invalid_directory');
        missingSegments.unshift(basename(cursor));
        cursor = dirname(cursor);
      }
    }
  }

  async inspect(path = homedir()) {
    try {
      const plan = await this.pathPlan(path);
      return { ...plan, directory: await this.browse(plan.existingPath) };
    } catch (error) { directoryError(error); }
  }

  add(input: WorkspaceInput) {
    return this.updateConfig((config, save) => this.register(input, config, save)).catch(directoryError);
  }
  rename(id: string, name: string, previousName: string) {
    return this.updateConfig(async (config, save) => {
      name = name.trim().replace(/\s+/gu, ' ');
      if (!name || [...name].length > 80 || /[\p{Cc}\p{Cf}]/u.test(name)) throw new DomainError('invalid_workspace_name');
      if (config.deletedWorkspaceIds?.includes(id) || config.pendingWorkspaceDeletions?.includes(id)) throw new DomainError('workspace_deleted', 409);
      const workspace = config.workspaces.find(w => w.id === id);
      if (!workspace) throw new DomainError('workspace_not_found', 404);
      // The same target is safe to replay after a lost response; stale edits
      // cannot overwrite another device's different display name.
      if (workspace.name !== name) {
        if (workspace.name !== previousName) throw new DomainError('workspace_name_changed', 409);
        workspace.name = name;
        await save();
      }
      this.workspaces.splice(0, this.workspaces.length, ...config.workspaces);
      return { workspace };
    }, false);
  }
  remove(id: string, cleanup: (id: string) => void) {
    return this.updateConfig(async (config, save) => {
      // Persist intent before DB cleanup so a crash between the two stores is recoverable.
      config.pendingWorkspaceDeletions = [...new Set([...(config.pendingWorkspaceDeletions ?? []), id])];
      config.deletedWorkspaceIds = [...new Set([...(config.deletedWorkspaceIds ?? []), id])];
      config.workspaces = config.workspaces.filter(w => w.id !== id);
      await save();
      this.workspaces.splice(0, this.workspaces.length, ...config.workspaces);
      cleanup(id);
      config.pendingWorkspaceDeletions = config.pendingWorkspaceDeletions.filter(value => value !== id);
      await save();
      return { deleted: true };
    }, false);
  }
  async finishPendingDeletions(cleanup: (id: string) => void) {
    return this.updateConfig(async (config, save) => {
      if (!config.pendingWorkspaceDeletions?.length) return;
      for (const id of config.pendingWorkspaceDeletions) cleanup(id);
      config.pendingWorkspaceDeletions = [];
      await save();
    });
  }

  /** Persist project splits before moving references; replay after a crash is idempotent. */
  async isolateAgents(usage: () => { workspaceId: string; provider: Provider }[], moveReferences: (moves: WorkspaceAgentMove[]) => void) {
    return this.updateConfig(async (config, save) => {
      const moves = [...(config.pendingWorkspaceAgentMoves ?? [])];
      const legacy = config.workspaces.filter(w => w.provider === undefined);
      if (legacy.length) {
        const registrations = usage();
        const reserved = new Set([...config.workspaces.map(w => w.id), ...(config.deletedWorkspaceIds ?? []), ...(config.pendingWorkspaceDeletions ?? [])]);
        for (const workspace of legacy) {
          workspace.provider = 'claude';
          const agents = new Set(registrations.filter(c => c.workspaceId === workspace.id).map(c => c.provider));
          for (const provider of agents) {
            if (!providers.includes(provider)) throw new Error('Invalid conversation provider');
            if (provider === 'claude') continue;
            const existing = config.workspaces.find(w => workspaceProvider(w) === provider && w.path === workspace.path);
            let id = existing?.id;
            if (!id) {
              do { id = randomUUID(); } while (reserved.has(id));
              reserved.add(id);
              config.workspaces.push({ id, name: workspace.name, path: workspace.path, provider });
            }
            moves.push({ fromId: workspace.id, toId: id, provider });
          }
        }
        config.pendingWorkspaceAgentMoves = moves;
        await save();
      }
      this.workspaces.splice(0, this.workspaces.length, ...config.workspaces);
      if (moves.length) moveReferences(moves);
      if (config.pendingWorkspaceAgentMoves !== undefined) {
        delete config.pendingWorkspaceAgentMoves;
        await save();
      }
      return { legacyProjects: legacy.length, splitProjects: moves.length };
    });
  }

  private async registerUnified(input: WorkspaceInput, name: string, config: Config, save: () => Promise<void>) {
    const created: string[] = [];
    try {
      const plan = await this.pathPlan(input.path);
      const previous = config.workspaces.find(w => w.id === input.id);
      // A lost response is replayed before checking the now-outdated preview:
      // our successful create naturally changes missing paths to existing ones.
      if (previous) {
        if (previous.path !== plan.path || previous.name !== name || workspaceProvider(previous) !== (input.provider ?? 'claude')) throw new DomainError('workspace_conflict', 409);
        this.workspaces.splice(0, this.workspaces.length, ...config.workspaces);
        return { workspace: previous, replayed: true };
      }
      if (input.planKey !== plan.planKey) throw new DomainError('workspace_path_changed', 409);
      if (config.workspaces.some(w => w.path === plan.path && workspaceProvider(w) === (input.provider ?? 'claude'))) throw new DomainError('workspace_already_registered', 409);
      let cursor = plan.existingPath;
      for (const part of plan.missingSegments) {
        cursor = join(cursor, part);
        try { await mkdir(cursor); }
        catch (error) {
          if ((error as NodeJS.ErrnoException).code === 'EEXIST') throw new DomainError('workspace_path_changed', 409);
          throw error;
        }
        created.push(cursor);
      }
      const path = await directory(plan.path);
      if (path !== plan.path) throw new DomainError('workspace_path_changed', 409);
      const workspace: Workspace = { id: input.id, name, path, ...(input.provider ? { provider: input.provider } : {}) };
      config.workspaces.push(workspace);
      await save();
      this.workspaces.splice(0, this.workspaces.length, ...config.workspaces);
      return { workspace, replayed: false };
    } catch (error) {
      for (const path of created.reverse()) await rmdir(path).catch(() => {});
      directoryError(error);
    }
  }

  private async register(input: WorkspaceInput, config: Config, save: () => Promise<void>) {
    let created: string | undefined;
    try {
      if (input.provider !== undefined && !providers.includes(input.provider)) throw new DomainError('invalid_provider');
      const name = input.name.trim();
      if (!/^[a-zA-Z0-9_-]{1,80}$/.test(input.id) || !name || name.length > 80 || /[\x00-\x1f\x7f]/.test(name)) throw new DomainError('invalid_workspace_name');
      if (!isAbsolute(input.path) || input.path.includes('\0')) throw new DomainError('invalid_directory');
      if (config.pendingWorkspaceDeletions?.includes(input.id)) throw new DomainError('workspace_busy', 409);
      if (config.deletedWorkspaceIds?.includes(input.id)) throw new DomainError('workspace_deleted', 409);
      if (input.ensure) return await this.registerUnified(input, name, config, save);
      let path: string;
      if (input.create) {
        const leaf = basename(input.path);
        if (leaf === '.' || leaf === '..' || !leaf || leaf.startsWith('.') || /[\x00-\x1f\x7f]/.test(leaf)) throw new DomainError('invalid_directory');
        path = join(await directory(dirname(input.path)), leaf);
      } else path = await directory(input.path);
      const previous = config.workspaces.find(w => w.id === input.id);
      if (previous) {
        if (previous.path !== path || previous.name !== name || workspaceProvider(previous) !== (input.provider ?? 'claude')) throw new DomainError('workspace_conflict', 409);
        this.workspaces.splice(0, this.workspaces.length, ...config.workspaces);
        return { workspace: previous, replayed: true };
      }
      if (config.workspaces.some(w => w.path === path && workspaceProvider(w) === (input.provider ?? 'claude'))) throw new DomainError('workspace_already_registered', 409);
      if (input.create) {
        await mkdir(path); // Never reuse or overwrite an existing directory.
        created = path;
        path = await directory(path);
      }
      const workspace: Workspace = { id: input.id, name, path, ...(input.provider ? { provider: input.provider } : {}) };
      config.workspaces.push(workspace);
      await save();
      this.workspaces.splice(0, this.workspaces.length, ...config.workspaces);
      return { workspace, replayed: false };
    } catch (error) {
      if (created) await rmdir(created).catch(() => {}); // Only remove our still-empty directory.
      directoryError(error);
    }
  }
}
