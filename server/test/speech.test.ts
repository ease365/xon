import test from 'node:test';
import assert from 'node:assert/strict';
import { gzipSync, gunzipSync } from 'node:zlib';
import WebSocket, { WebSocketServer } from 'ws';
import { once } from 'node:events';
import { Store } from '../src/storage/store.js';
import { Coordinator } from '../src/domain/coordinator.js';
import { buildServer } from '../src/api/server.js';
import { FakeAdapter, until } from './helpers.js';
import { VolcengineSpeech, parseAsrPacket, collectTts, speechConfig, type SpeechProvider, type Recognition } from '../src/speech/volcengine.js';
import { MimoSpeech } from '../src/speech/mimo.js';

function serverPacket(text: string, final = false, code?: number) {
  const payload = gzipSync(Buffer.from(JSON.stringify({ result: { text }, ...(code === undefined ? {} : { code }) })));
  const prefix = Buffer.from([0x11, final ? 0x93 : 0x91, 0x11, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  prefix.writeInt32BE(final ? -3 : 1, 4);
  prefix.writeUInt32BE(payload.length, 8);
  return Buffer.concat([prefix, payload]);
}
const config = { apiKey: 'test-secret-not-for-client', asrResource: 'volc.seedasr.sauc.duration', ttsResource: 'seed-tts-2.0', speaker: 'zh_female_vv_uranus_bigtts' };

test('ASR decodes compressed partial/final frames and rejects malformed or error responses', () => {
  assert.deepEqual(parseAsrPacket(serverPacket('你好')), { text: '你好', final: false });
  assert.deepEqual(parseAsrPacket(serverPacket('你好，Claude Code。', true)), { text: '你好，Claude Code。', final: true });
  assert.throws(() => parseAsrPacket(serverPacket('ignore me', true, 45000001)));
  assert.throws(() => parseAsrPacket(serverPacket('truncated').subarray(0, 20)));
  assert.throws(() => parseAsrPacket(Buffer.from([0x11, 0xf0, 0x10, 0, 0, 0, 0, 0])));
});

test('ASR uses v3 authentication, 16k PCM configuration, gzip audio, and a final negative packet', async t => {
  const server = new WebSocketServer({ port: 0, host: '127.0.0.1' });
  await once(server, 'listening');
  const port = (server.address() as { port: number }).port;
  t.after(() => { for (const socket of server.clients) socket.terminate(); server.close(); });
  let input = Buffer.alloc(0), parameters: any, headers: any;
  server.on('connection', (socket, request) => {
    headers = request.headers;
    socket.on('message', data => {
      const packet = Buffer.from(data as Buffer);
      const payload = gunzipSync(packet.subarray(8));
      if (packet[1] === 0x10) parameters = JSON.parse(payload.toString());
      else if (packet[1] === 0x20) {
        input = Buffer.concat([input, payload]); socket.send(serverPacket('临时文字'));
      } else if (packet[1] === 0x22) {
        assert.equal(payload.length, 0); socket.send(serverPacket('完成的需求', true));
      }
    });
  });
  const provider = new VolcengineSpeech(config, { socket: (_, options) => new WebSocket(`ws://127.0.0.1:${port}`, options) });
  const results: { text: string; final: boolean }[] = [];
  const failures: Error[] = [];
  const session = provider.recognize((text, final) => results.push({ text, final }), error => failures.push(error));
  t.after(() => session.close());
  await session.ready;
  session.write(Buffer.alloc(6400, 7)); session.finish();
  await until(() => results.some(r => r.final));
  assert.equal(headers['x-api-key'], config.apiKey);
  assert.equal(headers['x-api-resource-id'], config.asrResource);
  assert.deepEqual(parameters.audio, { format: 'pcm', codec: 'raw', rate: 16000, bits: 16, channel: 1 });
  assert.equal(parameters.request.model_name, 'bigmodel');
  assert.deepEqual(input, Buffer.alloc(6400, 7));
  assert.deepEqual(results.at(-1), { text: '完成的需求', final: true });
  assert.equal(failures.length, 0);
});

function stream(text: string) {
  const bytes = Buffer.from(text);
  return new ReadableStream<Uint8Array>({ start(controller) {
    for (let i = 0; i < bytes.length; i += 7) controller.enqueue(bytes.subarray(i, i + 7));
    controller.close();
  } });
}
test('TTS handles split SSE/UTF-8 and requires an explicit success ending', async () => {
  const signal = new AbortController().signal;
  const audio = await collectTts(stream('event: 352\r\ndata: {"code":0,"message":"中文","data":"YWJj"}\r\n\r\ndata: {"code":0,"data":"ZGVm"}\n\ndata: {"code":20000000,"data":null}'), signal);
  assert.equal(audio.toString(), 'abcdef');
  await assert.rejects(collectTts(stream('data: {"code":0,"data":"YWJj"}\n\n'), signal));
  await assert.rejects(collectTts(stream('data: {"code":45000000,"message":"private provider error"}\n\n'), signal), { message: 'speech_provider_failed' });
  let request: any;
  const provider = new VolcengineSpeech(config, { fetch: (async (url, options) => {
    request = { url, options };
    return new Response(stream('data: {"code":0,"data":"YWJj"}\n\ndata: {"code":20000000}\n\n'));
  }) as typeof fetch });
  assert.equal((await provider.synthesize('你好', signal)).toString(), 'abc');
  assert.equal(request.options.headers['X-Api-Key'], config.apiKey);
  assert.equal(JSON.parse(request.options.body).req_params.speaker, config.speaker);
  assert.equal(request.options.redirect, 'error');
});

class FakeSpeech implements SpeechProvider {
  configured = true;
  ready: { promise: Promise<void>; resolve: () => void };
  constructor() {
    let resolve!: () => void;
    const promise = new Promise<void>(done => { resolve = done; });
    this.ready = { promise, resolve };
  }
  text!: (text: string, final: boolean) => void;
  writes: Buffer[] = [];
  finished = false; closed = false;
  recognize(text: (text: string, final: boolean) => void): Recognition {
    this.text = text;
    return { ready: this.ready.promise, write: bytes => this.writes.push(bytes), finish: () => { this.finished = true; }, close: () => { this.closed = true; } };
  }
  async synthesize(text: string) { return Buffer.from(text); }
}
async function fixture(t: any, provider: SpeechProvider) {
  const store = new Store(':memory:');
  const coordinator = new Coordinator(store, [], new FakeAdapter());
  const app = await buildServer(coordinator, undefined, provider);
  t.after(async () => { for (const socket of app.websocketServer.clients) socket.terminate(); await app.close(); store.close(); });
  const paired = store.pair(store.newPairing().secret, 'Test');
  return { app, store, paired, headers: { authorization: `Bearer ${paired.token}` } };
}

test('MiMo host metadata and paired speech endpoints reuse the phone protocol without exposing credentials', async t => {
  const calls: any[] = [];
  const provider = new MimoSpeech({ apiKey: 'fixture-private-mimo', voice: 'mimo_default' }, { fetch: (async (_, options) => {
    const body = JSON.parse(options!.body as string); calls.push(body);
    return Response.json({ choices: [{ finish_reason: 'stop', message: body.model.endsWith('-asr')
      ? { content: '完成的语音需求' } : { audio: { data: 'YWJj' } } }] });
  }) as typeof fetch });
  const { app, headers, store } = await fixture(t, provider);
  const host = await app.inject({ url: '/v1/host', headers });
  assert.equal(host.json().speech.provider, 'mimo'); assert.equal(host.json().speech.configured, true);
  assert.equal(host.body.includes('fixture-private'), false);
  const events: any[] = [];
  const socket = await app.injectWS('/v1/speech/recognize', { headers }, {
    onInit: ws => ws.on('message', data => events.push(JSON.parse(data.toString()))),
  });
  t.after(() => socket.terminate());
  await until(() => events.some(e => e.type === 'ready'));
  socket.send(Buffer.alloc(6400));
  await new Promise(resolve => setImmediate(resolve)); assert.equal(calls.length, 0);
  socket.send(JSON.stringify({ type: 'finish' }));
  await until(() => events.some(e => e.type === 'final'));
  assert.deepEqual(events.at(-1), { type: 'final', text: '完成的语音需求' });
  assert.equal(store.conversations().length, 0);
  const audio = await app.inject({ method: 'POST', url: '/v1/speech/synthesize', headers, payload: { text: '测试播报' } });
  assert.deepEqual(audio.json(), { audio: 'YWJj', mimeType: 'audio/mpeg' });
});

test('speech endpoints require pairing, advertise configuration without credentials, and reject invalid text', async t => {
  const provider = new FakeSpeech();
  const { app, headers } = await fixture(t, provider);
  assert.equal((await app.inject({ method: 'POST', url: '/v1/speech/synthesize', payload: { text: '你好' } })).statusCode, 401);
  const host = await app.inject({ url: '/v1/host', headers });
  assert.equal(host.json().speech.configured, true);
  assert.equal(host.body.includes('apiKey'), false);
  for (const text of ['', ' ', 'a'.repeat(1201)]) {
    assert.equal((await app.inject({ method: 'POST', url: '/v1/speech/synthesize', headers, payload: { text } })).statusCode, 400);
  }
  const audio = await app.inject({ method: 'POST', url: '/v1/speech/synthesize', headers, payload: { text: '你好' } });
  assert.equal(Buffer.from(audio.json().audio, 'base64').toString(), '你好');
  provider.configured = false;
  assert.equal((await app.inject({ method: 'POST', url: '/v1/speech/synthesize', headers, payload: { text: '你好' } })).json().error, 'speech_not_configured');
  assert.equal(speechConfig({} as NodeJS.ProcessEnv).apiKey, '');
});

test('speech WebSocket reblocks PCM, completes once, enforces concurrency, and frees the slot', async t => {
  const provider = new FakeSpeech();
  const { app, headers } = await fixture(t, provider);
  const socket = await app.injectWS('/v1/speech/recognize', { headers });
  t.after(() => socket.terminate());
  const events: any[] = [];
  socket.on('message', data => events.push(JSON.parse(data.toString())));
  provider.ready.resolve();
  await until(() => events.some(e => e.type === 'ready'));
  const busy = await app.inject({ method: 'POST', url: '/v1/speech/synthesize', headers, payload: { text: '你好' } });
  assert.equal(busy.json().error, 'speech_busy');
  socket.send(Buffer.alloc(3200)); socket.send(Buffer.alloc(4000)); socket.send(JSON.stringify({ type: 'finish' }));
  await until(() => provider.finished);
  assert.deepEqual(provider.writes.map(b => b.length), [6400, 800]);
  provider.text('最终文字', true);
  await until(() => events.some(e => e.type === 'final'));
  assert.equal(provider.closed, true);
  assert.equal((await app.inject({ method: 'POST', url: '/v1/speech/synthesize', headers, payload: { text: '可再次播报' } })).statusCode, 200);
});

test('speech rejects odd PCM, closes on revocation, and does not turn partial audio into a coding run', async t => {
  const provider = new FakeSpeech();
  const { app, headers, store, paired } = await fixture(t, provider);
  const socket = await app.injectWS('/v1/speech/recognize', { headers });
  t.after(() => socket.terminate());
  const events: any[] = [];
  socket.on('message', data => events.push(JSON.parse(data.toString())));
  provider.ready.resolve();
  await until(() => events.some(e => e.type === 'ready'));
  socket.send(Buffer.alloc(3));
  await until(() => events.some(e => e.error === 'speech_audio_limit'));
  assert.equal(store.conversations().length, 0);
  const next = await app.injectWS('/v1/speech/recognize', { headers });
  t.after(() => next.terminate());
  const rejected: any[] = [];
  next.on('message', data => rejected.push(JSON.parse(data.toString())));
  store.revokeDevice(paired.deviceId);
  next.send(Buffer.alloc(6400));
  await until(() => rejected.some(e => e.error === 'unauthorized'));
});
