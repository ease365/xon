// Isolated real LiveKit/RTC probe. Fake CLI/ASR/TTS; no production state or cloud.
import assert from 'node:assert/strict';
import { mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { randomBytes, X509Certificate } from 'node:crypto';
import { Room, RoomEvent, AudioSource, AudioFrame, LocalAudioTrack, TrackSource, TrackPublishOptions, AudioStream, dispose } from '@livekit/rtc-node';
import { Store } from '../server/src/storage/store.ts';
import { Coordinator } from '../server/src/domain/coordinator.ts';
import { LiveKitProcess } from '../server/src/speech/livekit-process.ts';
import { buildServer } from '../server/src/api/server.ts';

const root = await mkdtemp(join(tmpdir(), 'xon-livekit-probe-'));
const port = Number(process.env.XON_TEST_HOST_PORT ?? '18765');
const binary = process.env.XON_TEST_LIVEKIT_BINARY;
assert.ok(binary, 'XON_TEST_LIVEKIT_BINARY required');
const rtcPort = Number(process.env.XON_TEST_RTC_PORT ?? '17880');
const config = { url: `ws://127.0.0.1:${rtcPort}`, apiKey: randomBytes(12).toString('hex'), apiSecret: randomBytes(32).toString('hex') };
Object.assign(process.env, { XON_LIVEKIT_URL: config.url, XON_LIVEKIT_API_KEY: config.apiKey, XON_LIVEKIT_API_SECRET: config.apiSecret });
const iceLite = process.argv.includes('--ice-lite') ? '  use_ice_lite: true\n' : '';
const yaml = join(root, 'livekit.yaml');
await writeFile(yaml, `port: ${rtcPort}\nbind_addresses: ["127.0.0.1"]\nrtc:\n  use_external_ip: false\n${iceLite}  ips:\n    includes: ["${process.env.XON_TEST_LAN_IP ?? '127.0.0.1'}/32", "127.0.0.1/32"]\n  enable_loopback_candidate: true\n  udp_port: ${rtcPort + 2}\n  tcp_port: ${rtcPort + 1}\nkeys:\n  ${config.apiKey}: ${config.apiSecret}\nlogging:\n  level: error\n`, { mode: 0o600 });
const livekit = new LiveKitProcess();
const store = new Store(':memory:');
const device = store.pair(store.newPairing().secret, 'isolated-phone');
const conversation = store.createConversation('probe', 'isolated');
const narrationProbe = process.argv.includes('--narration');
let emitExecution, finishExecution, narrationCalls = 0;
const adapter = {
  async start(_request,emit) {
    if (!narrationProbe) throw new Error('models_disabled_in_probe');
    emitExecution = emit;
    const done = new Promise(resolve => { finishExecution = resolve; });
    return {done,interrupt:() => finishExecution({cancelled:true})};
  },
  async openNarrator(model) {
    assert.equal(model,'fake-effective-model');
    return {close:async () => {},generate:async (_prompt,onText) => { narrationCalls++; onText('我看过结果了，接下来解释关键结论。'); }};
  },
};
const coordinator = new Coordinator(store, [{ id: 'probe', name: 'Probe', path: root }], adapter);
const audioPath = process.env.XON_TEST_PCM;
assert.ok(audioPath, 'XON_TEST_PCM required');
const pcm = await readFile(audioPath);
const generated = spawnSync('ffmpeg', ['-loglevel', 'quiet', '-f', 's16le', '-ar', '16000', '-ac', '1', '-i', 'pipe:0', '-f', 'mp3', 'pipe:1'], { input: pcm, maxBuffer: 4000000 });
assert.equal(generated.status, 0);
let recognizedBytes = 0, emptyRecognition = false;
const speech = { configured: true,
  recognize(onText) {
    let closed = false;
    return { ready: Promise.resolve(), write(bytes) { recognizedBytes += bytes.length; },
      finish() { if (!closed) { onText(emptyRecognition ? '' : '隔离音频的最终转写', true); } }, close() { closed = true; } };
  }, async synthesize() { return generated.stdout; },
};
if (narrationProbe) {
  const converted = spawnSync('ffmpeg',['-loglevel','quiet','-f','s16le','-ar','16000','-ac','1','-i','pipe:0','-f','s16le','-ar','24000','-ac','1','pipe:1'],{input:pcm,maxBuffer:4000000});
  assert.equal(converted.status,0);
  speech.streamSynthesize = async function* (text,signal) {
    let sounded = false;
    for await (const delta of text) {
      if (signal.aborted) return;
      if (!delta.trim() || sounded) continue;
      sounded = true;
      for(let offset=0;offset<converted.stdout.length;offset+=1920) {
        if(signal.aborted) return;
        yield converted.stdout.subarray(offset,offset+1920);
      }
    }
  };
}
const cert = join(root, 'cert.pem'), key = join(root, 'key.pem');
assert.equal(spawnSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key, '-out', cert, '-days', '1', '-subj', '/CN=Xon Test', '-addext', 'subjectAltName=DNS:localhost,IP:127.0.0.1'], { stdio: 'ignore' }).status, 0);
let app, phone;
async function request(method, path, body) {
  const response = await app.inject({ method, url: path, headers: { authorization: `Bearer ${device.token}` }, ...(body ? { payload: body } : {}) });
  assert.ok(response.statusCode >= 200 && response.statusCode < 300, `probe HTTP ${response.statusCode} ${path}`);
  return response.json();
}
const until = async check => { const deadline = Date.now() + 60000; while (!check()) { assert.ok(Date.now() < deadline, 'probe timed out'); await new Promise(r => setTimeout(r, 30)); } };
try {
  await livekit.start(config, { ...process.env, XON_LIVEKIT_BINARY: binary, XON_LIVEKIT_CONFIG: yaml });
  app = await buildServer(coordinator, { key: await readFile(key), cert: await readFile(cert) }, speech);
  await app.listen({ host: '0.0.0.0', port });
  const id = randomBytes(16).toString('hex');
  const session = await request('POST', '/v1/voice/sessions', { id, conversationId: conversation.id,...(narrationProbe ? {xonNarration:true} : {}) });
  const replay = await request('POST', '/v1/voice/sessions', { id, conversationId: conversation.id,...(narrationProbe ? {xonNarration:true} : {}) });
  assert.equal(replay.token, session.token);
  assert.deepEqual(replay.startupMs, session.startupMs);
  for (const phase of ['availability', 'previous_room', 'vad', 'create_room', 'agent_join', 'agent_start', 'total']) {
    assert.ok(Number.isInteger(session.startupMs[phase]) && session.startupMs[phase] >= 0);
  }
  const stranger = store.pair(store.newPairing().secret, 'other-isolated-phone');
  assert.equal((await app.inject({ method: 'DELETE', url: `/v1/voice/sessions/${id}`, headers: { authorization: `Bearer ${stranger.token}` } })).statusCode, 404);
  assert.equal((await app.inject({ method: 'POST', url: `/v1/voice/sessions/${id}/control`, headers: { authorization: `Bearer ${device.token}` }, payload: { type: 'speak', purpose: 'reply', speechId: 'early', text: '未完成的回答' } })).statusCode, 409);
  assert.equal((await app.inject({ url: `/v1/livekit/admin?access_token=${session.token}` })).statusCode, 404);
  console.log('LIVEKIT_ROOM_CREATED');
  phone = new Room();
  const events = []; let frames = 0;
  phone.on(RoomEvent.DataReceived, data => { events.push(JSON.parse(Buffer.from(data).toString())); });
  phone.on(RoomEvent.TrackSubscribed, track => {
    void (async () => { const stream = new AudioStream(track, { sampleRate: 24000, numChannels: 1 }); for await (const frame of stream) frames += frame.samplesPerChannel; })();
  });
  await phone.connect(config.url, session.token, { autoSubscribe: true, dynacast: false });
  const source = new AudioSource(16000, 1);
  const track = LocalAudioTrack.createAudioTrack('probe', source);
  await phone.localParticipant.publishTrack(track, new TrackPublishOptions({ source: TrackSource.SOURCE_MICROPHONE }));
  await new Promise(r => setTimeout(r, 1500));
  for (const audio of [pcm, Buffer.alloc(32000 * 3)]) {
    for (let offset = 0; offset < audio.length; offset += 640) {
      const chunk = audio.subarray(offset, offset + 640), samples = new Int16Array(chunk.length / 2);
      for (let i = 0; i < samples.length; i++) samples[i] = chunk.readInt16LE(i * 2);
      await source.captureFrame(new AudioFrame(samples, 16000, 1, samples.length));
      await new Promise(r => setTimeout(r, 20));
    }
  }
  await until(() => events.some(e => e.type === 'final'));
  assert.ok(recognizedBytes > 32000);
  const utterance = events.find(e => e.type === 'final');
  const synced = await request('POST', `/v1/voice/sessions/${id}/control`, { type: 'sync' });
  assert.equal(synced.pending[0].turnId, utterance.turnId);
  await request('POST', `/v1/voice/sessions/${id}/control`, { type: 'ack', turnId: utterance.turnId });
  assert.equal((await request('POST', `/v1/voice/sessions/${id}/control`, { type: 'sync' })).pending.length, 0);
  await request('POST', `/v1/voice/sessions/${id}/control`, { type: 'speak', speechId: 'probe-speech', text: '隔离播报', purpose: 'status' });
  await until(() => events.some(e => e.type === 'speech.done'));
  assert.ok(frames > 24000);
  assert.equal(events.find(e => e.type === 'speech.done').completed, true);
  console.log('LIVEKIT_NATIVE_AUDIO_AND_FINAL_ACK_VERIFIED');
  const before = frames;
  await request('POST', `/v1/voice/sessions/${id}/control`, { type: 'speak', speechId: 'interrupted-speech', text: '隔离打断验证', purpose: 'status' });
  await until(() => frames > before + 2400);
  for (const audio of [pcm.subarray(0, 64000), Buffer.alloc(96000)]) {
    for (let offset = 0; offset < audio.length; offset += 640) {
      const chunk = audio.subarray(offset, offset + 640), samples = new Int16Array(chunk.length / 2);
      for (let i = 0; i < samples.length; i++) samples[i] = chunk.readInt16LE(i * 2);
      await source.captureFrame(new AudioFrame(samples, 16000, 1, samples.length));
      await new Promise(r => setTimeout(r, 20));
    }
  }
  await until(() => events.some(e => e.type === 'speech.done' && e.speechId === 'interrupted-speech'));
  assert.equal(events.find(e => e.type === 'speech.done' && e.speechId === 'interrupted-speech').completed, false, JSON.stringify(events.map(({type,speechId,completed}) => ({type,speechId,completed}))));
  assert.ok(events.filter(e => e.type === 'final').length >= 2);
  console.log('LIVEKIT_NATIVE_SPEECH_INTERRUPTION_VERIFIED');
  emptyRecognition = true;
  const finalCount = events.filter(e => e.type === 'final').length, previousFrames = frames;
  await request('POST', `/v1/voice/sessions/${id}/control`, { type: 'speak', speechId: 'false-interruption', text: '误触恢复验证', purpose: 'status' });
  await until(() => frames > previousFrames + 2400);
  for (const audio of [pcm.subarray(0, 64000), Buffer.alloc(96000)]) {
    for (let offset = 0; offset < audio.length; offset += 640) {
      const chunk = audio.subarray(offset, offset + 640), samples = new Int16Array(chunk.length / 2);
      for (let i = 0; i < samples.length; i++) samples[i] = chunk.readInt16LE(i * 2);
      await source.captureFrame(new AudioFrame(samples, 16000, 1, samples.length));
      await new Promise(r => setTimeout(r, 20));
    }
  }
  await until(() => events.some(e => e.type === 'speech.done' && e.speechId === 'false-interruption'));
  assert.equal(events.find(e => e.type === 'speech.done' && e.speechId === 'false-interruption').completed, true);
  assert.equal(events.filter(e => e.type === 'final').length, finalCount);
  console.log('LIVEKIT_NATIVE_FALSE_INTERRUPTION_RESUME_VERIFIED');
  if (narrationProbe) {
    const startFrames = frames,startedAt = performance.now();
    const {run} = await request('POST',`/v1/conversations/${conversation.id}/runs`,{clientRequestId:'narration-probe',text:'请解释检查结果',inputSource:'voice_conversation',voiceSessionId:id});
    await until(() => !!emitExecution);
    emitExecution({type:'model.effective',payload:{model:'fake-effective-model'}});
    emitExecution({type:'message.delta',payload:{messageId:'source',text:'检查已经得到一个初步结果。'}});
    await until(() => frames > startFrames + 2400);
    const firstAudioMs = Math.round(performance.now()-startedAt);
    assert.equal(store.run(run.id).status,'running');
    emitExecution({type:'message.completed',payload:{messageId:'source',text:'检查已经得到一个初步结果。'}});
    finishExecution({cancelled:false});
    await until(() => events.some(e => e.type === 'narration.done' && e.runId === run.id));
    assert.equal(events.find(e => e.type === 'narration.done' && e.runId === run.id).status,'completed');
    assert.equal(narrationCalls,1);
    console.log(JSON.stringify({check:'LIVEKIT_NARRATION_BEFORE_RUN_TERMINAL_VERIFIED',firstAudioMs,realModelUsage:false,cloudSpeech:false}));
    const nextFrames = frames;
    const next = (await request('POST',`/v1/conversations/${conversation.id}/runs`,{clientRequestId:'narration-interrupt',text:'再解释一次',inputSource:'voice_conversation',voiceSessionId:id})).run;
    await until(() => store.run(next.id).status === 'running');
    emitExecution({type:'model.effective',payload:{model:'fake-effective-model'}});
    emitExecution({type:'message.completed',payload:{messageId:'source2',text:'这是第二轮的结果。'}});
    await until(() => frames > nextFrames+2400);
    emptyRecognition = false;
    for (const audio of [pcm.subarray(0,64000),Buffer.alloc(96000)]) {
      for(let offset=0;offset<audio.length;offset+=640) {
        const chunk=audio.subarray(offset,offset+640),samples=new Int16Array(chunk.length/2);
        for(let i=0;i<samples.length;i++) samples[i]=chunk.readInt16LE(i*2);
        await source.captureFrame(new AudioFrame(samples,16000,1,samples.length));
        await new Promise(resolve => setTimeout(resolve,20));
      }
    }
    await until(() => events.some(e => e.type === 'narration.done' && e.runId === next.id));
    assert.equal(store.narrations.list(conversation.id).find(n => n.runId === next.id).status,'cancelled');
    assert.equal(store.run(next.id).status,'running');
    finishExecution({cancelled:false});
    await until(() => store.run(next.id).status === 'completed');
    console.log('LIVEKIT_NARRATION_INTERRUPTION_KEEPS_EXECUTION_VERIFIED');
  }
  await request('DELETE', `/v1/voice/sessions/${id}`);
  assert.equal((await app.inject({ url: `/v1/livekit/rtc/validate?access_token=${session.token}` })).statusCode, 401);
  await phone.disconnect(); phone = undefined;
  if (process.argv.includes('--serve')) {
    const fixture = { XON_TEST_HOST: `https://${process.env.XON_TEST_PHONE_HOST ?? '10.0.2.2'}:${port}`, XON_TEST_PIN: new X509Certificate(await readFile(cert)).fingerprint256.replaceAll(':', ''), XON_TEST_DEVICE_TOKEN: device.token, XON_TEST_CONVERSATION: conversation.id };
    await writeFile('/tmp/xon-livekit-fixture.json', JSON.stringify(fixture), { mode: 0o600 });
    console.log('LIVEKIT_MOBILE_FIXTURE_READY');
    await new Promise(resolve => { process.once('SIGTERM', resolve); process.once('SIGINT', resolve); });
  }
} finally {
  await phone?.disconnect(); await app?.close(); await livekit.stop(); store.close(); await rm(root, { recursive: true, force: true }); await dispose();
}
