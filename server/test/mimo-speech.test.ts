import test from 'node:test';
import assert from 'node:assert/strict';
import { setImmediate } from 'node:timers/promises';
import { initializeLogger, stt, VADEventType, type VAD, type VADEvent } from '@livekit/agents';
import { AudioFrame } from '@livekit/rtc-node';
import { MimoSpeech, mimoConfig } from '../src/speech/mimo.js';
import { createSpeech } from '../src/speech/factory.js';
import { LiveKitSTT, LiveKitTTS } from '../src/speech/livekit-speech.js';
import { AsyncStream } from '../src/speech/async-stream.js';
import { until } from './helpers.js';

const config = { apiKey: 'fixture-mimo-private-key', voice: '茉莉' };
const signal = () => new AbortController().signal;
const reply = (message: object, finish_reason = 'stop') => Response.json({ choices: [{ finish_reason, message }] });
function sse(events: unknown[], done = true) {
  const bytes = Buffer.from(events.map(value => `data: ${JSON.stringify(value)}\r\n\r\n`).join('') + (done ? 'data: [DONE]\n\n' : ''));
  return new Response(new ReadableStream({ start(controller) {
    for (let i = 0; i < bytes.length; i += 7) controller.enqueue(bytes.subarray(i, i + 7));
    controller.close();
  } }));
}
const delta = (data: string) => ({ choices: [{ delta: { audio: { data } }, finish_reason: null }], model: '中文' });
const stop = { choices: [{ delta: {}, finish_reason: 'stop' }] };
async function collect(stream: AsyncIterable<Buffer>) {
  const output: Buffer[] = []; for await (const bytes of stream) output.push(bytes); return Buffer.concat(output);
}
async function* text(value = '你好，世界。') { yield value; }

test('speech factory keeps existing Volcengine config compatible and explicitly selects both MiMo services', () => {
  assert.equal(createSpeech({}).id, 'volcengine');
  assert.equal(createSpeech({ VOLCENGINE_SPEECH_API_KEY: 'fixture' }).configured, true);
  const speech = createSpeech({ XON_SPEECH_PROVIDER: 'mimo', MIMO_API_KEY: 'fixture' });
  assert.equal(speech.id, 'mimo'); assert.equal(speech.configured, true);
  assert.equal(createSpeech({ XON_SPEECH_PROVIDER: 'mimo', VOLCENGINE_SPEECH_API_KEY: 'fixture' }).configured, false);
  assert.throws(() => createSpeech({ XON_SPEECH_PROVIDER: 'unknown' }), /speech_provider_invalid/);
  assert.deepEqual(mimoConfig({}), { apiKey: '', voice: 'mimo_default' });
});

test('LiveKit VAD submits MiMo ASR at end of speech and serializes consecutive final transcripts', async () => {
  initializeLogger({ pretty: false, level: 'silent' });
  const detector = new AsyncStream<VADEvent>();
  const vad = { stream: () => Object.assign(detector, { flush() {}, pushFrame() {} }) } as unknown as VAD;
  const replies: ((response: Response) => void)[] = [];
  const speech = new MimoSpeech(config, { fetch: (async () => new Promise<Response>(resolve => { replies.push(resolve); })) as typeof fetch });
  const source = new LiveKitSTT(speech, vad), stream = source.stream();
  const transcripts: string[] = [];
  const task = (async () => { for await (const event of stream) {
    if (event.type === stt.SpeechEventType.FINAL_TRANSCRIPT) transcripts.push(event.alternatives![0]!.text);
  } })();
  const emit = (type: VADEventType) => detector.push({ type, frames: type === VADEventType.START_OF_SPEECH ? [new AudioFrame(new Int16Array(320), 16000, 1, 320)] : [],
    samplesIndex: 0, timestamp: 0, speechDuration: 0, silenceDuration: 0, probability: 0, inferenceDuration: 0,
    speaking: type === VADEventType.START_OF_SPEECH, rawAccumulatedSilence: 0, rawAccumulatedSpeech: 0 });
  try {
    emit(VADEventType.START_OF_SPEECH); await setImmediate(); assert.equal(replies.length, 0);
    emit(VADEventType.END_OF_SPEECH); await until(() => replies.length === 1);
    emit(VADEventType.START_OF_SPEECH); emit(VADEventType.END_OF_SPEECH);
    await setImmediate(); assert.equal(replies.length, 1);
    replies[0]!(reply({ content: '第一句' }));
    await until(() => replies.length === 2); assert.deepEqual(transcripts, ['第一句']);
    replies[1]!(reply({ content: '第二句' })); await until(() => transcripts.length === 2);
    assert.deepEqual(transcripts, ['第一句', '第二句']);
  } finally { stream.close(); await task; await source.close(); }
});

