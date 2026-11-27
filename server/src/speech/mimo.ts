import { DomainError } from '../domain/types.js';
import { pcmBytesPerSecond, recordingSeconds, speechFailure, type Recognition, type SpeechProvider } from './provider.js';

export interface MimoConfig { apiKey: string; voice: string }
export function mimoConfig(env = process.env): MimoConfig {
  return { apiKey: env.MIMO_API_KEY?.trim() ?? '', voice: env.MIMO_TTS_VOICE?.trim() || 'mimo_default' };
}
const endpoint = 'https://api.xiaomimimo.com/v1/chat/completions';
const maxAudio = 4_000_000;

// MiMo accepts complete WAV/MP3 input, not a live PCM upload. Keep audio in
// memory until manual finish or LiveKit VAD ends the utterance.
function wav(pcm: Buffer): Buffer {
  const header = Buffer.alloc(44);
  header.write('RIFF'); header.writeUInt32LE(36 + pcm.length, 4); header.write('WAVEfmt ', 8);
  header.writeUInt32LE(16, 16); header.writeUInt16LE(1, 20); header.writeUInt16LE(1, 22);
  header.writeUInt32LE(16000, 24); header.writeUInt32LE(pcmBytesPerSecond, 28);
  header.writeUInt16LE(2, 32); header.writeUInt16LE(16, 34);
  header.write('data', 36); header.writeUInt32LE(pcm.length, 40);
  return Buffer.concat([header, pcm]);
}

function audioBytes(value: unknown): Buffer {
  if (typeof value !== 'string' || !value.length || value.length % 4 || !/^[A-Za-z0-9+/]*={0,2}$/.test(value)) throw speechFailure();
  const bytes = Buffer.from(value, 'base64');
  if (bytes.toString('base64') !== value) throw speechFailure();
  return bytes;
}

async function json(response: Response, limit: number): Promise<any> {
  const reader = response.body!.getReader();
  let size = 0;
  const chunks: Uint8Array[] = [];
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > limit) throw speechFailure();
      chunks.push(value);
    }
    return JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } finally { await reader.cancel().catch(() => {}); reader.releaseLock(); }
}

// Bounded SSE records, including split UTF-8 and multiline data fields.
async function* events(response: Response): AsyncIterable<string> {
  const reader = response.body!.getReader(), decoder = new TextDecoder('utf-8', { fatal: true });
  let pending = '', data: string[] = [], eventSize = 0, total = 0;
  const line = (value: string): string | undefined => {
    if (!value) {
      const event = data.length ? data.join('\n') : undefined;
      data = []; eventSize = 0; return event;
    }
    if (value.startsWith('data:')) {
      const part = value.slice(5).replace(/^ /, '');
      eventSize += part.length;
      if (eventSize > 1_000_000) throw speechFailure();
      data.push(part);
    }
  };
  try {
    for (;;) {
      const { value, done } = await reader.read();
      total += value?.length ?? 0;
      if (total > 8_000_000) throw speechFailure();
      pending += decoder.decode(value, { stream: !done });
      let end: number;
      while ((end = pending.indexOf('\n')) !== -1) {
        const event = line(pending.slice(0, end).replace(/\r$/, ''));
        pending = pending.slice(end + 1);
        if (event !== undefined) yield event;
      }
      if (pending.length > 1_000_000) throw speechFailure();
      if (done) {
        if (pending) line(pending.replace(/\r$/, ''));
        const event = line('');
        if (event !== undefined) yield event;
        break;
      }
    }
  } finally { await reader.cancel().catch(() => {}); reader.releaseLock(); }
}

