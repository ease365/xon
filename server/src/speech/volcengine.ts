import { randomUUID } from 'node:crypto';
import { gzipSync, gunzipSync } from 'node:zlib';
import WebSocket from 'ws';
import { DomainError } from '../domain/types.js';
import { streamVolcengine } from './volcengine-stream.js';

export const recordingSeconds = 60;
export const pcmBytesPerSecond = 32000; // signed 16-bit LE, 16 kHz, mono
export interface Recognition {
  ready: Promise<void>;
  write(pcm: Buffer): void;
  finish(): void;
  close(): void;
}
export interface SpeechProvider {
  configured: boolean;
  recognize(onText: (text: string, final: boolean) => void, onError: (error: DomainError) => void): Recognition;
  synthesize(text: string, signal: AbortSignal): Promise<Buffer>;
  streamSynthesize?(text: AsyncIterable<string>, signal: AbortSignal): AsyncIterable<Buffer>;
}
export interface SpeechConfig { apiKey: string; asrResource: string; ttsResource: string; speaker: string }
export function speechConfig(env = process.env): SpeechConfig {
  return {
    apiKey: env.VOLCENGINE_SPEECH_API_KEY?.trim() ?? '',
    asrResource: env.VOLCENGINE_ASR_RESOURCE_ID?.trim() || 'volc.seedasr.sauc.duration',
    ttsResource: env.VOLCENGINE_TTS_RESOURCE_ID?.trim() || 'seed-tts-2.0',
    speaker: env.VOLCENGINE_TTS_SPEAKER?.trim() || 'zh_female_vv_uranus_bigtts',
  };
}
export const speechFailure = () => new DomainError('speech_provider_failed', 502);

// Volcengine v3 ASR binary protocol. All integer fields are big endian.
export function asrPacket(payload: Buffer, audio = false, final = false): Buffer {
  const compressed = gzipSync(payload);
  const header = Buffer.from([0x11, audio ? (final ? 0x22 : 0x20) : 0x10, audio ? 0x01 : 0x11, 0]);
  const length = Buffer.alloc(4);
  length.writeUInt32BE(compressed.length);
  return Buffer.concat([header, length, compressed]);
}
export function parseAsrPacket(packet: Buffer): { text?: string; final: boolean } {
  if (packet.length < 8 || packet[0]! >> 4 !== 1) throw speechFailure();
  const type = packet[1]! >> 4, flags = packet[1]! & 15;
  const serialization = packet[2]! >> 4, compression = packet[2]! & 15;
  let offset = (packet[0]! & 15) * 4;
  if (offset < 4 || offset + 4 > packet.length || type === 15 || type !== 9) throw speechFailure();
  let sequence = 0;
  if (flags & 1) {
    sequence = packet.readInt32BE(offset); offset += 4;
  }
  if (offset + 4 > packet.length || serialization !== 1 || ![0, 1].includes(compression)) throw speechFailure();
  const size = packet.readUInt32BE(offset); offset += 4;
  if (size !== packet.length - offset) throw speechFailure();
  const payload = compression ? gunzipSync(packet.subarray(offset), { maxOutputLength: 128000 }) : packet.subarray(offset);
  const value = JSON.parse(payload.toString('utf8'));
  if (value.code !== undefined && value.code !== 0 && value.code !== 20000000) throw speechFailure();
  const result = value.result;
  const text = Array.isArray(result) ? result.map(item => item.text ?? '').join('') : result?.text;
  if (text !== undefined && (typeof text !== 'string' || text.length > 32000)) throw speechFailure();
  return { text, final: !!(flags & 2) || sequence < 0 };
}

