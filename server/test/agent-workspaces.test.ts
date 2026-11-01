import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdir, writeFile, readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { WorkspaceRegistry } from '../src/workspaces.js';
import { loadConfig, type Config } from '../src/config.js';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { AgentRegistry } from '../src/adapters/registry.js';
import { buildServer } from '../src/api/server.js';
import { providers, workspaceProvider } from '../src/domain/types.js';
import { testWorkspace, FakeAdapter } from './helpers.js';

async function fixture(t: test.TestContext) {
  const root = await testWorkspace(t), configFile = join(root, 'config.json'), project = join(root, 'project');
  await mkdir(project); await writeFile(join(project, 'keep.txt'), 'original');
  const config: Config = { host: '127.0.0.1', port: 8765, claudeBinary: '/test/claude', dataDir: root, tls: { key: '/test/key', cert: '/test/cert' }, workspaces: [] };
  await writeFile(configFile, JSON.stringify(config));
  const store = new Store(join(root, 'test.sqlite')), registry = new WorkspaceRegistry(configFile, config.workspaces);
  return { root, project, configFile, config, store, registry };
}

test('Agent projects independently register the same folder; cross-Agent creation, rename and deletion are rejected', async t => {
  const f = await fixture(t);
  const adapters = new AgentRegistry(providers.map(id => ({ id, adapter: new FakeAdapter(), available: true })));
  const app = await buildServer(new Coordinator(f.store, f.config.workspaces, adapters), undefined, undefined, f.registry);
  t.after(async () => { await app.close(); f.store.close(); });
  const headers = { authorization: `Bearer ${f.store.pair(f.store.newPairing().secret, 'Phone').token}` };
  const create = (id: string, provider?: string) => app.inject({ method: 'POST', url: '/v1/workspaces', headers, payload: { id, name: id, path: f.project, create: false, ...(provider ? { provider } : {}) } });
  assert.equal((await create('legacy')).statusCode, 201);
  assert.equal((await create('codex', 'codex')).statusCode, 201);
  assert.equal((await create('open', 'opencode')).statusCode, 201);
  assert.equal((await create('duplicate', 'codex')).statusCode, 409);
  assert.equal((await create('legacy', 'codex')).json().error, 'workspace_conflict');
  assert.equal((await create('bad', 'unknown')).statusCode, 400);
  assert.deepEqual((await app.inject({ url: '/v1/workspaces', headers })).json().workspaces.map((w: any) => w.id), ['legacy']);
  assert.deepEqual((await app.inject({ url: '/v1/workspaces?provider=codex', headers })).json().workspaces.map((w: any) => w.id), ['codex']);
  assert.equal((await app.inject({ url: '/v1/workspaces?provider=unknown', headers })).statusCode, 400);
  const conversation = async (workspaceId: string, provider: string) => app.inject({ method: 'POST', url: '/v1/conversations', headers, payload: { workspaceId, title: 'Test', provider } });
  assert.equal((await conversation('legacy', 'codex')).statusCode, 404);
  const claude = (await conversation('legacy', 'claude')).json(), codex = (await conversation('codex', 'codex')).json();
  const rename = (provider: string, previousName: string, name: string) => app.inject({ method: 'PATCH', url: `/v1/workspaces/codex?provider=${provider}`, headers, payload: { name, previousName } });
  assert.equal((await rename('claude', 'codex', 'Bad')).statusCode, 404);
  assert.equal((await rename('codex', 'codex', 'Codex name')).statusCode, 200);
  assert.equal(f.config.workspaces.find(w => w.id === 'legacy')?.name, 'legacy');
  assert.equal((await app.inject({ method: 'DELETE', url: '/v1/workspaces/codex', headers })).statusCode, 404);
  assert.equal((await app.inject({ method: 'DELETE', url: '/v1/workspaces/codex?provider=codex', headers })).statusCode, 200);
  assert.throws(() => f.store.conversation(codex.id), /conversation_not_found/);
  assert.equal(f.store.conversation(claude.id).workspaceId, 'legacy');
  assert.equal(await readFile(join(f.project, 'keep.txt'), 'utf8'), 'original');
  assert.deepEqual((await loadConfig(f.configFile)).workspaces.map(w => workspaceProvider(w)).sort(), ['claude', 'opencode']);
});

test('legacy shared projects split by existing conversation provider; a crash after moving references safely replays', async t => {
  const f = await fixture(t); t.after(() => f.store.close());
  f.config.workspaces.push({ id: 'legacy', name: 'Original name', path: f.project }, { id: 'empty', name: 'Empty', path: f.root });
  await writeFile(f.configFile, JSON.stringify(f.config));
  const conversations = providers.map(provider => {
    const c = f.store.createConversation('legacy', `Title ${provider}`, 'default', false, provider);
    f.store.setSession(c.id, `exact-${provider}`);
    const { run } = f.store.submit(c.id, `request-${provider}`, 'Preserved prompt'); f.store.status(run.id, 'completed');
    return { ...c, runId: run.id };
  });
  await assert.rejects(f.registry.isolateAgents(() => f.store.workspaceAgentUsage(), moves => { f.store.moveWorkspaceAgents(moves); throw new Error('crash_after_commit'); }), /crash_after_commit/);
  const pending = await loadConfig(f.configFile);
  assert.equal(pending.pendingWorkspaceAgentMoves?.length, providers.length - 1);
  assert.equal(pending.workspaces.length, providers.length + 1);
  const restarted = new WorkspaceRegistry(f.configFile, pending.workspaces);
  await restarted.isolateAgents(() => f.store.workspaceAgentUsage(), moves => f.store.moveWorkspaceAgents(moves));
  const config = await loadConfig(f.configFile);
  assert.equal(config.pendingWorkspaceAgentMoves, undefined);
  assert.equal(config.workspaces.find(w => w.id === 'empty')?.provider, 'claude');
  for (const original of conversations) {
    const current = f.store.conversation(original.id), workspace = config.workspaces.find(w => w.id === current.workspaceId)!;
    assert.equal(workspace.provider, original.provider);
    assert.equal(workspace.path, f.project); assert.equal(workspace.name, 'Original name');
    assert.equal(current.providerSessionId, `exact-${original.provider}`);
    assert.equal(f.store.run(original.runId).requestId, `request-${original.provider}`);
    assert.equal(f.store.snapshot(original.id).messages[0]?.text, 'Preserved prompt');
  }
  assert.equal(f.store.conversation(conversations[0]!.id).workspaceId, 'legacy');
  await restarted.isolateAgents(() => f.store.workspaceAgentUsage(), moves => f.store.moveWorkspaceAgents(moves));
  assert.equal((await loadConfig(f.configFile)).workspaces.length, providers.length + 1);
});
