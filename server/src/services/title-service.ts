import type { Store } from '../storage/store.js';
import { cleanGeneratedTitle } from '../domain/conversation-title.js';
import { canonical } from '../domain/canonical.js';
import { DomainError } from '../domain/types.js';
import type { AgentAdapter, ServerEvent, Run, Workspace } from '../domain/types.js';

export class TitleService {
  private stopping = false;
  private titles = new Map<string, { abort: AbortController; done: Promise<void> }>();
  private titleSuggestions = new Map<string, { conversationId: string; signature: string; abort: AbortController; done: Promise<{ title: string; revision: number }>; finished: boolean; expires: number }>();
  private activeSuggestions = new Set<string>();
  private cancelTitleSuggestions(id: string) {
    for (const job of this.titleSuggestions.values()) if (job.conversationId === id && !job.finished) job.abort.abort();
  }
  constructor(
    private store: Store,
    private adapter: AgentAdapter,
    private publish: (event: ServerEvent) => void,
    private workspace: (id: string) => Workspace,
  ) {}
  cancel(id: string) {
    this.titles.get(id)?.abort.abort();
    this.cancelTitleSuggestions(id);
  }
  renameConversation(id: string, title: string, revision: number) {
    const result = this.store.renameConversation(id, title, revision);
    this.cancel(id);
    if (result.event) this.publish(result.event);
    return result.conversation;
  }
  suggestTitle(id: string, deviceId: string, clientRequestId: string, revision: number, model: string) {
    if (this.stopping) throw new DomainError('host_stopping', 503);
    if (!this.adapter.generateTitle) throw new DomainError('title_suggestions_unavailable', 503);
    const conversation = this.store.conversation(id);
    if (this.adapter.canGenerateTitle?.(conversation.provider) === false) throw new DomainError('title_suggestions_unavailable', 503);
    if ((conversation.titleRevision ?? 0) !== revision) throw new DomainError('conversation_title_changed', 409);
    this.workspace(conversation.workspaceId);
    const key = canonical([deviceId, id, clientRequestId]);
    const signature = canonical({ revision, model });
    const now = Date.now();
    for (const [key, job] of this.titleSuggestions) if (job.finished && job.expires <= now) this.titleSuggestions.delete(key);
    const previous = this.titleSuggestions.get(key);
    if (previous) {
      if (previous.signature !== signature) throw new DomainError('request_id_conflict', 409);
      return previous.done;
    }
    if (this.activeSuggestions.has(id) || this.activeSuggestions.size >= 2 || this.titleSuggestions.size >= 128) throw new DomainError('title_suggestion_busy', 409);
    const context = this.store.titleContext.suggestion(id, model);
    const abort = new AbortController();
    this.activeSuggestions.add(id);
    const done = Promise.resolve().then(async () => {
      try {
        const title = cleanGeneratedTitle(await this.adapter.generateTitle!({ ...context, provider: conversation.provider }, abort.signal));
        const latest = this.store.conversation(id);
        if ((latest.titleRevision ?? 0) !== revision) throw new DomainError('conversation_title_changed', 409);
        if (abort.signal.aborted || this.stopping) throw new DomainError('title_suggestion_cancelled', 409);
        return { title, revision };
      } catch (failure) {
        if (failure instanceof DomainError) throw failure;
        throw new DomainError(abort.signal.aborted ? 'title_suggestion_cancelled' : 'title_suggestion_failed', 503);
      }
    }).finally(() => {
      const job = this.titleSuggestions.get(key);
      if (job) job.finished = true;
      this.activeSuggestions.delete(id);
    });
    this.titleSuggestions.set(key, { conversationId: id, signature, abort, done, finished: false, expires: now + 600000 });
    return done;
  }
  generate(run: Run) {
    const provider = this.store.conversation(run.conversationId).provider;
    if (this.stopping || !this.adapter.generateTitle || this.adapter.canGenerateTitle?.(provider) === false || !this.store.claimTitle(run)) return;
    const abort = new AbortController();
    const done = Promise.resolve().then(async () => {
      try {
        // Only ordinary answer text; never tool inputs, thinking or uploaded paths.
        const context = this.store.titleContext.automatic(run);
        const title = cleanGeneratedTitle(await this.adapter.generateTitle!({ ...context, provider }, abort.signal));
        if (abort.signal.aborted || this.stopping) throw new Error('title_cancelled');
        const result = this.store.finishTitle(run.conversationId, run.id, title);
        if (result?.event) this.publish(result.event);
      } catch {
        // Auxiliary failure must never change the successful task's result.
        try { this.store.finishTitle(run.conversationId, run.id); } catch { /* Keep the fallback even if persistence is unavailable. */ }
      }
    }).finally(() => { this.titles.delete(run.conversationId); });
    this.titles.set(run.conversationId, { abort, done });
  }
  stop() {
    this.stopping = true;
    for (const title of this.titles.values()) title.abort.abort();
    for (const job of this.titleSuggestions.values()) if (!job.finished) job.abort.abort();
  }
  async settled() {
    await Promise.allSettled([...this.titles.values()].map(title => title.done));
    await Promise.allSettled([...this.titleSuggestions.values()].map(job => job.done));
  }
}