export class VolcengineSpeech implements SpeechProvider {
  get configured() { return !!this.config.apiKey; }
  constructor(private config: SpeechConfig, private dependencies: {
    socket?: (url: string, options: WebSocket.ClientOptions) => WebSocket;
    fetch?: typeof fetch;
  } = {}) {}
  private headers(resource: string): Record<string, string> {
    if (!this.configured) throw new DomainError('speech_not_configured', 503);
    return { 'X-Api-Key': this.config.apiKey, 'X-Api-Resource-Id': resource, 'X-Api-Request-Id': randomUUID() };
  }
  streamSynthesize(text: AsyncIterable<string>, signal: AbortSignal) {
    return streamVolcengine(this.config,text,signal,this.dependencies.socket);
  }
  recognize(onText: (text: string, final: boolean) => void, onError: (error: DomainError) => void): Recognition {
    const connectionId = randomUUID();
    const socket = (this.dependencies.socket ?? ((url, options) => new WebSocket(url, options)))(
      'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel', {
        headers: { ...this.headers(this.config.asrResource), 'X-Api-Connect-Id': connectionId },
        handshakeTimeout: 10000, maxPayload: 256000, followRedirects: false,
      });
    let closed = false, ended = false, complete = false, lastText = '';
    let rejectReady: (error: Error) => void;
    const fail = () => {
      if (closed || complete) return;
      const error = speechFailure();
      rejectReady(error);
      onError(error);
      closed = true;
      socket.terminate();
    };
    const ready = new Promise<void>((resolve, reject) => {
      rejectReady = reject;
      socket.once('open', () => {
        if (closed) return;
        socket.send(asrPacket(Buffer.from(JSON.stringify({
          user: { uid: 'xon' },
          audio: { format: 'pcm', codec: 'raw', rate: 16000, bits: 16, channel: 1 },
          request: { model_name: 'bigmodel', enable_itn: true, enable_punc: true, enable_ddc: false, result_type: 'full' },
        }))), error => error ? fail() : resolve());
      });
    });
    socket.on('message', (data, binary) => {
      if (closed || complete) return;
      try {
        if (!binary) throw speechFailure();
        const parsed = parseAsrPacket(Buffer.from(data as Buffer));
        if (parsed.text !== undefined) lastText = parsed.text;
        if (parsed.final) complete = true;
        onText(lastText, parsed.final);
        if (parsed.final) socket.close();
      } catch { fail(); }
    });
    socket.on('error', fail);
    socket.on('close', () => { if (!closed && !complete) fail(); });
    return {
      ready,
      write: pcm => {
        if (closed || ended || socket.readyState !== WebSocket.OPEN || socket.bufferedAmount > 128000) throw speechFailure();
        socket.send(asrPacket(pcm, true), error => { if (error) fail(); });
      },
      finish: () => {
        if (closed || ended || socket.readyState !== WebSocket.OPEN) throw speechFailure();
        ended = true;
        socket.send(asrPacket(Buffer.alloc(0), true, true), error => { if (error) fail(); });
      },
      close: () => {
        if (closed) return;
        closed = true;
        rejectReady?.(speechFailure());
        socket.terminate();
      },
    };
  }
  async synthesize(text: string, signal: AbortSignal): Promise<Buffer> {
    const headers = { ...this.headers(this.config.ttsResource), 'content-type': 'application/json' };
    try {
      const response = await (this.dependencies.fetch ?? fetch)('https://openspeech.bytedance.com/api/v3/tts/unidirectional/sse', {
        method: 'POST', headers, redirect: 'error', signal,
        body: JSON.stringify({ user: { uid: 'xon' }, req_params: {
          text, speaker: this.config.speaker, audio_params: { format: 'mp3', sample_rate: 24000 },
        } }),
      });
      if (!response.ok || !response.body) { await response.body?.cancel(); throw speechFailure(); }
      return await collectTts(response.body, signal);
    } catch { throw speechFailure(); }
  }
}

export async function collectTts(body: ReadableStream<Uint8Array>, signal: AbortSignal): Promise<Buffer> {
  const reader = body.getReader(), decoder = new TextDecoder();
  let pending = '', size = 0, finished = false;
  const chunks: Buffer[] = [];
  const consume = (line: string) => {
    if (!line.startsWith('data:')) return;
    const value = JSON.parse(line.slice(5).trim());
    if (value.code !== 0 && value.code !== 20000000) throw speechFailure();
    if (value.data) {
      if (typeof value.data !== 'string' || !/^[A-Za-z0-9+/]*={0,2}$/.test(value.data)) throw speechFailure();
      const chunk = Buffer.from(value.data, 'base64');
      size += chunk.length;
      if (size > 4_000_000) throw speechFailure();
      chunks.push(chunk);
    }
    if (value.code === 20000000) finished = true;
  };
  try {
    while (!finished) {
      signal.throwIfAborted();
      const { value, done } = await reader.read();
      pending += decoder.decode(value, { stream: !done });
      if (pending.length > 1_000_000) throw speechFailure();
      let newline;
      while ((newline = pending.indexOf('\n')) !== -1) {
        consume(pending.slice(0, newline).trimEnd()); pending = pending.slice(newline + 1);
        if (finished) break;
      }
      if (done) { if (pending.trim()) consume(pending.trim()); break; }
    }
    if (!finished || !size) throw speechFailure();
    return Buffer.concat(chunks);
  } finally { await reader.cancel().catch(() => {}); reader.releaseLock(); }
}
