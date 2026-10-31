import { DomainError } from '../domain/types.js';
import type { LiveKitVoice } from './livekit.js';

export interface LiveKitConfig { url: string; apiKey: string; apiSecret: string }
export type LiveKitService = Pick<LiveKitVoice, 'config' | 'configured' | 'available' | 'create' | 'admit' | 'control' | 'close' | 'shutdown'>;
export function liveKitConfig(env = process.env): LiveKitConfig | undefined {
  if (!env.XON_LIVEKIT_URL || !env.XON_LIVEKIT_API_KEY || !env.XON_LIVEKIT_API_SECRET) return;
  const url = new URL(env.XON_LIVEKIT_URL);
  if (!['ws:', 'http:'].includes(url.protocol) || url.hostname !== '127.0.0.1' || url.username || url.password || url.pathname !== '/') throw new Error('invalid_livekit_config');
  return { url: url.origin, apiKey: env.XON_LIVEKIT_API_KEY, apiSecret: env.XON_LIVEKIT_API_SECRET };
}
// Native RTC/ONNX libraries are loaded only on Servers configured for LiveKit.
export const disabledLiveKit: LiveKitService = {
  config: undefined, configured: false, available: async () => false,
  create: async () => { throw new DomainError('livekit_unavailable', 503); },
  admit: async () => false,
  control: async () => { throw new DomainError('voice_session_not_found', 404); },
  close: async () => {}, shutdown: async () => {},
};
