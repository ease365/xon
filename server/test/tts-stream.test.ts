import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { AsyncStream } from '../src/speech/async-stream.js';
import { parseTtsPacket, streamVolcengine } from '../src/speech/volcengine-stream.js';

function reply(event: number, id: string, payload: Buffer, audio = false) {
  const value = Buffer.alloc(16 + Buffer.byteLength(id) + payload.length);
  value.set([0x11,audio ? 0xb4 : 0x94,audio ? 0 : 0x10,0]);
  value.writeUInt32BE(event,4); value.writeUInt32BE(Buffer.byteLength(id),8); value.write(id,12);
  value.writeUInt32BE(payload.length,12+Buffer.byteLength(id)); payload.copy(value,16+Buffer.byteLength(id));
  return value;
}
class Socket extends EventEmitter {
  readyState = 1; bufferedAmount = 0; sessionId = ''; finished = false; closed = false;
  badId = false;
  constructor() { super(); queueMicrotask(() => this.emit('open')); }
  send(value: Buffer, callback?: (error?: Error) => void) {
    const event = value.readUInt32BE(4);
    if (event === 1) queueMicrotask(() => this.emit('message',reply(50,'connection',Buffer.from('{}')),true));
    if (event === 100) {
      const size = value.readUInt32BE(8); this.sessionId = value.toString('utf8',12,12+size);
      queueMicrotask(() => this.emit('message',reply(150,this.sessionId,Buffer.from('{}')),true));
    }
    if (event === 200) queueMicrotask(() => this.emit('message',reply(352,this.badId ? 'other-session' : this.sessionId,Buffer.alloc(1920,1),true),true));
    if (event === 102) { this.finished = true; queueMicrotask(() => this.emit('message',reply(152,this.sessionId,Buffer.from('{"status_code":20000000}')),true)); }
    callback?.();
  }
  terminate() { if (!this.closed) { this.closed = true; this.readyState = 3; this.emit('close'); } }
  close() { this.terminate(); }
}
const config = {apiKey:'fake-only',asrResource:'test',ttsResource:'seed-tts-2.0',speaker:'test-speaker'};

test('bidirectional TTS yields PCM before text input ends and validates session completion',async () => {
  const text = new AsyncStream<string>(),socket = new Socket();
  const output = streamVolcengine(config,text,new AbortController().signal,() => socket as any);
  text.push('第一句。');
  const first = await output.next();
  assert.equal(first.value?.length,1920);
  assert.equal(socket.finished,false);
  text.push('第二句。'); text.close();
  let bytes = first.value!.length; for await (const chunk of output) bytes += chunk.length;
  assert.equal(bytes,3840); assert.equal(socket.finished,true); assert.equal(socket.closed,true);
});

test('wrong session, malformed packets and cancelled streams fail closed',async () => {
  assert.throws(() => parseTtsPacket(Buffer.from([0x11])),/speech_provider_failed/);
  const text = new AsyncStream<string>(),socket = new Socket(); socket.badId = true; text.push('测试。'); text.close();
  await assert.rejects(async () => { for await (const _ of streamVolcengine(config,text,new AbortController().signal,() => socket as any)) {} },/speech_provider_failed/);
  const controller = new AbortController(); controller.abort();
  await assert.rejects(streamVolcengine(config,text,controller.signal).next());
});

test('upstream close without SessionFinished cannot be mistaken for successful speech',async () => {
  const text = new AsyncStream<string>(),socket = new Socket(); text.push('测试。');
  const output = streamVolcengine(config,text,new AbortController().signal,() => socket as any);
  await output.next(); socket.terminate(); text.close();
  await assert.rejects(output.next(),/speech_provider_failed/);
});
