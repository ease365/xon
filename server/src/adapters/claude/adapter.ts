import type { AgentAdapter, AgentEvent, AgentHandle, Decision, Provider, RunRequest, ToolRequest } from '../../domain/types.js';
import { queryClaudeModels } from './models.js';
import { queryClaudeTitle } from './title.js';
import type { TitleRequest } from '../../domain/types.js';
import { ClaudeSession } from './session.js';
import { openCliNarrator } from '../narrator.js';
import { ClaudeHistory } from './history.js';

export interface ClaudeOptions { binary: string }
export class ClaudeAdapter implements AgentAdapter {
  private modelCatalog?: ReturnType<typeof queryClaudeModels>;
  private catalogTime = 0;
  constructor(private options: ClaudeOptions) {}
  historyReader() { return new ClaudeHistory(); }
  openNarrator(model: string, signal: AbortSignal, _provider?: Provider, instructions?: string) { return openCliNarrator('claude',this.options.binary,model,signal,instructions); }
  failureReason(diagnostic: Record<string, unknown>) {
    if (diagnostic.stage !== 'process_closed' || diagnostic.cancelled === true || diagnostic.parseFailed === true || diagnostic.resultError !== true) return null;
    switch (diagnostic.resultSubtype) {
      case 'error_max_budget_usd': return 'claude_budget_exceeded';
      case 'error_max_turns': return 'claude_turn_limit_exceeded';
      default: return null;
    }
  }
  generateTitle(request: TitleRequest, signal: AbortSignal) { return queryClaudeTitle(this.options.binary, request, signal); }
  listModels() {
    if (!this.modelCatalog || Date.now() - this.catalogTime > 300000) {
      this.catalogTime = Date.now();
      this.modelCatalog = queryClaudeModels(this.options.binary).catch(error => { this.modelCatalog = undefined; throw error; });
    }
    return this.modelCatalog;
  }
  private sessions = new Set<ClaudeSession>();
  private bySession = new Map<string, ClaudeSession>();
  backgroundStatus(sessionId: string | null) { return sessionId ? this.bySession.get(sessionId)?.backgroundStatus : undefined; }
  async shutdown() { await Promise.all([...this.sessions].map(session => session.shutdown())); }
  async start(request: RunRequest, onEvent: (event: AgentEvent) => void, onInteraction: (request: ToolRequest) => Promise<Decision>): Promise<AgentHandle> {
    let session = request.sessionId ? this.bySession.get(request.sessionId) : undefined;
    if (session && !session.available) { await session.closed.catch(() => {}); session = undefined; }
    if (!session) {
      session = await ClaudeSession.create(this.options.binary, request, onEvent,
        value => { if (value.sessionId) this.bySession.set(value.sessionId, value); },
        value => { this.sessions.delete(value); if (value.sessionId && this.bySession.get(value.sessionId) === value) this.bySession.delete(value.sessionId); });
      this.sessions.add(session);
      if (session.sessionId) this.bySession.set(session.sessionId, session);
    }
    return session.start(request, onEvent, onInteraction);
  }
}