test('MiMo ASR uploads one in-memory 16k mono WAV only after finish and accepts only confirmed final text', async () => {
  const requests: any[] = [], results: any[] = [];
  const provider = new MimoSpeech(config, { fetch: (async (url, options) => {
    requests.push({ url, ...options }); return reply({ content: '完整的需求' });
  }) as typeof fetch });
  const session = provider.recognize((text, final) => results.push({ text, final }), assert.fail);
  await session.ready;
  const audio = Buffer.alloc(6400, 7);
  session.write(audio); audio.fill(0); session.write(Buffer.alloc(3200, 8));
  assert.equal(requests.length, 0);
  session.finish();
  await until(() => results.length === 1);
  assert.deepEqual(results, [{ text: '完整的需求', final: true }]);
  const request = requests[0], body = JSON.parse(request.body);
  assert.equal(request.url, 'https://api.xiaomimimo.com/v1/chat/completions');
  assert.equal(request.redirect, 'error'); assert.equal(request.headers['api-key'], config.apiKey);
  assert.equal(body.model, 'mimo-v2.5-asr'); assert.equal(body.stream, false);
  const input = body.messages[0].content[0].input_audio;
  assert.equal(input.format, 'wav');
  const wav = Buffer.from(input.data, 'base64');
  assert.equal(wav.toString('ascii', 0, 4), 'RIFF'); assert.equal(wav.readUInt32LE(4), wav.length - 8);
  assert.equal(wav.toString('ascii', 8, 16), 'WAVEfmt ');
  assert.equal(wav.readUInt16LE(22), 1); assert.equal(wav.readUInt32LE(24), 16000);
  assert.equal(wav.readUInt16LE(34), 16); assert.equal(wav.readUInt32LE(40), 9600);
  assert.deepEqual(wav.subarray(44), Buffer.concat([Buffer.alloc(6400, 7), Buffer.alloc(3200, 8)]));
  assert.throws(() => session.finish()); assert.throws(() => session.write(Buffer.alloc(2)));
  session.close();
});

test('MiMo ASR enforces limits, cancels pending input/upload and suppresses late results', async () => {
  let calls = 0, finish!: (response: Response) => void, uploadSignal!: AbortSignal;
  const provider = new MimoSpeech(config, { fetch: (async (_, options) => {
    calls++; uploadSignal = options!.signal as AbortSignal; return new Promise<Response>(resolve => { finish = resolve; });
  }) as typeof fetch });
  const results: string[] = [], errors: Error[] = [];
  const session = provider.recognize(text => results.push(text), error => errors.push(error));
  assert.throws(() => session.finish()); assert.throws(() => session.write(Buffer.alloc(1)));
  session.write(Buffer.alloc(60 * 32000)); assert.throws(() => session.write(Buffer.alloc(2)));
  session.close(); assert.throws(() => session.finish()); assert.equal(calls, 0);
  const uploading = provider.recognize(text => results.push(text), error => errors.push(error));
  uploading.write(Buffer.alloc(2)); uploading.finish(); uploading.close();
  assert.equal(uploadSignal.aborted, true);
  finish(reply({ content: '迟到的文字' })); await setImmediate();
  assert.deepEqual(results, []); assert.deepEqual(errors, []);
});

test('MiMo ASR never forwards provider errors or incomplete results as a final transcript', async () => {
  for (const response of [reply({ content: '未完成' }, 'length'), reply({ content: 1 }),
    Response.json({ error: { message: 'fixture-private-error' } }), new Response('fixture-private-error', { status: 429 }),
    new Response('x'.repeat(256001))]) {
    const errors: Error[] = [], results: string[] = [];
    const provider = new MimoSpeech(config, { fetch: (async () => response) as typeof fetch });
    const session = provider.recognize(text => results.push(text), error => errors.push(error));
    session.write(Buffer.alloc(2)); session.finish();
    await until(() => errors.length === 1);
    assert.equal(errors[0]!.message, 'speech_provider_failed'); assert.deepEqual(results, []);
    session.close();
  }
});

test('MiMo manual TTS requests MP3 with selected voice and validates output/end state', async () => {
  let body: any;
  const provider = new MimoSpeech(config, { fetch: (async (_, options) => {
    body = JSON.parse(options!.body as string); return reply({ audio: { data: Buffer.from('mp3-fixture').toString('base64') } });
  }) as typeof fetch });
  assert.equal((await provider.synthesize('测试播报', signal())).toString(), 'mp3-fixture');
  assert.equal(body.model, 'mimo-v2.5-tts'); assert.equal(body.stream, false);
  assert.deepEqual(body.audio, { format: 'mp3', voice: config.voice });
  assert.deepEqual(body.messages, [{ role: 'assistant', content: '测试播报' }]);
  for (const response of [reply({ audio: { data: 'YWJj' } }, 'length'), reply({ audio: { data: '??' } }), reply({ audio: { data: '' } }),
    reply({ audio: { data: Buffer.alloc(4_000_001).toString('base64') } }), new Response('fixture-private', { status: 403 })]) {
    const broken = new MimoSpeech(config, { fetch: (async () => response) as typeof fetch });
    await assert.rejects(broken.synthesize('测试', signal()), { message: 'speech_provider_failed' });
  }
});