export class MimoSpeech implements SpeechProvider {
  readonly id = 'mimo';
  get configured() { return !!this.config.apiKey; }
  constructor(private config: MimoConfig, private dependencies: { fetch?: typeof fetch } = {}) {}
  private async request(body: unknown, signal: AbortSignal): Promise<Response> {
    if (!this.configured) throw new DomainError('speech_not_configured', 503);
    const response = await (this.dependencies.fetch ?? fetch)(endpoint, {
      method: 'POST', redirect: 'error', signal,
      headers: { 'api-key': this.config.apiKey, 'content-type': 'application/json' },
      body: JSON.stringify(body),
    });
    if (!response.ok || !response.body) { await response.body?.cancel(); throw speechFailure(); }
    return response;
  }
  recognize(onText: (text: string, final: boolean) => void, onError: (error: DomainError) => void): Recognition {
    if (!this.configured) throw new DomainError('speech_not_configured', 503);
    const controller = new AbortController();
    let chunks: Buffer[] = [], size = 0, closed = false, ended = false;
    const clear = () => { chunks = []; size = 0; };
    const finish = async () => {
      const timeout = setTimeout(() => controller.abort(), 11000);
      try {
        const data = wav(Buffer.concat(chunks)).toString('base64'); clear();
        const response = await this.request({ model: 'mimo-v2.5-asr', stream: false,
          messages: [{ role: 'user', content: [{ type: 'input_audio', input_audio: { data, format: 'wav' } }] }],
          asr_options: { language: 'auto' },
        }, controller.signal);
        const result = await json(response, 256000), choice = result.choices?.[0];
        if (result.error || choice?.finish_reason !== 'stop' || typeof choice.message?.content !== 'string' || choice.message.content.length > 32000) throw speechFailure();
        if (!closed) onText(choice.message.content, true);
      } catch { if (!closed) { closed = true; onError(speechFailure()); } }
      finally { clearTimeout(timeout); clear(); }
    };
    return {
      ready: Promise.resolve(),
      write: pcm => {
        if (closed || ended || !pcm.length || pcm.length % 2 || size + pcm.length > recordingSeconds * pcmBytesPerSecond) throw speechFailure();
        size += pcm.length; chunks.push(Buffer.from(pcm));
      },
      finish: () => {
        if (closed || ended || !size) throw speechFailure();
        ended = true; void finish();
      },
      close: () => { closed = true; clear(); controller.abort(); },
    };
  }
  async synthesize(text: string, signal: AbortSignal): Promise<Buffer> {
    try {
      const response = await this.request({ model: 'mimo-v2.5-tts', stream: false,
        messages: [{ role: 'assistant', content: text }], audio: { format: 'mp3', voice: this.config.voice },
      }, AbortSignal.any([signal, AbortSignal.timeout(45000)]));
      const result = await json(response, 6_000_000), choice = result.choices?.[0];
      if (result.error || choice?.finish_reason !== 'stop') throw speechFailure();
      const audio = audioBytes(choice.message?.audio?.data);
      if (audio.length > maxAudio) throw speechFailure();
      signal.throwIfAborted();
      return audio;
    } catch { throw speechFailure(); }
  }
  async *streamSynthesize(text: AsyncIterable<string>, signal: AbortSignal): AsyncIterable<Buffer> {
    // MiMo streams output for a complete text request. Segment incremental
    // narration at sentence boundaries instead of treating SSE as duplex input.
    let pending: string[] = [];
    try {
      for await (const delta of text) {
        signal.throwIfAborted();
        for (const char of delta) {
          pending.push(char);
          if (pending.length >= 180 || (pending.length >= 20 && '。！？!?；;\n'.includes(char))) {
            yield* this.streamSentence(pending.join(''), signal); pending = [];
          }
        }
      }
      if (pending.join('').trim()) yield* this.streamSentence(pending.join(''), signal);
    } catch { throw speechFailure(); }
  }
  private async *streamSentence(text: string, signal: AbortSignal): AsyncIterable<Buffer> {
    const requestSignal = AbortSignal.any([signal, AbortSignal.timeout(45000)]);
    const response = await this.request({ model: 'mimo-v2.5-tts', stream: true,
      messages: [{ role: 'assistant', content: text }], audio: { format: 'pcm16', voice: this.config.voice },
    }, requestSignal);
    let stopped = false, size = 0;
    for await (const event of events(response)) {
      requestSignal.throwIfAborted();
      if (event === '[DONE]') break;
      const result = JSON.parse(event), choice = result.choices?.[0];
      if (result.error || (choice?.finish_reason && choice.finish_reason !== 'stop')) throw speechFailure();
      if (!choice) { if (Array.isArray(result.choices) && result.choices.length === 0) continue; throw speechFailure(); }
      const data = choice.delta?.audio?.data;
      if (data !== undefined && data !== null && data !== '') {
        if (stopped) throw speechFailure();
        const bytes = audioBytes(data);
        size += bytes.length;
        if (size > maxAudio) throw speechFailure();
        yield bytes;
      }
      if (choice.finish_reason === 'stop') stopped = true;
    }
    if (!stopped || !size || size % 2) throw speechFailure();
  }
}
