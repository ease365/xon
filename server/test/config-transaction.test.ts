import test from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { fileURLToPath } from 'node:url';
import { loadConfig, withConfigTransaction } from '../src/config.js';
import { WorkspaceRegistry } from '../src/workspaces.js';

test('configuration and project writes share a cross-process transaction', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'xon-config-transaction-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const folder = await realpath(dir);
  const path = join(folder, 'config.json');
  await writeFile(path, JSON.stringify({
    host: '127.0.0.1', port: 8765, claudeBinary: join(folder, 'agent'),
    dataDir: folder, tls: { key: join(folder, 'key'), cert: join(folder, 'cert') },
    workspaces: [],
  }));

  const module = new URL('../src/storage/file-lock.mjs', import.meta.url);
  await withConfigTransaction(path, async () => {
    const child = await promisify(execFile)(process.execPath, ['--disable-warning=ExperimentalWarning', '--input-type=module', '-e', `
      import { withFileLock } from ${JSON.stringify(module.href)};
      try { await withFileLock(process.argv[1], () => {}); }
      catch (error) { if (error.message !== 'configuration_busy') throw error; console.log('locked'); }
    `, path + '.lock.sqlite']);
    assert.equal(child.stdout.trim(), 'locked');
  });

  const registry = new WorkspaceRegistry(path, []);
  const cli = fileURLToPath(new URL('../src/main.ts', import.meta.url));
  await Promise.all([
    registry.add({ id: 'fixture', name: 'Fixture', path: folder, create: false, provider: 'claude' }),
    promisify(execFile)(process.execPath, ['--import', 'tsx', cli, 'relay', 'enable', 'https://relay.example.test'],
      { env: { ...process.env, XON_CONFIG: path } }),
  ]);
  const saved = await loadConfig(path);
  assert.equal(saved.relay?.url, 'https://relay.example.test');
  assert.deepEqual(saved.workspaces.map(workspace => workspace.id), ['fixture']);
});
