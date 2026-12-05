import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { AcpAdapter } from '../acp/adapter.js';
import { acpSession } from '../acp/wire.js';
import type { RpcProcess } from '../rpc-process.js';
import { wireObject, wireText } from '../native-wire.js';
import { OpenCodeHistory } from './history.js';
import { openCliNarrator } from '../narrator.js';
import type { ProviderModel, Provider, RunRequest } from '../../domain/types.js';

export class OpenCodeAdapter extends AcpAdapter {
  constructor(binary: string) { super(binary, ['acp'], 'opencode_run_failed'); }
  historyReader() { return new OpenCodeHistory(this.binary); }
  openNarrator(model: string, signal: AbortSignal, _provider?: Provider, instructions?: string) { return openCliNarrator('opencode',this.binary,model,signal,instructions); }
  private modelOptions(session: ReturnType<typeof acpSession>): ProviderModel[] {
    const models = [...session.models];
    const entry = models.find(model => model.value === session.currentModel);
    if (entry) models.unshift({ ...entry, value: 'default', description: '跟随电脑配置' });
    return models;
  }
  listModels() { return this.queryModels(); }
  private async queryModels(signal?: AbortSignal): Promise<ProviderModel[]> {
    const cwd = await mkdtemp(join(tmpdir(), 'xon-opencode-models-'));
    let rpc: RpcProcess | undefined;
    try {
      const connection = await this.connect(cwd, signal); rpc = connection.rpc;
      // ACP advertises its model catalog with an empty session; never prompt a model.
      if (!connection.capabilities.canDelete) throw new Error('models_unavailable');
      const raw = await rpc.request('session/new', { cwd, mcpServers: [] });
      const sessionId = wireText(wireObject(raw).sessionId);
      try { return this.modelOptions(acpSession(raw)); }
      finally { await rpc.request('session/delete', { sessionId }); }
    } finally { rpc?.close(); if (rpc) await rpc.exited; await rm(cwd, { recursive: true, force: true }); }
  }
  protected async configureSession(rpc: RpcProcess, session: ReturnType<typeof acpSession>, sessionId: string, request: RunRequest) {
    const defaults = request.sessionId && (!request.model || request.model === 'default') ? await this.queryModels(request.signal) : this.modelOptions(session);
    const model = request.model && request.model !== 'default' ? request.model : defaults.find(m => m.value === 'default')?.resolvedModel;
    if (request.sessionId && (!request.model || request.model === 'default') && !model) throw new Error('models_unavailable');
    if (model) {
      if (session.modelConfigId) await rpc.request('session/set_config_option', { sessionId, configId: session.modelConfigId, value: model });
      else await rpc.request('session/set_model', { sessionId, modelId: model });
    }
    return model;
  }
}
