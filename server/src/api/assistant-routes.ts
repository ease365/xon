import type { FastifyInstance } from 'fastify';
import type { Coordinator } from '../domain/coordinator.js';

const uuid = { type: 'string', format: 'uuid' };
const object = (properties: Record<string, unknown>, required = Object.keys(properties)) =>
  ({ type: 'object', properties, required, additionalProperties: false });
const params = object({ id: uuid });

export function registerAssistant(app: FastifyInstance, coordinator: Coordinator) {
  const assistant = coordinator.assistant;
  app.post<{ Body: { conversationId: string } }>('/v1/assistant/sessions', {
    schema: { body: object({ conversationId: uuid }) },
  }, async request => {
    const conversation = coordinator.store.conversation(request.body.conversationId);
    coordinator.workspace(conversation.workspaceId, conversation.provider);
    return { session: assistant.session(conversation.id, request.deviceId) };
  });
  app.post<{ Params: { id: string }; Body: { clientRequestId: string; text: string } }>('/v1/assistant/sessions/:id/turns', {
    schema: { params, body: object({ clientRequestId: uuid, text: { type: 'string', minLength: 1, maxLength: 12000 } }) },
  }, async request => {
    const session = coordinator.store.assistant.ownedSession(request.params.id, request.deviceId);
    return { turn: assistant.receive(session, request.body.clientRequestId, request.body.text) };
  });
  app.get<{ Querystring: { conversationId?: string } }>('/v1/assistant/snapshot', {
    schema: { querystring: object({ conversationId: uuid }, []) },
  }, async request => assistant.snapshot(request.deviceId, request.query.conversationId));
  app.post<{ Params: { id: string } }>('/v1/assistant/conversations/:id/adopt', { schema: { params } }, async request =>
    ({ task: coordinator.adoptAssistantRun(request.params.id, request.deviceId) }));
  app.delete<{ Params: { id: string } }>('/v1/assistant/tasks/:id', { schema: { params } }, async request =>
    ({ task: assistant.cancel(request.params.id, request.deviceId) }));
  app.post<{ Params: { id: string }; Body: { clientRequestId: string } }>('/v1/assistant/tasks/:id/resume', {
    schema: { params, body: object({ clientRequestId: uuid }) },
  }, async request => ({ task: assistant.resume(request.params.id, request.deviceId, request.body.clientRequestId) }));
  app.post<{ Params: { id: string }; Body: { action: 'accept' | 'decline' } }>('/v1/assistant/calls/:id', {
    schema: { params, body: object({ action: { enum: ['accept', 'decline'] } }) },
  }, async request => {
    const call = assistant.acceptCall(request.params.id, request.deviceId, request.body.action === 'decline');
    return { call, provider: coordinator.store.conversation(call.conversationId).provider };
  });
  app.get<{ Querystring: { after?: number } }>('/v1/assistant/events', {
    websocket: true, schema: { querystring: object({ after: { type: 'integer', minimum: 0, maximum: Number.MAX_SAFE_INTEGER } }, []) },
  }, (socket, request) => {
    const token = request.headers.authorization!.slice(7);
    const deviceId = request.deviceId;
    const send = (value: unknown) => {
      if (socket.readyState !== 1) return;
      if (coordinator.store.authenticate(token) !== deviceId) { socket.close(4001, 'device_revoked'); return; }
      if (socket.bufferedAmount > 1000000) { socket.close(4009, 'resync_required'); return; }
      socket.send(JSON.stringify(value));
    };
    const listener = (changed: string) => { if (changed === deviceId) send(assistant.offers(deviceId)); };
    assistant.events.on('change', listener);
    if (request.query.after !== undefined) send({ type: 'assistant.replay', events: coordinator.store.assistant.events(deviceId, request.query.after) });
    send(assistant.offers(deviceId));
    const keepalive = setInterval(() => {
      if (coordinator.store.authenticate(token) !== deviceId) socket.close(4001, 'device_revoked');
      else if (socket.readyState === 1) socket.ping();
    }, 15000);
    keepalive.unref();
    socket.on('error', () => {});
    socket.on('close', () => { clearInterval(keepalive); assistant.events.off('change', listener); });
  });
}
