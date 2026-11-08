import test from 'node:test';
import assert from 'node:assert/strict';
import { setImmediate } from 'node:timers/promises';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { FakeAdapter, testWorkspace } from './helpers.js';
import { buildServer } from '../src/api/server.js';
import { LiveKitVoice, liveKitConfig } from '../src/speech/livekit.js';
import { LiveKitSTT, LiveKitTTS } from '../src/speech/livekit-speech.js';
import { AsyncStream } from '../src/speech/async-stream.js';
import { initializeLogger, stt, VADEventType, type VAD as Detector, type VADEvent } from '@livekit/agents';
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
test('stalled transcript ends a noisy turn, waits for final text and re-arms the next turn', async t => {
  initializeLogger({ pretty: false, level: 'silent' });
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const detector = new AsyncStream<VADEvent>();
  let flushes = 0;
  const vad = { stream: () => Object.assign(detector, { flush() { flushes++; } }) } as unknown as Detector;
  const turns: { text: (text: string, final: boolean) => void; finishes: number; closes: number }[] = [];
  const provider = new LiveKitSTT({
    configured: true,
    synthesize: async () => Buffer.alloc(0),
    recognize(text) {
      const turn = { text, finishes: 0, closes: 0 };
      turns.push(turn);
      return { ready: Promise.resolve(), write() {}, finish() { turn.finishes++; }, close() { turn.closes++; } };
    },
  }, vad);
  const stream = provider.stream();
  const transcripts: string[] = [];
  const received = (async () => {
    for await (const event of stream) {
      if (event.type === stt.SpeechEventType.FINAL_TRANSCRIPT) transcripts.push(event.alternatives![0]!.text);
    }
  })();
  const vadEvent = (type: VADEventType) => detector.push({ type, frames: [],
    samplesIndex: 0, timestamp: 0, speechDuration: 0, silenceDuration: 0, probability: 0,
    inferenceDuration: 0, speaking: type === VADEventType.START_OF_SPEECH,
    rawAccumulatedSilence: 0, rawAccumulatedSpeech: 0 });
  try {
    vadEvent(VADEventType.START_OF_SPEECH);
    t.mock.timers.tick(0);
    await setImmediate();
    const first = turns[0]!;
    first.text('……', false);
    t.mock.timers.tick(3000);
    assert.equal(first.finishes, 0);

    first.text('请检查', false);
    t.mock.timers.tick(2000);
    first.text('请检查日志', false);
    t.mock.timers.tick(2000);
    first.text('请检查 日志。', false);
    t.mock.timers.tick(999);
    assert.equal(first.finishes, 0);
    t.mock.timers.tick(1);
    assert.equal(first.finishes, 1);
    assert.equal(flushes, 1);
    assert.deepEqual(transcripts, []);

    vadEvent(VADEventType.START_OF_SPEECH);
    await setImmediate();
    assert.equal(turns.length, 1);
    first.text('请检查日志。', true);
    await setImmediate();
    const second = turns[1]!;
    first.text('迟到的重复结果', true);
    second.text('再看错误', false);
    vadEvent(VADEventType.END_OF_SPEECH);
    await setImmediate();
    assert.equal(second.finishes, 1);
    second.text('再看错误。', true);
    await setImmediate();
    t.mock.timers.tick(3000);
    assert.equal(flushes, 1);
    assert.equal(second.finishes, 1);
    assert.deepEqual(transcripts, ['请检查日志。', '再看错误。']);

    vadEvent(VADEventType.START_OF_SPEECH);
    await setImmediate();
    const third = turns[2]!;
    third.text('取消之前的识别', false);
    stream.close();
    t.mock.timers.tick(60000);
    assert.equal(third.finishes, 0);
    assert.equal(third.closes, 1);
  } finally { stream.close(); await received; }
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
