import test from 'node:test';
import assert from 'node:assert/strict';
import { setImmediate } from 'node:timers/promises';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import type { NarratorSession, ServerEvent, Provider } from '../src/domain/types.js';
import { NarrationSource, stableBoundary } from '../src/services/narration-source.js';
import { FakeAdapter, testWorkspace, until } from './helpers.js';

class NarratorAdapter extends FakeAdapter {
  prompts: any[] = [];
  models: string[] = [];
  fail = false;
  gate?: Promise<void>;
  closeGate?: Promise<void>;
  async openNarrator(model: string, _signal: AbortSignal, _provider?: Provider): Promise<NarratorSession> {
    this.models.push(model);
    return { close:async () => { await this.closeGate; }, generate:async (prompt,onText) => {
      this.prompts.push(JSON.parse(prompt));
      await this.gate;
      if (this.fail) throw new Error('fake_failed');
      onText('第一点，保留原始数字 42。');
    }};
  }
}
async function fixture(t: any) {
  const root = await testWorkspace(t), store = new Store(':memory:'), adapter = new NarratorAdapter();
  const c = store.createConversation('p','Voice');
  store.setApproval(c.id,'device','ask',0);
  const coordinator = new Coordinator(store,[{id:'p',name:'Project',path:root}],adapter);
  const audio: string[] = [], notices: any[] = [], events: ServerEvent[] = [];
  coordinator.events.on('event',event => events.push(event));
  coordinator.narration.connect('a'.repeat(32),{conversationId:c.id,deviceId:'device',stop:() => {},notice:event => notices.push(event),
    speak:async text => { for await (const delta of text) audio.push(delta); }});
  t.after(async () => { await coordinator.shutdown(); store.close(); });
  const submit = (id='request') => coordinator.submit(c.id,id,'第二个方案是什么？','device','voice_conversation','ask','default',[],'a'.repeat(32));
  return {store,adapter,c,coordinator,audio,notices,events,submit};
}

test('source waits for complete Markdown structures, consumes final snapshots once and marks corrections',() => {
  const source = new NarrationSource();
  source.update('m','先给结论。\n```ts\nconst value = 42;\n',false);
  assert.equal(source.take(),'先给结论。');
  assert.equal(source.take(),'');
  source.update('m','```\n\n|项目|结果|\n|---|---|\n|A|42|\n',false);
  assert.equal(source.take(),'```ts\nconst value = 42;\n```');
  source.update('m','\n检查通过。',false);
  assert.equal(source.take(),'|项目|结果|\n|---|---|\n|A|42|\n\n检查通过。');
  source.update('m','先给结论。\n```ts\nconst value = 42;\n```\n\n|项目|结果|\n|---|---|\n|A|42|\n\n检查通过。',true);
  assert.equal(source.take(),'');
  source.update('m','更正：检查没有通过。',true);
  assert.match(source.take(),/原文更正.*\n更正：检查没有通过。/);
  assert.equal(stableBoundary('一句完整的话。后面还没写完'),'一句完整的话。'.length);
});

test('narration starts before task completion, shares effective model, preserves IDs and publishes contiguous events',async t => {
  const f = await fixture(t), {run} = f.submit();
  await until(() => f.adapter.calls.length === 1);
  f.adapter.emit({type:'model.effective',payload:{model:'actual-model'}});
  f.adapter.emit({type:'message.delta',payload:{messageId:'answer',text:'原文数字是 42。'}});
  await until(() => f.audio.join('').includes('42'));
  assert.equal(f.store.run(run.id).status,'running');
  assert.deepEqual(f.adapter.models,['actual-model']);
  assert.equal(f.adapter.calls[0]!.sessionId,null);
  assert.equal(f.adapter.calls[0]!.prompt,'第二个方案是什么？');
  assert.equal(f.adapter.prompts[0].taskCompleted,false);
  f.adapter.emit({type:'message.completed',payload:{messageId:'answer',text:'原文数字是 42。'}});
  f.adapter.finish({cancelled:false});
  await until(() => f.notices.some(n => n.type === 'narration.done'));
  assert.equal(f.adapter.prompts.length,1);
  assert.equal(f.store.narrations.list(f.c.id)[0]!.status,'completed');
  assert.equal(f.store.snapshot(f.c.id).messages.at(-1)!.text,'原文数字是 42。');
  assert.deepEqual(f.events.map(e => e.seq),f.events.map((_,i) => i+1));
  assert.equal(f.submit().run.id,run.id);
  assert.equal(f.adapter.calls.length,1);
});

