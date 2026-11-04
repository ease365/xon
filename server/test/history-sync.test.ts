import test from 'node:test';
import assert from 'node:assert/strict';
import { join } from 'node:path';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { AgentRegistry } from '../src/adapters/registry.js';
import { providers, type Provider } from '../src/domain/types.js';
import { historySnapshot, type HistoryMessage, type HistoryReader, type HistorySnapshot } from '../src/domain/history.js';
import { buildServer } from '../src/api/server.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

const initial: HistoryMessage[] = [{ id: 'u1', role: 'user', text: 'Question', createdAt: '2025-01-01T00:00:00.000Z' }, { id: 'a1', role: 'assistant', text: 'Answer', createdAt: '2025-01-01T00:00:01.000Z' }];
class HistoryAdapter extends FakeAdapter {
  snapshots = new Map<string, HistorySnapshot>();
  gate?: (id: string, signal: AbortSignal) => Promise<void>;
  listGate?: (signal: AbortSignal) => Promise<void>;
  historyReader(): HistoryReader {
    const adapter = this;
    return {
      async *list(cwd, signal) {
        await adapter.listGate?.(signal);
        for (const snapshot of adapter.snapshots.values()) if (snapshot.cwd === cwd) yield snapshot;
      },
      async read(_cwd, id, signal) {
        await adapter.gate?.(id, signal);
        const snapshot = adapter.snapshots.get(id); if (!snapshot) throw new Error('history_missing');
        return structuredClone(snapshot);
      },
    };
  }
}
async function fixture(t: test.TestContext, provider: Provider = 'claude') {
  const cwd = await testWorkspace(t), path = join(cwd, 'history.sqlite');
  const store = new Store(path), adapter = new HistoryAdapter();
  const workspace = { id: 'project', name: 'Project', path: cwd, provider };
  adapter.snapshots.set('native-session', historySnapshot({ id: 'native-session', cwd, title: 'Native title' }, structuredClone(initial)));
  const registry = new AgentRegistry([{ id: provider, adapter, available: true }]);
  const coordinator = new Coordinator(store, [workspace], registry), app = await buildServer(coordinator);
  t.after(async () => { await app.close(); store.close(); });
  const device = store.pair(store.newPairing().secret, 'Phone');
  const headers = { authorization: `Bearer ${device.token}` };
  const sync = async (request = 'sync-one') => {
    const response = await app.inject({ method: 'POST', url: '/v1/workspaces/project/history-sync', headers, payload: { provider, clientRequestId: request } });
    assert.ok([200, 202].includes(response.statusCode));
    const id = response.json().job.id;
    await until(() => !['queued', 'running'].includes(coordinator.history.get(id, device.deviceId).status));
    return coordinator.history.get(id, device.deviceId);
  };
  return { cwd, path, store, adapter, registry, coordinator, app, device, headers, sync, provider, workspace };
}

