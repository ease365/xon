import type { AgentAdapter, ServerEvent, NarratorSession, Run } from '../domain/types.js';
import { DomainError } from '../domain/types.js';
import type { Store } from '../storage/store.js';
import type { RunEventWriter } from './run-event-writer.js';
import { AsyncStream } from '../speech/async-stream.js';
import { NarrationSource } from './narration-source.js';

export interface NarrationSink {
  conversationId: string; deviceId: string;
  speak(text: AsyncIterable<string>, speechId: string, signal: AbortSignal): Promise<void>;
  notice(event: Record<string, unknown>): void;
  stop(): void;
}
type Job = {
  run: Run; sink: NarrationSink; abort: AbortController; source: NarrationSource;
  session?: Promise<NarratorSession>; busy: boolean; finished: boolean; ended: boolean;
  sourceStartSeq: number; sourceEndSeq: number; spoken: string; stage: string;
  lastAudible: number; hints: number; hint?: AbortController; timer?: NodeJS.Timeout;
  playback: Set<Promise<void>>; generating: boolean;
  playbackSources: Map<Promise<void>,string>; deferred: string[];
  tools: Map<string,string>;
};

export class NarrationService {
  private sinks = new Map<string, NarrationSink>();
  private jobs = new Map<string, Job>();
  private closing = new Set<Promise<void>>();
  constructor(private store: Store, private adapter: AgentAdapter, private writer: RunEventWriter) {}
  available(provider: import('../domain/types.js').Provider) { return this.adapter.canNarrate?.(provider) ?? !!this.adapter.openNarrator; }
  connect(id: string, sink: NarrationSink) { this.sinks.set(id, sink); }
  requireSession(id: string, conversationId: string, deviceId: string) {
    const sink = this.sinks.get(id);
    if (!sink || sink.conversationId !== conversationId || sink.deviceId !== deviceId) throw new DomainError('voice_session_not_found',404);
    if (!this.available(this.store.conversation(conversationId).provider)) throw new DomainError('narration_unavailable',503);
  }
  disconnect(id: string) {
    this.sinks.delete(id);
    for (const job of this.jobs.values()) if (job.run.voiceSessionId === id) this.end(job,'cancelled');
  }
  skip(id: string) { for (const job of this.jobs.values()) if (job.run.voiceSessionId === id) this.end(job,'cancelled'); }
  utterance(id: string) { for (const job of this.jobs.values()) if (job.run.voiceSessionId === id && !job.busy) this.end(job,'cancelled'); }
  cancelConversation(id: string) { for (const job of this.jobs.values()) if (job.run.conversationId === id) this.end(job,'cancelled'); }
  busy(id: string) { return [...this.jobs.values()].some(job => job.run.voiceSessionId === id && !job.ended); }
  hasRun(id: string) { return this.jobs.has(id); }
  fail(runId: string) { const job = this.jobs.get(runId); if (job) this.end(job,'failed'); }
  failSession(id: string) { for (const job of this.jobs.values()) if (job.run.voiceSessionId === id) this.end(job,'failed'); }
  start(run: Run, queued: ServerEvent) {
    if (!run.voiceSessionId) return;
    const sink = this.sinks.get(run.voiceSessionId);
    if (!sink) return;
    // One audio conversation; a newly accepted question supersedes old narration.
    this.skip(run.voiceSessionId);
    const job: Job = { run, sink, abort: new AbortController(), source: new NarrationSource(), busy: false,
      finished: false, ended: false, sourceStartSeq: queued.seq, sourceEndSeq: queued.seq,
      spoken: '', stage: '', lastAudible: Date.now(), hints: 0, playback: new Set(), generating: false,playbackSources:new Map(),deferred:[],tools:new Map() };
    this.jobs.set(run.id,job);
    this.record(job,'delta','');
    sink.notice({ type:'narration.start',runId:run.id });
    job.timer = setInterval(() => this.hint(job),500); job.timer.unref();
  }
  event(event: ServerEvent) {
    const job = this.jobs.get(event.runId);
    if (!job || job.ended || event.type.startsWith('narration.')) return;
    job.sourceEndSeq = event.seq;
    if (event.type === 'model.effective' && !job.session && typeof event.payload.model === 'string' && event.payload.model !== 'default') {
      job.session = this.adapter.openNarrator!(event.payload.model,job.abort.signal,this.store.conversation(job.run.conversationId).provider);
      void job.session.catch(() => this.end(job,'failed'));
    }
    if (event.type === 'message.delta' || event.type === 'message.completed') {
      job.source.update(String(event.payload.messageId),String(event.payload.text ?? ''),event.type === 'message.completed');
      void this.pump(job);
    } else if (event.type === 'tool.started' || event.type === 'tool.completed') {
      const id = String(event.payload.toolUseId ?? '');
      if (event.type === 'tool.started') job.tools.set(id,String(event.payload.toolName ?? '').toLowerCase());
      else job.tools.delete(id);
      const name = [...job.tools.values()].at(-1) ?? '';
      if (!name) job.stage = '';
      else
      job.stage = /read|glob|grep|search/.test(name) ? '正在查看相关内容，请稍等。' : /bash|command/.test(name) ? '正在运行命令，请稍等。' : '还在处理中，请稍等。';
    } else if (event.type === 'approval.requested' || event.type === 'question.requested') {
      if (!job.busy) job.deferred.push(...job.playbackSources.values());
      job.busy = true; job.hint?.abort(); job.sink.stop();
    } else if (event.type === 'interaction.resolved') { job.busy = this.store.runQueries.hasPendingInteractions(job.run.id); job.lastAudible = Date.now(); void this.pump(job); }
    else if (event.type === 'run.completed') { job.finished = true; job.busy = false; job.source.finish(); void this.pump(job); }
    else if (['run.failed','run.cancelled','run.interrupted','run.cancelling'].includes(event.type)) this.end(job,'cancelled');
    // A model may resolve after initial text; always wake after its handshake.
    if (event.type === 'model.effective') void this.pump(job);
  }
  private record(job: Job, phase: string, text?: string) {
    this.writer.record(job.run,{type:`narration.${phase}`,payload:{narrationId:job.run.id,
      sourceStartSeq:job.sourceStartSeq,sourceEndSeq:job.sourceEndSeq,...(text !== undefined ? {text}: {})}});
  }
  private async pump(job: Job) {
    if (job.generating || job.busy || job.ended) return;
    if (!job.session) {
      if (job.finished) this.end(job,'failed');
      return;
    }
    job.generating = true;
    try {
      const session = await job.session;
      while (!job.ended && !job.busy) {
        if (job.playback.size >= 2) await Promise.race(job.playback);
        if (job.ended || job.busy) break;
        const source = job.deferred.length ? '【刚才讲解因用户交互暂停，不能假定用户已听完，请接着解释】\n'+job.deferred.splice(0).join('\n') : job.source.take();
        if (!source) break;
        job.hint?.abort();
        const text = new AsyncStream<string>();
        let size = 0, pending = '', timer: NodeJS.Timeout | undefined;
        const flush = () => { clearTimeout(timer); timer = undefined; if (!pending || job.ended) return;
          const delta = pending; pending = ''; this.record(job,'delta',delta); text.push(delta); job.spoken += delta; };
        const playback = job.sink.speak(text,job.run.id,job.abort.signal);
        job.playback.add(playback);
        job.playbackSources.set(playback,source);
        void playback.then(() => { job.playback.delete(playback); job.playbackSources.delete(playback); job.lastAudible = Date.now(); },() => { job.playback.delete(playback); job.playbackSources.delete(playback); if (!job.ended && !job.busy) this.end(job,'failed'); });
        try {
          await session.generate(JSON.stringify({ question:job.run.prompt, recentTurns:this.store.narrations.recent(job.run.conversationId,job.run.id),
            alreadyExplained:job.spoken.slice(-8000), taskCompleted:job.finished, source }), delta => {
            if (job.ended) return;
            size += delta.length; if (size > 12000) throw new Error('narration_output_limit');
            pending += delta; timer ??= setTimeout(flush,80);
          });
          if (!size) throw new Error('narration_empty');
          pending += '\n\n';
          flush();
        } finally { clearTimeout(timer); text.close(); }
      }
      if (job.finished && !job.busy && !job.ended) {
        await Promise.all(job.playback);
        if (!job.ended) this.end(job,'completed');
      }
    } catch { if (!job.ended && !job.busy) this.end(job,'failed'); }
    finally { job.generating = false; if (!job.ended && !job.busy && job.deferred.length) void this.pump(job); }
  }
  private hint(job: Job) {
    if (job.ended || job.finished || job.busy || job.playback.size || job.hint || job.hints >= 3) return;
    const now = Date.now(), wait = job.hints ? 20000 : 3000;
    if (now - job.lastAudible < wait) return;
    job.hints++; job.lastAudible = now;
    const hint = new AbortController(); job.hint = hint;
    const text = job.stage || '我还在处理，请稍等一会。';
    job.sink.notice({type:'narration.progress',runId:job.run.id,text});
    const stream = new AsyncStream<string>(); stream.push(text); stream.close();
    void job.sink.speak(stream,`hint:${job.run.id}`,hint.signal).catch(() => { if (!hint.signal.aborted) this.end(job,'failed'); })
      .finally(() => { if (job.hint === hint) job.hint = undefined; });
  }
  private end(job: Job, status: 'completed'|'failed'|'cancelled') {
    if (job.ended) return;
    job.ended = true; clearInterval(job.timer); job.hint?.abort(); job.abort.abort();
    if (status !== 'completed') job.sink.stop();
    this.record(job,status);
    job.sink.notice({type:'narration.done',runId:job.run.id,status});
    this.jobs.delete(job.run.id);
    const cleanup = job.session?.then(session => session.close()).catch(() => {}) ?? Promise.resolve();
    this.closing.add(cleanup); void cleanup.finally(() => this.closing.delete(cleanup));
  }
  async shutdown() { for (const job of this.jobs.values()) this.end(job,'cancelled'); this.sinks.clear(); await Promise.all(this.closing); }
}