test('narration failure and voice cancellation never cancel the coding task or replay its request',async t => {
  const f = await fixture(t); f.adapter.fail = true;
  const {run} = f.submit(); await until(() => f.adapter.calls.length === 1);
  f.adapter.emit({type:'model.effective',payload:{model:'actual-model'}});
  f.adapter.emit({type:'message.completed',payload:{messageId:'m',text:'执行原文。'}});
  await until(() => f.store.narrations.list(f.c.id)[0]?.status === 'failed');
  assert.equal(f.store.run(run.id).status,'running');
  f.coordinator.narration.disconnect('a'.repeat(32));
  assert.equal(f.submit().run.id,run.id);
  assert.throws(() => f.coordinator.submit(f.c.id,'request','第二个方案是什么？','device','voice_conversation','ask','default',[],'b'.repeat(32)),/request_id_conflict/);
  f.adapter.finish({cancelled:false});
  await until(() => f.store.run(run.id).status === 'completed');
});

test('session ownership is checked and historical narration is supplied only as reference, not as the raw question',async t => {
  const f = await fixture(t);
  assert.throws(() => f.coordinator.submit(f.c.id,'bad','Question','other','voice_conversation','ask','default',[],'a'.repeat(32)),/voice_session_not_found/);
  const {run} = f.submit(); await until(() => f.adapter.calls.length === 1);
  f.adapter.emit({type:'model.effective',payload:{model:'actual-model'}});
  f.adapter.emit({type:'message.completed',payload:{messageId:'m',text:'两个方案。'}});
  f.adapter.finish({cancelled:false});
  await until(() => f.store.narrations.list(f.c.id)[0]?.status === 'completed');
  f.submit('next'); await until(() => f.adapter.calls.length === 2);
  assert.match(f.adapter.calls[1]!.prompt,/第二个方案是什么？[\s\S]*历史数据[\s\S]*42/);
  assert.equal(f.store.run(run.id).prompt,'第二个方案是什么？');
});

test('Server recovery cancels incomplete narration durably and deletion removes only its Xon projection',() => {
  const store = new Store(':memory:');
  try {
    const c = store.createConversation('p','History'),{run} = store.submit(c.id,'request','Q');
    store.record(c.id,run.id,{type:'narration.delta',payload:{narrationId:run.id,text:'未完成讲解',sourceStartSeq:1,sourceEndSeq:2}});
    store.recover();
    assert.equal(store.narrations.list(c.id)[0]!.status,'cancelled');
    assert.equal(store.events(c.id,0).filter(e => e.type === 'narration.cancelled').length,1);
    store.recover();
    assert.equal(store.events(c.id,0).filter(e => e.type === 'narration.cancelled').length,1);
    store.deleteConversation(c.id);
    assert.deepEqual(store.narrations.list(c.id),[]);
  } finally { store.close(); }
});