test('MiMo SSE supports fragmented UTF-8, streams PCM before text ends and segments at bounded sentence lengths', async () => {
  const requests: any[] = [], output: Buffer[] = [];
  const provider = new MimoSpeech(config, { fetch: (async (_, options) => {
    requests.push(JSON.parse(options!.body as string)); return sse([delta('AQI='), delta('AwQ='), stop]);
  }) as typeof fetch });
  const input = new AsyncStream<string>();
  const task = (async () => { for await (const bytes of provider.streamSynthesize(input, signal())) output.push(bytes); })();
  const first = '这是一个足够长的中文句子，用来验证实时分句播报。';
  input.push(first); await until(() => output.length === 2);
  assert.equal(requests.length, 1); // Output begins while narration input is still open.
  input.push('字'.repeat(181)); input.close(); await task;
  assert.deepEqual(requests.map(r => [...r.messages[0].content].length), [[...first].length, 180, 1]);
  assert.deepEqual(requests[0].audio, { format: 'pcm16', voice: config.voice }); assert.equal(requests[0].stream, true);
  assert.deepEqual(Buffer.concat(output), Buffer.from([1, 2, 3, 4, 1, 2, 3, 4, 1, 2, 3, 4]));
});

test('MiMo streaming rejects truncated, invalid, oversized, odd PCM and failed SSE responses', async () => {
  for (const response of [sse([delta('AQI=')]), sse([stop]), sse([delta('AQ=='), stop]),
    sse([delta('invalid')]), sse([{ error: { message: 'fixture-private' } }]),
    sse([delta('AQI='), { choices: [{ finish_reason: 'length' }] }]),
    new Response('data: ' + 'x'.repeat(1_000_001)), new Response('fixture-private', { status: 500 })]) {
    const provider = new MimoSpeech(config, { fetch: (async () => response) as typeof fetch });
    await assert.rejects(collect(provider.streamSynthesize(text(), signal())), { message: 'speech_provider_failed' });
  }
});

test('MiMo streaming cancellation aborts upstream body and disposes its reader', async () => {
  const controller = new AbortController(); let upstream!: AbortSignal, cancelled = false;
  const provider = new MimoSpeech(config, { fetch: (async (_, options) => {
    upstream = options!.signal as AbortSignal;
    return new Response(new ReadableStream({ start(writer) {
      upstream.addEventListener('abort', () => writer.error(new Error('fixture-private')));
      writer.enqueue(Buffer.from(`data: ${JSON.stringify(delta('AQI='))}\n\n`));
    }, cancel() { cancelled = true; } }));
  }) as typeof fetch });
  const stream = provider.streamSynthesize(text(), controller.signal)[Symbol.asyncIterator]();
  assert.deepEqual((await stream.next()).value, Buffer.from([1, 2]));
  controller.abort(); await assert.rejects(stream.next(), { message: 'speech_provider_failed' });
  assert.equal(upstream.aborted, true);
  // Early consumer return also closes the upstream reader without buffering the rest.
  const early = new MimoSpeech(config, { fetch: (async () => new Response(new ReadableStream({ start(writer) {
    writer.enqueue(Buffer.from(`data: ${JSON.stringify(delta('AQI='))}\n\n`));
  }, cancel() { cancelled = true; } }))) as typeof fetch });
  const iterator = early.streamSynthesize(text(), signal())[Symbol.asyncIterator]();
  await iterator.next(); await iterator.return?.(); assert.equal(cancelled, true);
});

test('MiMo PCM connects to LiveKit narration as 24k mono audio frames', async () => {
  initializeLogger({ pretty: false, level: 'silent' });
  const provider = new MimoSpeech(config, { fetch: (async () => sse([delta(Buffer.alloc(962, 1).toString('base64')), stop])) as typeof fetch });
  const tts = new LiveKitTTS(provider, true), stream = tts.stream();
  const frames: any[] = [];
  const task = (async () => { for await (const event of stream) if (typeof event === 'object') frames.push(event); })();
  try {
    stream.pushText('测试实时播报。'); stream.endInput(); await task;
    assert.equal(frames.length, 2); assert.equal(frames[0].frame.sampleRate, 24000);
    assert.equal(frames[0].frame.channels, 1); assert.equal(frames[0].frame.samplesPerChannel, 480);
    assert.equal(frames[1].frame.samplesPerChannel, 1); assert.equal(frames[1].final, true);
  } finally { await stream.close(); await tts.close(); }
});
