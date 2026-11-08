import { randomUUID } from 'node:crypto';
import { spawn } from 'node:child_process';
import { stt, tts, VADEventType, type VAD, type VADStream, type VADEvent, type LanguageCode, type APIConnectOptions } from '@livekit/agents';
import { AudioFrame } from '@livekit/rtc-node';
import type { SpeechProvider, Recognition } from './volcengine.js';
import { AsyncStream } from './async-stream.js';

const transcriptStallMs = 3000;

// The CLI remains the only language model. These adapters only handle audio.
export class LiveKitSTT extends stt.STT {
  label = 'xon.volcengine';
  constructor(private speech: SpeechProvider, private vad: VAD, private empty: () => void = () => {}) {
    super({ streaming: true, interimResults: true });
  }
  protected async _recognize(): Promise<stt.SpeechEvent> { throw new Error('streaming_only'); }
  stream() { return new VolcengineStream(this, this.speech, this.vad, this.empty); }
}

class VolcengineStream extends stt.SpeechStream {
  label = 'xon.volcengine';
  constructor(parent: stt.STT, private speech: SpeechProvider, private vad: VAD, private empty: () => void) {
    super(parent, 16000, { maxRetry: 0, retryIntervalMs: 0, timeoutMs: 15000 });
  }
  protected async run() {
    const detector = this.vad.stream();
    let recognition: Recognition | undefined, pending: Buffer[] = [], pendingBytes = 0;
    let ready = false, finishing = false, bytes = 0, failed = false;
    let final: Promise<void> = Promise.resolve(), resolveFinal: (() => void) | undefined;
    let timer: NodeJS.Timeout | undefined, progressTimer: NodeJS.Timeout | undefined;
    let lastWords = '', activeTurn: object | undefined;
    const fail = () => { failed = true; this.abortController.abort(); if (!this.input.closed) this.input.close(); };
    const emit = (type: stt.SpeechEventType, text = '') => this.queue.put({ type,
      alternatives: [{ text, language: 'zh' as LanguageCode, confidence: 1, startTime: 0, endTime: 0 }] });
    const cleanup = () => {
      clearTimeout(timer);
      clearTimeout(progressTimer);
      activeTurn = undefined;
      recognition?.close();
      recognition = undefined;
      pending = [];
      resolveFinal?.();
    };
    const finish = (resetVad = false) => {
      if (!recognition || finishing) return;
      finishing = true;
      clearTimeout(timer);
      clearTimeout(progressTimer);
      timer = setTimeout(fail, 12000);
      try {
        // A noisy room may never produce VAD END_OF_SPEECH. Re-arm for the next turn.
        if (resetVad) detector.flush();
        if (ready) recognition.finish();
      } catch { fail(); }
    };
    const write = (frame: AudioFrame) => {
      if (!recognition || finishing) return;
      const chunk = Buffer.from(frame.data.buffer, frame.data.byteOffset, frame.data.byteLength);
      bytes += chunk.length;
      if (bytes > 60 * 32000) { finish(); return; }
      if (ready) recognition.write(chunk);
      else {
        pendingBytes += chunk.length;
        if (pendingBytes > 128000) throw new Error('speech_backpressure');
        pending.push(Buffer.from(chunk));
      }
    };
    const abort = () => { cleanup(); detector.close(); };
    this.abortController.signal.addEventListener('abort', abort, { once: true });
    const consume = async () => {
      for await (const event of detector) {
        if (this.abortController.signal.aborted) break;
        if (event.type === VADEventType.START_OF_SPEECH) {
          await final;
          if (this.closed || this.abortController.signal.aborted) break;
          ready = false; finishing = false; bytes = 0; pendingBytes = 0; pending = [];
          lastWords = '';
          const turn = activeTurn = {};
          final = new Promise<void>(resolve => { resolveFinal = resolve; });
          emit(stt.SpeechEventType.START_OF_SPEECH);
          recognition = this.speech.recognize((text, done) => {
            if (activeTurn !== turn || this.closed || this.abortController.signal.aborted) return;
            if (text.trim()) emit(done ? stt.SpeechEventType.FINAL_TRANSCRIPT : stt.SpeechEventType.INTERIM_TRANSCRIPT, text);
            if (done) { if (!text.trim()) this.empty(); emit(stt.SpeechEventType.END_OF_SPEECH, text); cleanup(); }
            else if (!finishing) {
              const words = text.normalize('NFKC').replace(/[^\p{L}\p{N}\p{M}]/gu, '');
              if (words && words !== lastWords) {
                lastWords = words;
                clearTimeout(progressTimer);
                progressTimer = setTimeout(() => finish(true), transcriptStallMs);
              }
            }
          }, () => { if (activeTurn === turn) fail(); });
          const current = recognition;
          void current.ready.then(() => {
            if (recognition !== current) return;
            ready = true;
            for (const chunk of pending) current.write(chunk);
            pending = []; pendingBytes = 0;
            if (finishing) current.finish();
          }).catch(() => { if (activeTurn === turn) fail(); });
          timer = setTimeout(finish, 60000);
          for (const frame of event.frames) write(frame);
        } else if (event.type === VADEventType.INFERENCE_DONE && recognition) {
          for (const frame of event.frames) write(frame);
        } else if (event.type === VADEventType.END_OF_SPEECH) finish();
      }
    };
    const task = consume();
    void task.catch(fail);
    try {
      for await (const frame of this.input) {
        if (this.abortController.signal.aborted) break;
        if (frame === VolcengineStream.FLUSH_SENTINEL) finish();
        else detector.pushFrame(frame);
      }
      cleanup(); detector.close();
      await task;
    } finally {
      this.abortController.signal.removeEventListener('abort', abort);
      cleanup(); detector.close();
    }
    if (failed) throw new Error('speech_provider_failed');
  }
}