for (const provider of providers) {
  test(`${provider} imports, deduplicates, appends external history, resumes exact native ID and links Xon messages`, async t => {
    const f = await fixture(t, provider);
    const job = await f.sync(); assert.equal(job.added, 1);
    const c = f.store.conversations()[0]!;
    assert.equal(c.providerSessionId, 'native-session'); assert.equal(c.provider, provider);
    const first = f.store.snapshot(c.id);
    assert.equal(first.runs.length, 0); assert.equal(first.messages.length, 2);
    assert.equal(first.messages[0]?.runId, null); assert.equal(first.messages[0]?.createdAt, initial[0]!.createdAt);
    const firstIds = first.messages.map(m => m.id);
    assert.equal((await f.sync('sync-two')).skipped, 1);
    assert.deepEqual(f.store.snapshot(c.id).messages.map(m => m.id), firstIds);
    const source = f.adapter.snapshots.get('native-session')!;
    source.messages.push({ id: 'u2', role: 'user', text: 'External' }, { id: 'a2', role: 'assistant', text: 'External reply' });
    f.adapter.snapshots.set(source.id, historySnapshot(source, source.messages));
    assert.equal((await f.sync('sync-three')).updated, 1);
    assert.equal(f.store.snapshot(c.id).messages.length, 4);
    await f.coordinator.setApprovalMode(c.id, f.device.deviceId, 'ask', 0);
    const run = f.coordinator.submit(c.id, 'send-one', 'Continue', f.device.deviceId, 'text', 'ask').run;
    await until(() => f.adapter.calls.length === 1);
    assert.equal(f.adapter.calls[0]!.sessionId, 'native-session');
    assert.equal(f.adapter.calls[0]!.approvalMode, 'ask');
    f.adapter.emit({ type: 'message.completed', payload: { messageId: 'new-answer', text: 'New answer' } });
    source.messages.push({ id: 'u3', role: 'user', text: 'Continue' }, { id: 'a3', role: 'assistant', text: 'New answer' });
    f.adapter.snapshots.set(source.id, historySnapshot(source, source.messages));
    f.adapter.finish({ cancelled: false });
    await until(() => f.store.run(run.id).status === 'completed');
    const after = f.store.snapshot(c.id);
    assert.equal(after.messages.length, 6);
    assert.equal(after.messages[4]!.runId, run.id); assert.equal(after.messages[5]!.id, `${run.id}:new-answer`);
    const ids = after.messages.map(m => m.id);
    assert.equal((await f.sync('sync-four')).skipped, 1);
    assert.deepEqual(f.store.snapshot(c.id).messages.map(m => m.id), ids);
    f.coordinator.renameConversation(c.id, 'My title', f.store.conversation(c.id).titleRevision!);
    source.messages.push({ id: 'u4', role: 'user', text: 'More' });
    f.adapter.snapshots.set(source.id, historySnapshot({ ...source, title: 'Changed native title' }, source.messages));
    await f.sync('sync-five');
    assert.equal(f.store.conversation(c.id).title, 'My title');
    f.coordinator.deleteConversation(c.id);
    assert.equal((await f.sync('sync-six')).skipped, 1);
    assert.equal(f.store.conversations().length, 0);
    assert.ok(f.adapter.snapshots.has('native-session'));
  });
}

test('sync API binds jobs to device/project, replays request IDs and hides unsupported capabilities', async t => {
  const f = await fixture(t);
  const one = await f.sync(); const replay = await f.sync(); assert.equal(one.id, replay.id);
  const other = f.store.pair(f.store.newPairing().secret, 'Other');
  assert.equal((await f.app.inject({ url: `/v1/history-sync/${one.id}`, headers: { authorization: `Bearer ${other.token}` } })).statusCode, 404);
  assert.equal((await f.app.inject({ url: `/v1/history-sync/${one.id}` })).statusCode, 401);
  assert.equal((await f.app.inject({ method: 'POST', url: '/v1/workspaces/project/history-sync', headers: f.headers, payload: { provider: 'codex', clientRequestId: 'wrong' } })).statusCode, 404);
  assert.equal((await f.app.inject({ url: '/v1/host', headers: f.headers })).json().agents[0].capabilities.historySync, true);
  assert.equal(new AgentRegistry([{ id: 'claude', adapter: new FakeAdapter(), available: true }]).agents()[0]!.capabilities.historySync, false);
});

test('rewritten/branched histories and uncorrelated legacy Xon conversations are skipped without data loss', async t => {
  const f = await fixture(t); await f.sync();
  const c = f.store.conversations()[0]!, before = f.store.snapshot(c.id).messages;
  f.adapter.snapshots.set('native-session', historySnapshot({ id: 'native-session', cwd: f.cwd }, [{ ...initial[0]!, text: 'Changed' }]));
  const job = await f.sync('changed'); assert.equal(job.skipped, 1); assert.equal(job.issues[0]!.reason, 'history_conflict');
  assert.deepEqual(f.store.snapshot(c.id).messages, before);
  const old = f.store.createConversation('project', 'Legacy'); f.store.setSession(old.id, 'legacy');
  f.adapter.snapshots.set('legacy', historySnapshot({ id: 'legacy', cwd: f.cwd }, structuredClone(initial)));
  const result = await f.sync('legacy');
  assert.equal(result.skipped, 2); assert.equal(f.store.conversations().length, 2);
  assert.equal(f.store.snapshot(old.id).messages.length, 0);
});

