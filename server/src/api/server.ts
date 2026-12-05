import { computerInfo } from './computer-info.js';
import Fastify from 'fastify';
import websocket from '@fastify/websocket';
import { DomainError, approvalModes, providers, workspaceProvider } from '../domain/types.js';
import type { Decision, ServerEvent, InputSource, ApprovalMode, Provider } from '../domain/types.js';
import type { Coordinator } from '../domain/coordinator.js';
import { registerSpeech } from '../speech/routes.js';
import { recordingSeconds, type SpeechProvider } from '../speech/provider.js';
import { createSpeech } from '../speech/factory.js';
import type { WorkspaceRegistry, WorkspaceInput } from '../workspaces.js';
import { modelPattern } from '../domain/types.js';
import { attachmentLimit } from '../storage/attachments.js';
import { disabledLiveKit, liveKitConfig } from '../speech/livekit-config.js';
import { registerLiveKit } from '../speech/livekit-routes.js';
import { registerAssistant } from './assistant-routes.js';
import type { RelayAccess } from '../relay/identity.js';

declare module 'fastify' { interface FastifyRequest { deviceId: string } }

const string = (maxLength: number) => ({ type: 'string', minLength: 1, maxLength });
const object = (properties: Record<string, unknown>, required = Object.keys(properties)) => ({ type: 'object', properties, required, additionalProperties: false });
const uuidParams = object({ id: { type: 'string', format: 'uuid' } });
const modelId = { type: 'string', pattern: modelPattern, maxLength: 200 };