// agents 1.9.4 closes a locked TransformStream rather than its writer. Keep this
// narrow compatibility shim here; never change dependencies in node_modules.
export function compatibleVAD(vad: VAD): VAD {
  const create = vad.stream.bind(vad);
  vad.stream = () => safeVadStream(create());
  return vad;
}
function safeVadStream(stream: VADStream): VADStream {
  const io = stream as unknown as {
    closed: boolean; inputClosed: boolean;
    inputWriter: WritableStreamDefaultWriter<unknown>;
    outputWriter: WritableStreamDefaultWriter<VADEvent>;
  };
  let closed = false;
  stream.endInput = () => {
    if (io.inputClosed) return;
    io.inputClosed = true;
    void io.inputWriter.close().catch(() => {});
  };
  stream.close = () => {
    if (closed) return; closed = true; io.closed = true;
    stream.endInput();
    void io.outputWriter.close().catch(() => {});
  };
  return stream;
}

export class LiveKitTTS extends tts.TTS {
  label = 'xon.volcengine';
  constructor(private speech: SpeechProvider, enableStreaming = false) { super(24000, 1, { streaming: enableStreaming && !!speech.streamSynthesize }); }
  synthesize(text: string, options?: APIConnectOptions, signal?: AbortSignal) {
    return new VolcengineAudio(text, this, this.speech, options, signal);
  }
  stream(): tts.SynthesizeStream {
    if (!this.speech.streamSynthesize) throw new Error('chunked_only');
    return new VolcengineTtsStream(this,this.speech);
  }
}