test('native updates/missing sessions block imported continuation before calling the model', async t => {
  const f = await fixture(t); await f.sync();
  const c = f.store.conversations()[0]!;
  const snapshot = f.adapter.snapshots.get('native-session')!;
  snapshot.messages.push({ id: 'external', role: 'user', text: 'New external' });
  f.adapter.snapshots.set(snapshot.id, historySnapshot(snapshot, snapshot.messages));
  const first = f.coordinator.submit(c.id, 'stale', 'Unsafe stale send', f.device.deviceId).run;
  await until(() => f.store.run(first.id).status === 'failed');
  assert.equal(f.adapter.calls.length, 0);
  assert.ok(f.store.events(c.id, 0).some(e => e.type === 'run.failed' && e.payload.reason === 'history_changed'));
  f.adapter.snapshots.delete(snapshot.id);
  const missing = f.coordinator.submit(c.id, 'missing', 'Do not create replacement', f.device.deviceId).run;
  await until(() => f.store.run(missing.id).status === 'failed');
  assert.equal(f.adapter.calls.length, 0); assert.equal(f.store.conversation(c.id).providerSessionId, snapshot.id);
  assert.equal(f.store.snapshot(c.id).messages[0]!.text, 'Question');
});

test('one unreadable session does not stop others; queued cancellation and restart retain committed imports', async t => {
  const f = await fixture(t);
  f.adapter.snapshots.set('bad', historySnapshot({ id: 'bad', cwd: f.cwd }, structuredClone(initial)));
  f.adapter.gate = async id => { if (id === 'bad') throw new Error('history_invalid'); };
  const first = await f.sync(); assert.equal(first.added, 1); assert.equal(first.failed, 1);
  f.adapter.listGate = signal => new Promise((_, reject) => signal.addEventListener('abort', () => reject(new Error('aborted')), { once: true }));
  const { job } = f.coordinator.history.start(f.workspace, f.device.deviceId, 'cancel');
  f.coordinator.history.cancel(job.id, f.device.deviceId);
  await until(() => f.coordinator.history.get(job.id, f.device.deviceId).status === 'cancelled');
  const queued = f.store.history.createJob({ ...f.workspace, id: 'restart-project' }, 'claude', f.device.deviceId, 'restart').job;
  f.store.history.recover();
  assert.equal(f.store.history.job(queued.id, f.device.deviceId).status, 'interrupted');
  assert.equal(f.store.snapshot(f.store.conversations()[0]!.id).messages.length, 2);
});

test('active conversations are skipped and source-read locks protect against send/delete races', async t => {
  const f = await fixture(t); await f.sync();
  const c = f.store.conversations()[0]!;
  let entered = false, release!: () => void;
  f.adapter.gate = async () => { entered = true; await new Promise<void>(resolve => { release = resolve; }); };
  const { job } = f.coordinator.history.start(f.workspace, f.device.deviceId, 'lock');
  await until(() => entered);
  assert.throws(() => f.coordinator.submit(c.id, 'locked', 'Do not send', f.device.deviceId), /history_sync_busy/);
  assert.throws(() => f.coordinator.deleteConversation(c.id), /history_sync_busy/);
  release(); await until(() => f.coordinator.history.get(job.id, f.device.deviceId).status === 'completed');
  f.adapter.gate = undefined;
  const run = f.coordinator.submit(c.id, 'active', 'Running', f.device.deviceId).run;
  await until(() => f.adapter.calls.length === 1);
  assert.equal((await f.sync('while-running')).skipped, 1);
  f.adapter.finish({ cancelled: true });
  await until(() => f.store.run(run.id).status === 'cancelled');
});

