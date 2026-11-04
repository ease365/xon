import { createHash } from 'node:crypto';

export interface NativeSession { id: string; cwd: string; title?: string; createdAt?: string; updatedAt?: string; readError?: string }
export interface HistoryMessage { id: string; role: 'user' | 'assistant'; text: string; createdAt?: string }
export interface HistorySnapshot extends NativeSession { messages: HistoryMessage[]; version: string }
export interface HistoryReader {
  list(cwd: string, signal: AbortSignal): AsyncIterable<NativeSession>;
  read(cwd: string, sessionId: string, signal: AbortSignal): Promise<HistorySnapshot>;
}
export type HistoryJobStatus = 'queued' | 'running' | 'completed' | 'cancelled' | 'failed' | 'interrupted';
export interface HistoryJob {
  id: string; workspaceId: string; provider: string; deviceId: string; clientRequestId: string;
  status: HistoryJobStatus; found: number; processed: number; added: number; updated: number;
  skipped: number; failed: number; issues: { sessionId?: string; reason: string }[];
  createdAt: string; updatedAt: string;
}
export function historyVersion(messages: HistoryMessage[], branch = '') {
  return createHash('sha256').update(JSON.stringify([branch, messages.map(m => [m.id, m.role, m.text])])).digest('hex');
}
export function historySnapshot(session: NativeSession, messages: HistoryMessage[], branch = ''): HistorySnapshot {
  const ids = new Set<string>();
  if (messages.some(m => typeof m.id !== 'string' || !m.id || ids.has(m.id) || !ids.add(m.id) || !['user', 'assistant'].includes(m.role) || typeof m.text !== 'string')) throw new Error('history_invalid');
  return { ...session, messages, version: historyVersion(messages, branch) };
}
export function historyTime(value: unknown): string | undefined {
  if (typeof value !== 'number' && typeof value !== 'string') return;
  const date = new Date(typeof value === 'number' && value < 100000000000 ? value * 1000 : value);
  return Number.isFinite(date.valueOf()) ? date.toISOString() : undefined;
}