class VolcengineTtsStream extends tts.SynthesizeStream {
  label = 'xon.volcengine.streaming';
  constructor(parent: tts.TTS, private speech: SpeechProvider) { super(parent,{maxRetry:0,retryIntervalMs:0,timeoutMs:30000}); }
  protected async run() {
    let channel = new AsyncStream<string>(), started = false, task: Promise<void> | undefined;
    const abort = () => channel.close(new Error('speech_cancelled'));
    this.abortController.signal.addEventListener('abort',abort,{once:true});
    const launch = () => {
      if (started) return;
      started = true; this.markStarted();
      const current = channel;
      task = (async () => {
        const id = randomUUID(); let pending = Buffer.alloc(0), previous: AudioFrame | undefined;
        const emit = (final: boolean) => { if (previous) this.queue.put({requestId:id,segmentId:id,frame:previous,final}); };
        for await (const bytes of this.speech.streamSynthesize!(current,this.abortController.signal)) {
          pending = Buffer.concat([pending,bytes]);
          while (pending.length >= 960) {
            emit(false);
            const samples = new Int16Array(480);
            for (let i=0;i<480;i++) samples[i] = pending.readInt16LE(i*2);
            previous = new AudioFrame(samples,24000,1,480); pending = pending.subarray(960);
          }
        }
        if (pending.length % 2) throw new Error('speech_invalid_pcm');
        if (pending.length) {
          emit(false); const samples = new Int16Array(pending.length/2);
          for (let i=0;i<samples.length;i++) samples[i] = pending.readInt16LE(i*2);
          previous = new AudioFrame(samples,24000,1,samples.length);
        }
        emit(true); this.queue.put(tts.SynthesizeStream.END_OF_STREAM);
      })();
      void task.catch(() => { channel.close(new Error('speech_provider_failed')); if (!this.input.closed) this.input.close(); });
    };
    try {
      for await (const text of this.input) {
        if (this.abortController.signal.aborted) break;
        if (text === VolcengineTtsStream.FLUSH_SENTINEL) {
          channel.close(); if (task) await task;
          channel = new AsyncStream<string>(); started = false; task = undefined;
        } else if (text) { launch(); channel.push(text); }
      }
      channel.close(); if (task) await task;
    } finally { channel.close(); this.abortController.signal.removeEventListener('abort',abort); }
  }
}

class VolcengineAudio extends tts.ChunkedStream {
  label = 'xon.volcengine';
  constructor(private text: string, parent: tts.TTS, private speech: SpeechProvider, options?: APIConnectOptions, signal?: AbortSignal) {
    super(text, parent, options, signal);
  }
  protected async run() {
    const signal = this.abortController.signal;
    const id = randomUUID();
    // Match mobile speechChunks: 180 Unicode characters, or punctuation after 60.
    const parts: string[] = []; let part: string[] = [];
    for (const character of this.text) {
      part.push(character);
      if (part.length >= 180 || (part.length >= 60 && '。！？!?；;\n'.includes(character))) { parts.push(part.join('')); part = []; }
    }
    if (part.length) parts.push(part.join(''));
    for (const [index, text] of parts.entries()) {
      signal.throwIfAborted();
      const mp3 = await this.speech.synthesize(text, signal);
      const pcm = await decodeAudio(mp3, signal);
      for (let offset = 0; offset < pcm.length; offset += 960) {
        signal.throwIfAborted();
        const chunk = pcm.subarray(offset, Math.min(offset + 960, pcm.length));
        const samples = new Int16Array(chunk.length / 2);
        for (let i = 0; i < samples.length; i++) samples[i] = chunk.readInt16LE(i * 2);
        this.queue.put({ requestId: id, segmentId: id, frame: new AudioFrame(samples, 24000, 1, samples.length), final: index === parts.length - 1 && offset + 960 >= pcm.length });
      }
    }
  }
}

// MP3 decoding uses pipes only: no raw audio or provider responses on disk/logs.
export function decodeAudio(mp3: Buffer, signal: AbortSignal): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const child = spawn('ffmpeg', ['-loglevel', 'quiet', '-i', 'pipe:0', '-f', 's16le', '-ar', '24000', '-ac', '1', 'pipe:1'], { stdio: ['pipe', 'pipe', 'ignore'], signal });
    const chunks: Buffer[] = []; let size = 0;
    const timer = setTimeout(() => child.kill(), 45000);
    child.stdout.on('data', (chunk: Buffer) => { size += chunk.length; if (size > 12_000_000) child.kill(); else chunks.push(chunk); });
    child.stdin.on('error', () => {});
    child.once('error', () => { clearTimeout(timer); reject(new Error('speech_decode_failed')); });
    child.once('close', code => { clearTimeout(timer); code === 0 && size > 0 && size <= 12_000_000 && size % 2 === 0 ? resolve(Buffer.concat(chunks)) : reject(new Error('speech_decode_failed')); });
    child.stdin.end(mp3);
  });
}
