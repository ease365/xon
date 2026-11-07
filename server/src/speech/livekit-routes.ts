import type { FastifyInstance } from 'fastify';
import WebSocket from 'ws';
import { DomainError } from '../domain/types.js';
import type { LiveKitService } from './livekit-config.js';

export function registerLiveKit(app: FastifyInstance, voice: LiveKitService) {
  app.post<{ Body: { id: string; conversationId: string; xonNarration?: boolean; assistantSessionId?: string; callId?: string } }>('/v1/voice/sessions', { schema: { body: {
    type: 'object', additionalProperties: false, required: ['id', 'conversationId'], properties: {
      id: { type: 'string', pattern: '^[a-f0-9]{32}$' }, conversationId: { type: 'string', format: 'uuid' },xonNarration:{type:'boolean'}, assistantSessionId: { type: 'string', format: 'uuid' }, callId: { type: 'string', format: 'uuid' },
    },
  } } }, request => voice.create(request.body.id, request.body.conversationId, request.deviceId, request.headers.authorization!.slice(7),request.body.xonNarration,request.body.assistantSessionId,request.body.callId));
  app.delete<{ Params: { id: string } }>('/v1/voice/sessions/:id', async request => { await voice.close(request.params.id, request.deviceId); return { closed: true }; });
  app.post<{ Params: { id: string }; Body: { type: string; speechId?: string; turnId?: string; text?: string; runId?: string; purpose?: string } }>('/v1/voice/sessions/:id/control', { schema: { body: {
    type: 'object', additionalProperties: false, required: ['type'], properties: {
      type: { enum: ['ack', 'sync', 'skip', 'stop', 'finish', 'speak'] }, speechId: { type: 'string', maxLength: 80 }, turnId: { type: 'string', format: 'uuid' },
      text: { type: 'string', maxLength: 1200 }, runId: { type: 'string', format: 'uuid' }, purpose: { enum: ['reply', 'question', 'approval', 'status'] },
    },
  } } }, request => voice.control(request.params.id, request.deviceId, request.body));

  // Only signaling is proxied. The LiveKit API/admin endpoints remain loopback-only.
  app.route<{ Params: { '*': string } }>({ method: 'GET', url: '/v1/livekit/*',
    handler: async (request, reply) => {
      if (!voice.config || request.params['*'] !== 'rtc/validate') throw new DomainError('not_found', 404);
      const response = await fetch(voice.config.url.replace(/^ws/, 'http') + request.raw.url!.slice('/v1/livekit'.length), { headers: request.headers.authorization ? { Authorization: request.headers.authorization } : {}, redirect: 'error', signal: AbortSignal.timeout(5000) });
      reply.code(response.status).type('text/plain');
      return response.ok ? 'ok' : 'livekit_unavailable';
    },
    wsHandler: (socket, request) => {
      if (!voice.config || request.params['*'] !== 'rtc') { socket.close(1008); return; }
      const upstream = new WebSocket(voice.config.url + request.raw.url!.slice('/v1/livekit'.length), { headers: request.headers.authorization ? { Authorization: request.headers.authorization } : {}, handshakeTimeout: 10000, maxPayload: 1000000 });
      const waiting: { data: Buffer; binary: boolean }[] = []; let size = 0;
      const stop = () => { upstream.terminate(); socket.close(); };
      socket.on('message', (data, binary) => {
        if (upstream.bufferedAmount > 1000000) { stop(); return; }
        if (upstream.readyState === WebSocket.OPEN) upstream.send(data, { binary });
        else { size += data.toString().length; if (size > 64000) stop(); else waiting.push({ data: Buffer.from(data as Buffer), binary }); }
      });
      upstream.once('open', () => { for (const item of waiting) upstream.send(item.data, { binary: item.binary }); waiting.length = 0; });
      upstream.on('message', (data, binary) => { if (socket.readyState === WebSocket.OPEN && socket.bufferedAmount < 1000000) socket.send(data, { binary }); else stop(); });
      upstream.on('error', stop); upstream.on('close', () => socket.close());
      socket.on('error', stop); socket.on('close', () => upstream.terminate());
    },
  });
  app.addHook('preClose', () => voice.shutdown());
}