test('waiting hints are rate limited, use actual tool stages and never invoke the narrator model',async t => {
  const f = await fixture(t), {run} = f.submit();
  await until(() => f.adapter.calls.length === 1);
  t.mock.timers.enable({apis:['setInterval','Date']});
  // Restart the auxiliary timer under the mock clock without resubmitting work.
  f.coordinator.narration.skip('a'.repeat(32));
  const queued = f.events.find(e => e.type === 'run.queued')!;
  f.coordinator.narration.start(run,queued);
  f.adapter.emit({type:'tool.started',payload:{toolUseId:'read',toolName:'Read',input:{}}});
  await setImmediate();
  t.mock.timers.tick(3000); await setImmediate();
  assert.equal(f.notices.filter(n => n.type === 'narration.progress').length,1);
  assert.match(f.notices.find(n => n.type === 'narration.progress').text,/查看相关内容/);
  f.adapter.emit({type:'tool.completed',payload:{toolUseId:'read'}}); await setImmediate();
  t.mock.timers.tick(19500); await setImmediate();
  assert.equal(f.notices.filter(n => n.type === 'narration.progress').length,1);
  t.mock.timers.tick(500); await setImmediate();
  assert.equal(f.notices.filter(n => n.type === 'narration.progress').length,2);
  assert.equal(f.notices.filter(n => n.type === 'narration.progress').at(-1).text,'我还在处理，请稍等一会。');
  t.mock.timers.tick(60000); await setImmediate();
  assert.equal(f.notices.filter(n => n.type === 'narration.progress').length,3);
  assert.equal(f.adapter.prompts.length,0);
  assert.equal(f.store.run(run.id).status,'running');
});

test('approval answers preserve narration and resume the deferred explanation after the real interaction resolves',async t => {
  const f = await fixture(t); let resume!: () => void;
  f.adapter.gate = new Promise<void>(resolve => {resume=resolve;});
  const {run} = f.submit(); await until(() => f.adapter.calls.length === 1);
  f.adapter.emit({type:'model.effective',payload:{model:'actual-model'}});
  f.adapter.emit({type:'message.completed',payload:{messageId:'m',text:'解释前一段结果。'}});
  await until(() => f.adapter.prompts.length === 1);
  const answer = f.adapter.ask({toolUseId:'approval',toolName:'Bash',input:{command:'echo test'}});
  await setImmediate();
  f.coordinator.narration.utterance('a'.repeat(32));
  assert.equal(f.store.narrations.list(f.c.id)[0]!.status,'streaming');
  const interaction = f.store.snapshot(f.c.id).interactions.find(i => i.status === 'pending')!;
  resume(); await setImmediate();
  f.coordinator.respond(interaction.id,interaction.digest,{allow:true},'device');
  await answer;
  await until(() => f.adapter.prompts.length >= 2);
  assert.match(f.adapter.prompts[1].source,/用户交互暂停/);
  f.adapter.finish({cancelled:false});
  await until(() => f.store.run(run.id).status === 'completed');
});

test('cancelled auxiliary inference cannot publish late text and shutdown waits for its cleanup',async t => {
  const f = await fixture(t); let resume!: () => void;
  f.adapter.gate = new Promise<void>(resolve => {resume=resolve;});
  const {run} = f.submit(); await until(() => f.adapter.calls.length === 1);
  f.adapter.emit({type:'model.effective',payload:{model:'actual-model'}});
  f.adapter.emit({type:'message.completed',payload:{messageId:'m',text:'正在生成。'}});
  await until(() => f.adapter.prompts.length === 1);
  let release!: () => void;
  f.adapter.closeGate = new Promise<void>(resolve => {release=resolve;});
  f.coordinator.narration.disconnect('a'.repeat(32));
  const before = f.store.events(f.c.id,0).length;
  resume(); await setImmediate(); await setImmediate();
  assert.equal(f.store.events(f.c.id,0).length,before);
  assert.equal(f.store.narrations.list(f.c.id)[0]!.text,'');
  assert.equal(f.store.run(run.id).status,'running');
  let stopped = false;
  const shutdown = f.coordinator.shutdown().then(() => {stopped=true;});
  assert.throws(() => f.submit('while-stopping'),/host_stopping/);
  await setImmediate();
  assert.equal(stopped,false);
  release(); await shutdown;
});
