import { spawnSync } from 'node:child_process';
import { homedir } from 'node:os';
import { join } from 'node:path';
import type { Config } from '../config.js';
import { DomainError, providers } from '../domain/types.js';
import type { AgentAdapter, AgentInfo, Provider, RunRequest, TitleRequest } from '../domain/types.js';
import { ClaudeAdapter } from './claude/adapter.js';
import { CodexAdapter } from './codex/adapter.js';
import { OpenCodeAdapter } from './opencode/adapter.js';
import { PiAdapter } from './pi/adapter.js';
import { TraeAdapter } from './trae/adapter.js';

const agentNames: Record<Provider, string> = {
  claude: 'Claude Code', codex: 'Codex', opencode: 'OpenCode', pi: 'Pi', trae: 'TRAE',
};

export class AgentRegistry implements AgentAdapter {
  private catalog = new Map<Provider, { adapter: AgentAdapter; info: AgentInfo }>();
  private models = new Map<Provider, { expires: number; promise: ReturnType<NonNullable<AgentAdapter['listModels']>> }>();
  constructor(entries: { id: Provider; adapter: AgentAdapter; available: boolean }[]) {
    for (const { id, adapter, available } of entries) {
      this.catalog.set(id, {
        adapter,
        info: { id, name: agentNames[id], available, capabilities: {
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
export function configuredAgents(config: Config, claudeAvailable: boolean) {
  const codex = process.env.XON_CODEX_BIN ?? config.codexBinary ?? join(homedir(), '.local/bin/codex');
  const opencode = process.env.XON_OPENCODE_BIN ?? config.opencodeBinary ?? join(homedir(), '.opencode/bin/opencode');
  const pi = process.env.XON_PI_BIN ?? config.piBinary ?? join(homedir(), '.local/bin/pi');
  const available = (binary: string) => spawnSync(binary, ['--version'], { stdio: 'ignore', timeout: 10000 }).status === 0;
  const configuredTrae = process.env.XON_TRAE_BIN ?? config.traeBinary;
  const traeCandidates = configuredTrae !== undefined ? [configuredTrae] : [
    'traecli', join(homedir(), '.local/bin/traecli'), 'traex', join(homedir(), '.local/bin/traex'),
  ];
  const trae = [...new Set(traeCandidates)].find(binary =>
    spawnSync(binary, ['acp', 'serve', '--help'], { stdio: 'ignore', timeout: 10000 }).status === 0);
  return new AgentRegistry([
    { id: 'claude', adapter: new ClaudeAdapter({ binary: config.claudeBinary }), available: claudeAvailable },
    { id: 'codex', adapter: new CodexAdapter(codex), available: available(codex) },
    { id: 'opencode', adapter: new OpenCodeAdapter(opencode), available: available(opencode) },
    { id: 'pi', adapter: new PiAdapter(pi), available: available(pi) },
    { id: 'trae', adapter: new TraeAdapter(trae ?? traeCandidates[0]!), available: !!trae },
  ]);
}
