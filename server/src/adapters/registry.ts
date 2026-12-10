import type { Config } from '../config.js';
import { DomainError, providers } from '../domain/types.js';
import type { AgentAdapter, AgentInfo, Provider, RunRequest, TitleRequest } from '../domain/types.js';
import { ClaudeAdapter } from './claude/adapter.js';
import { CodexAdapter } from './codex/adapter.js';
import { OpenCodeAdapter } from './opencode/adapter.js';
import { PiAdapter } from './pi/adapter.js';
import { TraeAdapter } from './trae/adapter.js';
import { agentName, discoverAgents } from './discovery.mjs';

const createAdapter: Record<Provider, (binary: string) => AgentAdapter> = {
  claude: binary => new ClaudeAdapter({ binary }),
  codex: binary => new CodexAdapter(binary),
  opencode: binary => new OpenCodeAdapter(binary),
  pi: binary => new PiAdapter(binary),
  trae: binary => new TraeAdapter(binary),
};

export class AgentRegistry implements AgentAdapter {
  private catalog = new Map<Provider, { adapter: AgentAdapter; info: AgentInfo }>();
  private models = new Map<Provider, { expires: number; promise: ReturnType<NonNullable<AgentAdapter['listModels']>> }>();
  constructor(entries: { id: Provider; adapter: AgentAdapter; available: boolean }[]) {
    for (const { id, adapter, available } of entries) {
      this.catalog.set(id, {
        adapter,
        info: { id, name: agentName(id), available, capabilities: {
          titleSuggestions: !!adapter.generateTitle,
          conversationTitles: true,
          approvalModes: id === 'claude' || id === 'codex',
          permissionRules: id === 'claude',
          historySync: !!adapter.historyReader,
          modelSelection: !!adapter.listModels,
        } },
      });
    }
  }
  agents() { return providers.map(id => this.catalog.get(id)?.info).filter((a): a is AgentInfo => !!a); }
  canSyncHistory(provider: Provider) { const entry = this.catalog.get(provider); return !!entry?.info.available && !!entry.adapter.historyReader; }
  historyReader(provider: Provider = 'claude') {
    const reader = this.adapter(provider).historyReader?.(provider);
    if (!reader) throw new DomainError('history_unavailable', 503);
    return reader;
  }
  private adapter(provider: Provider = 'claude') {
    const entry = this.catalog.get(provider);
    if (!entry?.info.available) throw new DomainError('agent_unavailable', 503);
    return entry.adapter;
  }
  canGenerateTitle(provider: Provider) { return !!this.catalog.get(provider)?.adapter.generateTitle; }
  canNarrate(provider: Provider) { const entry = this.catalog.get(provider); return !!entry?.info.available && !!entry.adapter.openNarrator; }
  openNarrator(model: string, signal: AbortSignal, provider: Provider = 'claude', instructions?: string) {
    const adapter = this.adapter(provider);
    if (!adapter.openNarrator) throw new DomainError('narration_unavailable',503);
    return adapter.openNarrator(model,signal,provider,instructions);
  }
  failureReason(diagnostic: Record<string, unknown>, provider: Provider = 'claude') {
    return this.catalog.get(provider)?.adapter.failureReason?.(diagnostic, provider) ?? null;
  }
  listModels(provider: Provider = 'claude') {
    const adapter = this.adapter(provider);
    const cached = this.models.get(provider);
    if (cached && cached.expires > Date.now()) return cached.promise;
    const promise = adapter.listModels?.() ?? Promise.reject(new Error('models_unavailable'));
    this.models.set(provider, { expires: Date.now() + 300000, promise });
    void promise.catch(() => { if (this.models.get(provider)?.promise === promise) this.models.delete(provider); });
    return promise;
  }
  generateTitle(request: TitleRequest, signal: AbortSignal) {
    const adapter = this.adapter(request.provider);
    if (!adapter.generateTitle) throw new DomainError('title_suggestions_unavailable', 503);
    return adapter.generateTitle(request, signal);
  }
  start(request: RunRequest, onEvent: Parameters<AgentAdapter['start']>[1], onInteraction: Parameters<AgentAdapter['start']>[2]) {
    return this.adapter(request.provider).start(request, onEvent, onInteraction);
  }
  backgroundStatus(sessionId: string | null, provider: Provider = 'claude') {
    return this.catalog.get(provider)?.adapter.backgroundStatus?.(sessionId);
  }
  async shutdown() { await Promise.all([...this.catalog.values()].map(entry => entry.adapter.shutdown?.())); }
}
export function configuredAgents(config: Config, env = process.env) {
  return new AgentRegistry(discoverAgents(config, env).map(({ id, binary, available }) => ({
    id, adapter: createAdapter[id](binary), available,
  })));
}