export async function buildServer(coordinator: Coordinator, tls?: { key: Buffer; cert: Buffer }, speech: SpeechProvider = createSpeech(), registry?: WorkspaceRegistry, relay?: RelayAccess) {
  const app = Fastify({ logger: false, bodyLimit: 128000, ...(tls ? { https: tls } : {}) });
  await app.register(websocket, { options: { maxPayload: 64000 } });
  const voiceConfig = liveKitConfig();
  const livekit = voiceConfig ? new (await import('../speech/livekit.js')).LiveKitVoice(voiceConfig, coordinator, speech) : disabledLiveKit;
  app.decorateRequest('deviceId', '');
  const attempts = new Map<string, { count: number; since: number }>();
  app.addHook('onRequest', async (request, reply) => {
    // Native clients have no Origin. A web UI needs an explicit origin policy later.
    if (request.headers.origin) return reply.code(403).send({ error: 'browser_origin_not_allowed' });
    if (request.routeOptions.url === '/v1/livekit/*') {
      const header = request.headers.authorization;
      const token = header?.startsWith('Bearer ') ? header.slice(7) : (request.query as { access_token?: string }).access_token;
      if (typeof token !== 'string' || !await livekit.admit(token)) return reply.code(401).send({ error: 'unauthorized' });
      return;
    }
    if (request.routeOptions.url === '/health') return;
    if (request.routeOptions.url === '/v1/pair') {
      const previous = attempts.get(request.ip);
      const attempt = previous && Date.now() - previous.since < 60000 ? previous : { count: 0, since: Date.now() };
      attempt.count++; attempts.set(request.ip, attempt);
      if (attempts.size > 1000) for (const [ip, record] of attempts) if (Date.now() - record.since >= 60000) attempts.delete(ip);
      if (attempt.count > 10) return reply.code(429).send({ error: 'pairing_rate_limited' });
      return;
    }
    const header = request.headers.authorization;
    const deviceId = header?.startsWith('Bearer ') ? coordinator.store.authenticate(header.slice(7)) : null;
    if (!deviceId) return reply.code(401).send({ error: 'unauthorized' });
    request.deviceId = deviceId;
  });
  app.setErrorHandler((error, _request, reply) => {
    if (error instanceof DomainError) return reply.code(error.statusCode).send({ error: error.code });
    const failure = error as { validation?: unknown; statusCode?: number };
    if (failure.validation || failure.statusCode === 400 || failure.statusCode === 413) return reply.code(failure.statusCode ?? 400).send({ error: 'invalid_request' });
    return reply.code(500).send({ error: 'internal_error' });
  });
  app.get('/health', async () => ({ status: 'ok' }));
  app.post<{ Body: { secret: string; name: string } }>('/v1/pair', {
    schema: { body: object({ secret: string(128), name: string(80) }) },
  }, async request => {
    const paired = coordinator.store.pair(request.body.secret, request.body.name);
    return { ...paired, ...(relay ? { relay: relay.device(paired.deviceId) } : {}) };
  });
  app.get('/v1/relay', async request => {
    if (!relay) throw new DomainError('relay_unavailable', 503);
    const access = relay.device(request.deviceId);
    relay.confirmPairingTunnel(request.raw.socket);
    return access;
  });
  const computer = await computerInfo();
  app.get('/v1/host', async () => ({ name: 'Xon', computer, protocolVersion: 1, provider: 'claude', agents: coordinator.agents(), capabilities: { agentSelection: true, agentWorkspaces: true, text: true, streaming: true, resume: true, approvals: true, questions: true, cancel: true, workspaceManagement: !!registry, workspacePathPlanning: !!registry, workspaceDeletion: !!registry, workspaceRenaming: !!registry, tracing: true, executionProcess: true, permissionRules: true, approvalModes: true, thinkingSummary: true, conversationDeletion: true, conversationTitles: true, titleSuggestions: true, fileChanges: true, modelSelection: true, attachments: true }, speech: { provider: speech.id ?? 'volcengine', configured: speech.configured, maxRecordingSeconds: recordingSeconds, livekit: { configured: livekit.configured, available: await livekit.available(), ...(livekit.configured ? { assistant: coordinator.agents().filter(agent => coordinator.narration.available(agent.id)).map(agent => agent.id) } : {}), xonNarration:livekit.configured && !!speech.streamSynthesize && coordinator.agents().some(agent => coordinator.narration.available(agent.id)) } }, configuration: 'isolated-settings-and-mcp' }));
  app.get<{ Querystring: { provider?: Provider } }>('/v1/models', { schema: { querystring: object({ provider: { enum: providers } }, []) } }, async request => coordinator.models(request.query.provider));
  registerSpeech(app, coordinator, speech);
  registerLiveKit(app, livekit);
  registerAssistant(app, coordinator);
  const providerQuery = object({ provider: { enum: providers } }, []);
  app.post<{ Params: { id: string }; Body: { provider: Provider; clientRequestId: string } }>('/v1/workspaces/:id/history-sync', {
    schema: { params: object({ id: string(80) }), body: object({ provider: { enum: providers }, clientRequestId: string(128) }) },
  }, async (request, reply) => {
    const workspace = coordinator.workspace(request.params.id, request.body.provider);
    const result = coordinator.history.start(workspace, request.deviceId, request.body.clientRequestId);
    return reply.code(result.replayed ? 200 : 202).send(result);
  });
  app.get<{ Params: { id: string } }>('/v1/history-sync/:id', { schema: { params: uuidParams } }, async request => ({ job: coordinator.history.get(request.params.id, request.deviceId) }));
  app.delete<{ Params: { id: string } }>('/v1/history-sync/:id', { schema: { params: uuidParams } }, async request => ({ job: coordinator.history.cancel(request.params.id, request.deviceId) }));
  app.get<{ Querystring: { provider?: Provider } }>('/v1/workspaces', { schema: { querystring: providerQuery } }, async request => ({ workspaces: coordinator.workspaces.filter(w => workspaceProvider(w) === (request.query.provider ?? 'claude')).map(w => ({ ...w, provider: workspaceProvider(w) })) }));
  app.get<{ Querystring: { path?: string } }>('/v1/directories', {
    schema: { querystring: object({ path: string(4096) }, []) },
  }, async request => {
    if (!registry) throw new DomainError('workspace_management_unavailable', 503);
    return registry.browse(request.query.path);
  });
  app.get<{ Querystring: { path?: string } }>('/v1/workspace-path', {
    schema: { querystring: object({ path: string(4096) }, []) },
  }, async request => {
    if (!registry) throw new DomainError('workspace_management_unavailable', 503);
    return registry.inspect(request.query.path);
  });
  app.post<{ Body: WorkspaceInput }>('/v1/workspaces', {
    schema: { body: object({ id: { type: 'string', pattern: '^[a-zA-Z0-9_-]{1,80}$' }, name: string(80), path: string(4096), provider: { enum: providers }, create: { type: 'boolean' }, ensure: { type: 'boolean' }, planKey: { type: 'string', pattern: '^[a-f0-9]{64}$' } }, ['id', 'name', 'path', 'create']) },
  }, async (request, reply) => {
    if (!registry) throw new DomainError('workspace_management_unavailable', 503);
    const result = await registry.add({ ...request.body, provider: request.body.provider ?? 'claude' });
    return reply.code(result.replayed ? 200 : 201).send(result);
  });
  app.get('/v1/conversations', async () => ({ conversations: coordinator.store.conversations() }));
  app.patch<{ Params: { id: string }; Querystring: { provider?: Provider }; Body: { name: string; previousName: string } }>('/v1/workspaces/:id', {
    schema: { params: object({ id: { type: 'string', pattern: '^[a-zA-Z0-9_-]{1,80}$' } }), querystring: providerQuery, body: object({ name: string(160), previousName: string(160) }) },
  }, async request => {
    if (!registry) throw new DomainError('workspace_management_unavailable', 503);
    coordinator.workspace(request.params.id, request.query.provider ?? 'claude');
    return registry.rename(request.params.id, request.body.name, request.body.previousName);
  });
  app.delete<{ Params: { id: string }; Querystring: { provider?: Provider } }>('/v1/workspaces/:id', {
    schema: { params: object({ id: { type: 'string', pattern: '^[a-zA-Z0-9_-]{1,80}$' } }), querystring: providerQuery },
  }, async request => {
    if (!registry) throw new DomainError('workspace_management_unavailable', 503);
    if (coordinator.workspaces.some(w => w.id === request.params.id)) coordinator.workspace(request.params.id, request.query.provider ?? 'claude');
    return coordinator.deleteWorkspace(request.params.id, registry);
  });
  app.delete<{ Params: { id: string } }>('/v1/conversations/:id', { schema: { params: uuidParams } }, async request => coordinator.deleteConversation(request.params.id));
  app.post<{ Params: { id: string }; Body: { clientRequestId: string; revision: number; model: string } }>('/v1/conversations/:id/title-suggestion', {
    schema: { params: uuidParams, body: object({ clientRequestId: { type: 'string', pattern: '^[a-zA-Z0-9_-]{1,80}$' }, revision: { type: 'integer', minimum: 0, maximum: Number.MAX_SAFE_INTEGER - 1 }, model: modelId }) },
  }, async request => coordinator.suggestTitle(request.params.id, request.deviceId, request.body.clientRequestId, request.body.revision, request.body.model));
  app.patch<{ Params: { id: string }; Body: { title: string; revision: number } }>('/v1/conversations/:id/title', {
    schema: { params: uuidParams, body: object({ title: string(160), revision: { type: 'integer', minimum: 0, maximum: Number.MAX_SAFE_INTEGER - 1 } }) },
  }, async request => coordinator.renameConversation(request.params.id, request.body.title, request.body.revision));
  app.post<{ Body: { workspaceId: string; title: string; autoTitle?: boolean; provider?: Provider; approvalMode?: ApprovalMode; model?: string } }>('/v1/conversations', {
    schema: { body: object({ workspaceId: string(80), title: string(160), provider: { enum: providers }, autoTitle: { type: 'boolean' }, approvalMode: { enum: approvalModes }, model: modelId }, ['workspaceId', 'title']) },
  }, async (request, reply) => {
    coordinator.requireAgent(request.body.provider ?? 'claude');
    coordinator.workspace(request.body.workspaceId, request.body.provider ?? 'claude');
    coordinator.requireSelectableModel(request.body.provider ?? 'claude', request.body.model);
    if (request.body.approvalMode && request.body.approvalMode !== 'ask' && coordinator.agents().find(a => a.id === (request.body.provider ?? 'claude'))?.capabilities.approvalModes === false) throw new DomainError('approval_mode_unavailable', 409);
    const value = coordinator.store.transaction(() => {
      const conversation = coordinator.store.createConversation(request.body.workspaceId, request.body.title, request.body.model, request.body.autoTitle && coordinator.agents().find(a => a.id === (request.body.provider ?? 'claude'))?.capabilities.titleSuggestions, request.body.provider);
      return { ...conversation, ...(request.body.approvalMode ? { approval: coordinator.store.setApproval(conversation.id, request.deviceId, request.body.approvalMode, 0) } : {}) };
    });
    return reply.code(201).send(value);
  });
  app.get<{ Params: { id: string } }>('/v1/conversations/:id/snapshot', { schema: { params: uuidParams } }, async request => coordinator.snapshot(request.params.id, request.deviceId));
  app.get<{ Params: { id: string; runId: string; fileIndex: number } }>('/v1/conversations/:id/runs/:runId/file-diffs/:fileIndex', {
    schema: { params: object({
      id: { type: 'string', format: 'uuid' },
      runId: { type: 'string', format: 'uuid' },
      fileIndex: { type: 'integer', minimum: 0, maximum: 199 },
    }) },
  }, async (request, reply) => {
    const { id, runId, fileIndex } = request.params;
    reply.header('Cache-Control', 'no-store');
    return coordinator.store.fileDiffs.get(id, runId, fileIndex, request.deviceId);
  });
  app.put<{ Params: { id: string; attachmentId: string }; Body: { name: string; mediaType: string; base64: string } }>('/v1/conversations/:id/attachments/:attachmentId', {
    bodyLimit: Math.ceil(attachmentLimit / 3) * 4 + 4096,
    schema: { params: object({ id: { type: 'string', format: 'uuid' }, attachmentId: { type: 'string', format: 'uuid' } }), body: object({ name: string(160), mediaType: { type: 'string', pattern: '^[a-zA-Z0-9.+-]+/[a-zA-Z0-9.+-]+$', maxLength: 100 }, base64: string(Math.ceil(attachmentLimit / 3) * 4) }) },
  }, async request => {
    const conversation = coordinator.store.conversation(request.params.id);
    coordinator.workspace(conversation.workspaceId);
    return coordinator.store.attachments.put(conversation.id, request.params.attachmentId, request.body.name, request.body.mediaType, request.body.base64);
  });
  app.put<{ Params: { id: string }; Body: { model: string } }>('/v1/conversations/:id/model', {
    schema: { params: uuidParams, body: object({ model: modelId }) },
  }, async request => {
    coordinator.requireSelectableModel(coordinator.store.conversation(request.params.id).provider, request.body.model);
    return coordinator.store.setModel(request.params.id, request.body.model);
  });
  app.get<{ Params: { id: string } }>('/v1/conversations/:id/approval-mode', { schema: { params: uuidParams } }, async request => coordinator.store.approval(request.params.id, request.deviceId));
  app.put<{ Params: { id: string }; Body: { mode: ApprovalMode; revision: number } }>('/v1/conversations/:id/approval-mode', {
    schema: { params: uuidParams, body: object({ mode: { enum: approvalModes }, revision: { type: 'integer', minimum: 0, maximum: Number.MAX_SAFE_INTEGER - 1 } }) },
  }, async request => coordinator.setApprovalMode(request.params.id, request.deviceId, request.body.mode, request.body.revision));
  app.get<{ Params: { id: string } }>('/v1/conversations/:id/permissions', { schema: { params: uuidParams } }, async request => ({ permissions: coordinator.store.permissions(request.params.id, request.deviceId) }));
  app.delete<{ Params: { id: string } }>('/v1/conversations/:id/permissions', { schema: { params: uuidParams } }, async request => {
    coordinator.store.clearPermissions(request.params.id, request.deviceId);
    return { cleared: true };
  });
  app.get<{ Params: { id: string }; Querystring: { afterSeq?: number; limit?: number } }>('/v1/conversations/:id/events', {
    schema: { params: uuidParams, querystring: object({ afterSeq: { type: 'integer', minimum: 0, maximum: Number.MAX_SAFE_INTEGER }, limit: { type: 'integer', minimum: 1, maximum: 1000 } }, []) },
  }, async request => {
    const limit = request.query.limit ?? 1000;
    const events = coordinator.store.events(request.params.id, request.query.afterSeq ?? 0, limit + 1);
    return { events: events.slice(0, limit), hasMore: events.length > limit };
  });
  app.get<{ Querystring: { sessionId: string; traceId: string } }>('/v1/traces', {
    schema: { querystring: object({ sessionId: string(128), traceId: string(128) }) },
  }, async request => coordinator.store.trace(request.query.sessionId, request.query.traceId));
  app.post<{ Params: { id: string }; Body: { phase: string; purpose: string; speechId: string; step: number; clientTime: string; errorCode?: string; connectionCode?: number } }>('/v1/runs/:id/speech-events', {
    schema: { params: uuidParams, body: object({
      phase: { enum: ['requested', 'synthesizing', 'playing', 'completed', 'cancelled', 'failed'] },
      purpose: { enum: ['reply', 'approval', 'question', 'status', 'manual'] },
      speechId: string(80), step: { type: 'integer', minimum: 0, maximum: 1000 }, clientTime: { type: 'string', format: 'date-time' }, errorCode: { type: 'string', pattern: '^[a-z_]{1,80}$' }, connectionCode: { type: 'integer', minimum: 0, maximum: 4999 },
    }, ['phase', 'purpose', 'speechId', 'step', 'clientTime']) },
  }, async request => {
    const run = coordinator.store.run(request.params.id);
    if (coordinator.store.runQueries.speechEventCount(run.id) >= 300) throw new DomainError('speech_trace_limit', 429);
    const { phase, ...payload } = request.body;
    // Client-reported playback metadata; audio and synthesis text are not logged.
    const event = coordinator.store.record(run.conversationId, run.id, { type: `speech.${phase}`, payload: { ...payload, source: 'client', deviceId: request.deviceId } });
    coordinator.events.emit('event', event);
    return { recorded: true };
  });
  app.post<{ Params: { id: string }; Body: { clientRequestId: string; text: string; inputSource?: InputSource; approvalMode?: ApprovalMode; model?: string; attachmentIds?: string[]; voiceSessionId?:string } }>('/v1/conversations/:id/runs', {
    schema: { params: uuidParams, body: object({ clientRequestId: string(128), text: { type: 'string', maxLength: 32000 }, inputSource: { enum: ['text', 'voice_draft', 'voice_conversation', 'unknown'] }, approvalMode: { enum: approvalModes }, model: modelId, attachmentIds: { type: 'array', maxItems: 5, uniqueItems: true, items: { type: 'string', format: 'uuid' } },voiceSessionId:{type:'string',pattern:'^[a-f0-9]{32}$'} }, ['clientRequestId', 'text']) },
  }, async (request, reply) => {
    if (!request.body.text.trim() && !request.body.attachmentIds?.length) throw new DomainError('empty_message');
    const result = coordinator.submit(request.params.id, request.body.clientRequestId, request.body.text, request.deviceId, request.body.inputSource, request.body.approvalMode, request.body.model, request.body.attachmentIds,request.body.voiceSessionId);
    return reply.code(result.replayed ? 200 : 202).send(result);
  });
  app.post<{ Params: { id: string } }>('/v1/runs/:id/cancel', { schema: { params: uuidParams } }, async request => coordinator.cancel(request.params.id));
  app.post<{ Params: { id: string }; Body: Decision & { digest: string } }>('/v1/interactions/:id/response', {
    schema: { params: uuidParams, body: object({ digest: { type: 'string', pattern: '^[a-f0-9]{64}$' }, allow: { type: 'boolean' }, answers: { type: 'object', maxProperties: 4, additionalProperties: string(4000) }, remember: { type: 'string', pattern: '^[a-f0-9]{64}$' } }, ['digest', 'allow']) },
  }, async request => {
    const { digest, ...decision } = request.body;
    return coordinator.respond(request.params.id, digest, decision, request.deviceId);
  });
  app.get('/v1/events', { websocket: true }, (socket, request) => {
    let conversationId = '', cursor = 0;
    const token = request.headers.authorization!.slice(7);
    const send = (value: unknown) => {
      if (socket.readyState !== 1) return;
      if (!coordinator.store.authenticate(token)) { socket.close(4001, 'device_revoked'); return; }
      if (socket.bufferedAmount > 1_000_000) { socket.close(4009, 'resync_required'); return; }
      socket.send(JSON.stringify(value));
    };
    const listener = (event: ServerEvent) => {
      if (event.conversationId === conversationId && event.seq > cursor) { send(event); cursor = event.seq; }
      else if (event.type === 'conversation.title_changed' && event.conversationId !== conversationId) {
        // Metadata for the sidebar, without consuming the selected stream cursor.
        send({ type: 'conversation.title_notice', conversation: { id: event.conversationId, ...event.payload } });
      }
    };
    coordinator.events.on('event', listener);
    const keepalive = setInterval(() => {
      if (!coordinator.store.authenticate(token)) socket.close(4001, 'device_revoked');
      else if (socket.readyState === 1) socket.ping();
    }, 15000);
    keepalive.unref();
    socket.on('message', data => {
      try {
        if (data.toString().length > 4096) throw new DomainError('invalid_subscription');
        const value = JSON.parse(data.toString());
        if (value.type !== 'subscribe' || typeof value.conversationId !== 'string' || !Number.isSafeInteger(value.afterSeq) || value.afterSeq < 0) throw new DomainError('invalid_subscription');
        const snapshot = coordinator.store.snapshot(value.conversationId);
        if (value.afterSeq > snapshot.seq) throw new DomainError('invalid_cursor');
        const replay = coordinator.store.events(value.conversationId, value.afterSeq, 1001);
        if (replay.length > 1000) { send({ type: 'sync_required' }); socket.close(4009, 'resync_required'); return; }
        conversationId = value.conversationId; cursor = value.afterSeq;
        for (const event of replay) { send(event); cursor = event.seq; }
        send({ type: 'subscribed', conversationId, seq: cursor });
      } catch { send({ type: 'error', error: 'invalid_subscription' }); }
    });
    socket.on('error', () => {});
    socket.on('close', () => { clearInterval(keepalive); coordinator.events.off('event', listener); });
  });
  app.addHook('preClose', async () => { for (const socket of app.websocketServer.clients) socket.close(1001, 'host_stopping'); });
  app.addHook('onClose', async () => coordinator.shutdown());
  await app.ready();
  return app;
}
