import { DomainError } from '../domain/types.js';

export const recordingSeconds = 60;
export const pcmBytesPerSecond = 32000; // signed 16-bit LE, 16 kHz, mono
export interface Recognition {
  ready: Promise<void>;
  write(pcm: Buffer): void;
  finish(): void;
  close(): void;
}
export interface SpeechProvider {
  readonly id?: 'volcengine' | 'mimo';
  configured: boolean;
  recognize(onText: (text: string, final: boolean) => void, onError: (error: DomainError) => void): Recognition;
  synthesize(text: string, signal: AbortSignal): Promise<Buffer>;
  // Output is signed 16-bit LE, 24 kHz, mono PCM; input may arrive incrementally.
  streamSynthesize?(text: AsyncIterable<string>, signal: AbortSignal): AsyncIterable<Buffer>;
}
export const speechFailure = () => new DomainError('speech_provider_failed', 502);
