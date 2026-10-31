import { randomUUID } from 'node:crypto';
import WebSocket from 'ws';
import { gunzipSync } from 'node:zlib';
import { AsyncStream } from './async-stream.js';
import type { SpeechConfig } from './volcengine.js';

const failed = () => new Error('speech_provider_failed');
const uint = (value: number) => { const bytes = Buffer.alloc(4); bytes.writeUInt32BE(value); return bytes; };
export function ttsPacket(event: number, payload: unknown = {}, sessionId?: string) {
  const json = Buffer.from(JSON.stringify(payload));
  return Buffer.concat([Buffer.from([0x11,0x14,0x10,0]),uint(event),
    ...(sessionId ? [uint(Buffer.byteLength(sessionId)),Buffer.from(sessionId)] : []),uint(json.length),json]);
}
export function parseTtsPacket(packet: Buffer) {
  if (packet.length < 12 || packet[0]! >> 4 !== 1 || (packet[1]! & 4) !== 4 || ![9,11].includes(packet[1]! >> 4)) throw failed();
  let offset = (packet[0]! & 15) * 4;
  if (offset < 4 || offset + 4 > packet.length) throw failed();
  const event = packet.readUInt32BE(offset); offset += 4;
  const read = () => {
    if (offset + 4 > packet.length) throw failed();
    const size = packet.readUInt32BE(offset); offset += 4;
    if (size > 256000 || offset + size > packet.length) throw failed();
    const value = packet.subarray(offset,offset+size); offset += size; return value;
  };
  const id = read().toString('utf8');
  let payload = read();
  if (offset !== packet.length) throw failed();
  const compression = packet[2]! & 15;
  if (compression === 1) payload = gunzipSync(payload,{maxOutputLength:256000});
  else if (compression !== 0) throw failed();
  const audio = packet[1]! >> 4 === 11;
  if (audio && (packet[2]! >> 4 !== 0 || event !== 352)) throw failed();
  if (!audio && packet[2]! >> 4 !== 1) throw failed();
  return {event,id,audio,payload};
}

export async function* streamVolcengine(config: SpeechConfig, text: AsyncIterable<string>, signal: AbortSignal,
  createSocket: (url: string, options: WebSocket.ClientOptions) => WebSocket = (url,options) => new WebSocket(url,options)): AsyncGenerator<Buffer> {
  signal.throwIfAborted();
  if (!config.apiKey) throw failed();
  const sessionId = randomUUID(), output = new AsyncStream<Buffer>(256);
  const socket = createSocket('wss://openspeech.bytedance.com/api/v3/tts/bidirection',{
    headers:{'X-Api-Key':config.apiKey,'X-Api-Resource-Id':config.ttsResource,'X-Api-Connect-Id':randomUUID()},
    handshakeTimeout:10000,maxPayload:256000,followRedirects:false,
  });
  let done = false, closed = false, size = 0, characters = 0, timer: NodeJS.Timeout;
  let resolveReady!: () => void, rejectReady!: (error: Error) => void;
  const ready = new Promise<void>((resolve,reject) => { resolveReady = resolve; rejectReady = reject; });
  void ready.catch(() => {});
  const fail = () => { if (done || closed) return; rejectReady(failed()); output.close(failed()); socket.terminate(); };
  const arm = () => { clearTimeout(timer); timer = setTimeout(fail,30000); };
  const send = (event: number, payload: unknown = {}, id?: string) => {
    if (socket.readyState !== WebSocket.OPEN || socket.bufferedAmount > 128000) throw failed();
    socket.send(ttsPacket(event,payload,id),error => { if (error) fail(); }); arm();
  };
  const abort = () => { rejectReady(failed()); output.close(failed()); socket.terminate(); };
  signal.addEventListener('abort',abort,{once:true});
  socket.once('open',() => { try { send(1); } catch { fail(); } });
  socket.on('message',(data,binary) => {
    if (closed || done) return;
    try {
      if (!binary) throw failed();
      const packet = parseTtsPacket(Buffer.from(data as Buffer)); arm();
      if (packet.event >= 100 && packet.id !== sessionId) throw failed();
      if (packet.event === 50) send(100,{user:{uid:'xon'},event:100,namespace:'BidirectionalTTS',
        req_params:{speaker:config.speaker,audio_params:{format:'pcm',sample_rate:24000}}},sessionId);
      else if (packet.event === 150) resolveReady();
      else if (packet.audio) { size += packet.payload.length; if (size > 24_000_000) throw failed(); output.push(Buffer.from(packet.payload)); }
      else if (packet.event === 152) {
        const value = JSON.parse(packet.payload.toString());
        if (value.status_code !== undefined && value.status_code !== 20000000 || !size) throw failed();
        done = true; output.close();
      } else if ([51,151,153].includes(packet.event)) throw failed();
    } catch { fail(); }
  });
  socket.on('error',fail); socket.on('close',() => { if (!done && !closed) fail(); }); arm();
  const sender = (async () => {
    await ready;
    for await (const delta of text) {
      signal.throwIfAborted(); characters += delta.length;
      if (characters > 16000) throw failed();
      if (delta) send(200,{user:{uid:'xon'},event:200,namespace:'BidirectionalTTS',req_params:{text:delta}},sessionId);
    }
    signal.throwIfAborted(); send(102,{},sessionId);
  })();
  void sender.catch(fail);
  try {
    for await (const pcm of output) { signal.throwIfAborted(); yield pcm; }
    await sender;
    if (!done) throw failed();
  } finally {
    closed = true; clearTimeout(timer!); signal.removeEventListener('abort',abort); rejectReady(failed());
    if (socket.readyState === WebSocket.OPEN) { if (done) socket.send(ttsPacket(2)); socket.close(); }
    else socket.terminate();
    output.close();
  }
}
