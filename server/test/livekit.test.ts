import test from 'node:test';
import assert from 'node:assert/strict';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { FakeAdapter, testWorkspace } from './helpers.js';
import { buildServer } from '../src/api/server.js';
import { LiveKitVoice, liveKitConfig } from '../src/speech/livekit.js';
import { LiveKitTTS } from '../src/speech/livekit-speech.js';
import { initializeLogger } from '@livekit/agents';
import { VAD } from '@livekit/agents-plugin-silero';
import { RoomServiceClient } from 'livekit-server-sdk';

test('LiveKit config accepts only loopback signaling and needs complete credentials', () => {
  assert.equal(liveKitConfig({} as NodeJS.ProcessEnv), undefined);
  const env = { XON_LIVEKIT_URL: 'ws://127.0.0.1:17880', XON_LIVEKIT_API_KEY: 'test', XON_LIVEKIT_API_SECRET: 'test-secret-long-enough-for-isolated-tests' };
  assert.equal(liveKitConfig(env)?.url, env.XON_LIVEKIT_URL);
  for (const url of ['ws://192.168.0.1:7880', 'https://remote.test', 'ws://x:y@127.0.0.1:7880', 'ws://127.0.0.1:7880/admin']) assert.throws(() => liveKitConfig({ ...env, XON_LIVEKIT_URL: url }));
});
test('deleting a voice session while readiness is pending cancels only its own creation', async () => {
  const store = new Store(':memory:');
  const coordinator = new Coordinator(store, [], new FakeAdapter());
  const provider = { configured: true, synthesize: async () => Buffer.alloc(0),
    recognize: () => { throw new Error('unused'); } };
  const service = new LiveKitVoice(undefined, coordinator, provider);
  const gates: ((ready: boolean) => void)[] = [];
  service.available = () => new Promise(resolve => { gates.push(resolve); });
  try {
    const first = service.create('a'.repeat(32), 'conversation', 'device', 'token');
    const second = service.create('b'.repeat(32), 'conversation', 'other-device', 'other-token');
    const cancelled = assert.rejects(first, { code: 'voice_session_not_found' });
    const untouched = assert.rejects(second, { code: 'livekit_unavailable' });
    await service.close('a'.repeat(32), 'other-device');
    await service.close('b'.repeat(32), 'device');
    await service.close('a'.repeat(32), 'device');
    gates[0]!(true);
    gates[1]!(false);
    await Promise.all([cancelled, untouched]);
  } finally { await service.shutdown(); store.close(); }
});
test('cancellation deletes a LiveKit room created before the host received its reply', async t => {
  const store = new Store(':memory:');
  const coordinator = new Coordinator(store, [{ id: 'p', name: 'P', path: await testWorkspace(t) }], new FakeAdapter());
  const conversation = store.createConversation('p', 'Voice');
  const device = store.pair(store.newPairing().secret, 'Phone');
  const config = { url: 'ws://127.0.0.1:17880', apiKey: 'test', apiSecret: 'test-secret' };
  const service = new LiveKitVoice(config, coordinator, {
    configured: true, synthesize: async () => Buffer.alloc(0),
    recognize: () => { throw new Error('unused'); },
  });
  service.available = async () => true;
  let roomRequested!: (name: string) => void;
  let finishRoom!: () => void;
  const requested = new Promise<string>(resolve => { roomRequested = resolve; });
  const reply = new Promise<void>(resolve => { finishRoom = resolve; });
  const deleted: string[] = [];
  t.mock.method(VAD, 'load', async () => ({ stream() { throw new Error('unused'); } }));
  t.mock.method(RoomServiceClient.prototype, 'createRoom', async ({ name }: { name: string }) => {
    roomRequested(name);
    await reply;
  });
  t.mock.method(RoomServiceClient.prototype, 'deleteRoom', async (name: string) => { deleted.push(name); });
  try {
    const id = 'c'.repeat(32);
    const opening = service.create(id, conversation.id, device.deviceId, device.token);
    const rejected = assert.rejects(opening, { code: 'voice_session_not_found', statusCode: 404 });
    const room = await Promise.race([
      requested,
      rejected.then(() => { throw new Error('creation ended before requesting a room'); }),
    ]);
    await service.close(id, device.deviceId);
    finishRoom();
    await rejected;
    assert.deepEqual(deleted, [room]);
  } finally { finishRoom(); await service.shutdown(); store.close(); }
});
test('streaming TTS is explicitly enabled for Xon sessions and legacy sessions retain chunked synthesis',async () => {
  initializeLogger({pretty:false,level:'silent'});
  const provider = {configured:true,synthesize:async () => Buffer.alloc(0),recognize:() => {throw new Error('unused');},
    async *streamSynthesize() {yield Buffer.alloc(960);}};
  const legacy = new LiveKitTTS(provider), xon = new LiveKitTTS(provider,true);
  try { assert.equal(legacy.capabilities.streaming,false); assert.equal(xon.capabilities.streaming,true); }
  finally { await legacy.close(); await xon.close(); }
});
test('voice routes require device authorization, unavailable services are explicit, and signaling cannot proxy admin APIs', async () => {
  const store = new Store(':memory:');
  const coordinator = new Coordinator(store, [], new FakeAdapter());
  const device = store.pair(store.newPairing().secret, 'test');
  const app = await buildServer(coordinator);
  try {
    assert.equal((await app.inject({ method: 'POST', url: '/v1/voice/sessions', payload: {} })).statusCode, 401);
    const host = await app.inject({ url: '/v1/host', headers: { authorization: `Bearer ${device.token}` } });
    assert.deepEqual(host.json().speech.livekit, { configured: false, available: false, xonNarration:false });
    const attempt = await app.inject({ method: 'POST', url: '/v1/voice/sessions', headers: { authorization: `Bearer ${device.token}` }, payload: { id: 'a'.repeat(32), conversationId: '00000000-0000-4000-8000-000000000001' } });
    assert.equal(attempt.statusCode, 503); assert.equal(attempt.json().error, 'livekit_unavailable');
    assert.equal((await app.inject({ url: '/v1/livekit/twirp/livekit.RoomService/ListRooms?access_token=invalid' })).statusCode, 401);
    const service = new LiveKitVoice(undefined, coordinator, { configured: false } as any);
    assert.equal(await service.admit('invalid'), false);
  } finally { await app.close(); store.close(); }
});
