import type { Store } from '../storage/store.js';
import type { AgentEvent, ServerEvent, Run, RunStatus } from '../domain/types.js';
import type { FileChanges } from '../domain/file-changes.js';
import type { FilePatch } from '../domain/file-diffs.js';

export class RunEventWriter {
  constructor(private store: Store, readonly publish: (event: ServerEvent) => void) {}
  buffer(run: Run, deviceId: string, onError: () => void) {
    return new RunOutput(this, run, deviceId, onError);
  }
  record(run: Run, event: AgentEvent) {
    const value = this.store.record(run.conversationId, run.id, event);
    this.publish(value);
  }
  recordFileChanges(run: Run, deviceId: string, changes: FileChanges, patches: FilePatch[]) {
    let event: ServerEvent;
    try {
      event = this.store.recordFileChanges(run, deviceId, changes, patches);
    } catch (error) {
      if (!patches.length) throw error;
      for (const file of changes.files) {
        if (file.diff?.state === 'available') file.diff = { state: 'unreadable' };
      }
      event = this.store.recordFileChanges(run, deviceId, changes, []);
    }
    this.publish(event);
  }
  transition(run: Run, status: RunStatus, type: string, payload: Record<string, unknown> = {}) {
    const value = this.store.transaction(() => {
      this.store.status(run.id, status, typeof payload.reason === 'string' ? payload.reason : null);
      return this.store.append(run.conversationId, run.id, { type, payload });
    });
    this.publish(value);
  }
}

// One buffer per execution; never share message/block deltas across runs.
class RunOutput {
  private delta: AgentEvent | undefined;
  private flushTimer: NodeJS.Timeout | undefined;
  error: unknown;
  constructor(private writer: RunEventWriter, private run: Run, private deviceId: string, private onError: () => void) {}
  flush() {
    clearTimeout(this.flushTimer); this.flushTimer = undefined;
    const event = this.delta; this.delta = undefined;
    if (event) this.writer.record(this.run, event);
  }
  write(event: AgentEvent) {
    if (event.type === 'approval.mode') event = { ...event, payload: { ...event.payload, deviceId: this.deviceId } };
    if (event.type === 'message.delta' || event.type === 'reasoning.delta') {
      if (this.delta && (this.delta.type !== event.type || this.delta.payload.messageId !== event.payload.messageId || this.delta.payload.blockIndex !== event.payload.blockIndex)) this.flush();
      if (this.delta) this.delta.payload.text = String(this.delta.payload.text) + String(event.payload.text);
      else this.delta = { ...event, payload: { ...event.payload } };
      // One durable write per small window, rather than fsync for every token.
      // Keep the pipe reader available so the CLI can flush its final result.
      this.flushTimer ??= setTimeout(() => {
        try { this.flush(); } catch (error) { this.error = error; this.onError(); }
      }, 80);
      return;
    }
    const completesDelta = (event.type === 'message.completed' && this.delta?.type === 'message.delta') ||
      (event.type === 'reasoning.completed' && this.delta?.type === 'reasoning.delta' && this.delta.payload.blockIndex === event.payload.blockIndex);
    if (completesDelta && this.delta?.payload.messageId === event.payload.messageId) {
      clearTimeout(this.flushTimer); this.flushTimer = undefined; this.delta = undefined;
    } else this.flush();
    this.writer.record(this.run, event);
  }
  close() { clearTimeout(this.flushTimer); }
}