test('ambiguous appended native runs are not matched by repeated text', async t => {
  const f = await fixture(t); await f.sync();
  const c = f.store.conversations()[0]!, run = f.coordinator.submit(c.id, 'one', 'same prompt', f.device.deviceId).run;
  await until(() => f.adapter.calls.length === 1);
  f.adapter.emit({ type: 'message.completed', payload: { messageId: 'reply', text: 'same reply' } });
  const snapshot = f.adapter.snapshots.get('native-session')!;
  for (let i = 0; i < 2; i++) snapshot.messages.push({ id: `u${i + 10}`, role: 'user', text: 'same prompt' }, { id: `a${i + 10}`, role: 'assistant', text: 'same reply' });
  f.adapter.snapshots.set(snapshot.id, historySnapshot(snapshot, snapshot.messages));
  f.adapter.finish({ cancelled: false }); await until(() => f.store.run(run.id).status === 'completed');
  const before = f.store.snapshot(c.id).messages;
  assert.equal((await f.sync('ambiguous')).skipped, 1);
  assert.deepEqual(f.store.snapshot(c.id).messages, before);
});

test('cancelling a partially committed batch retains completed imports and retry imports only the remainder', async t => {
  const f = await fixture(t);
  f.adapter.snapshots.set('second', historySnapshot({ id:'second',cwd:f.cwd }, structuredClone(initial)));
  let entered=false;
  f.adapter.gate=async(id,signal)=>{
    if(id==='second') { entered=true; await new Promise((_,reject)=>signal.addEventListener('abort',()=>reject(new Error('cancelled')),{once:true})); }
  };
  const {job}=f.coordinator.history.start(f.workspace,f.device.deviceId,'partial');
  await until(()=>entered); assert.equal(f.store.conversations().length,1);
  f.coordinator.history.cancel(job.id,f.device.deviceId);
  await until(()=>f.coordinator.history.get(job.id,f.device.deviceId).status==='cancelled');
  assert.equal(f.store.conversations().length,1); assert.equal(f.coordinator.history.get(job.id,f.device.deviceId).added,1);
  f.adapter.gate=undefined;
  const retry=await f.sync('partial-retry'); assert.equal(retry.added,1); assert.equal(retry.skipped,1);
});

test('successful execution with delayed native flush stays pending, then links exact existing message IDs', async t => {
  const f=await fixture(t); await f.sync(); const c=f.store.conversations()[0]!;
  const run=f.coordinator.submit(c.id,'delayed','Continue',f.device.deviceId).run;
  await until(()=>f.adapter.calls.length===1);
  f.adapter.emit({type:'message.completed',payload:{messageId:'delayed-answer',text:'Delayed'}});
  f.adapter.finish({cancelled:false}); await until(()=>f.store.run(run.id).status==='completed');
  assert.deepEqual(f.store.history.pending(c.id),[run.id]);
  assert.equal((await f.sync('not-flushed')).skipped,1);
  const before=f.store.snapshot(c.id).messages.map(m=>m.id), source=f.adapter.snapshots.get('native-session')!;
  source.messages.push({id:'delayed-u',role:'user',text:'Continue'},{id:'delayed-a',role:'assistant',text:'Delayed'});
  f.adapter.snapshots.set(source.id,historySnapshot(source,source.messages));
  await f.sync('flushed');
  assert.deepEqual(f.store.snapshot(c.id).messages.map(m=>m.id),before); assert.deepEqual(f.store.history.pending(c.id),[]);
});

test('native title changes update imported titles only, and source removal never deletes imported history', async t => {
  const f=await fixture(t); await f.sync(); const c=f.store.conversations()[0]!, source=f.adapter.snapshots.get('native-session')!;
  f.adapter.snapshots.set(source.id,{...source,title:'Native rename'});
  assert.equal((await f.sync('rename')).updated,1); assert.equal(f.store.conversation(c.id).title,'Native rename');
  f.adapter.snapshots.delete(source.id); assert.equal((await f.sync('removed')).found,0);
  assert.equal(f.store.snapshot(c.id).messages.length,2); assert.equal(f.store.conversation(c.id).providerSessionId,source.id);
});
