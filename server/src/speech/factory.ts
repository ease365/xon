import { VolcengineSpeech, speechConfig } from './volcengine.js';
import { MimoSpeech, mimoConfig } from './mimo.js';
import type { SpeechProvider } from './provider.js';

export function createSpeech(env = process.env): SpeechProvider {
  switch (env.XON_SPEECH_PROVIDER?.trim() || 'volcengine') {
    case 'volcengine': return new VolcengineSpeech(speechConfig(env));
    case 'mimo': return new MimoSpeech(mimoConfig(env));
    default: throw new Error('speech_provider_invalid');
  }
}
