import { limits } from './protocol.js';

export type Budget = { bytes: number; at: number };
type Source = { active: number; attempts: number; since: number; budget: Budget };
const windowMs = 60_000;

/** Keeps tracked sources bounded while allowing known sources to reconnect. */
export class UpgradeAdmission {
  private readonly sources = new Map<string, Source>();
  private nextCleanup = 0;
  constructor(private readonly capacity = 4096) {}

  admit(ip: string, now = Date.now()) {
    let source = this.sources.get(ip);
    if (!source) {
      if (now >= this.nextCleanup) {
        this.nextCleanup = now + 1000;
        for (const [address, record] of this.sources) {
          if (record.active === 0 && now - record.since >= windowMs) this.sources.delete(address);
        }
      }
      if (this.sources.size >= this.capacity) return;
      source = { active: 0, attempts: 0, since: now, budget: { bytes: 16 * 1048576, at: now } };
      this.sources.set(ip, source);
    }
    if (now - source.since >= windowMs) {
      source.since = now;
      source.attempts = 0;
    }
    source.attempts++;
    if (source.active >= limits.connectionsPerIp || source.attempts > limits.registrationsPerMinute) return;
    return source;
  }
}
