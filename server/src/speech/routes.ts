import type { FastifyInstance } from 'fastify';
import type { Coordinator } from '../domain/coordinator.js';
import { DomainError } from '../domain/types.js';
import { recordingSeconds, pcmBytesPerSecond, type SpeechProvider, type Recognition } from './volcengine.js';

export function registerSpeech(app: FastifyInstance, coordinator: Coordinator, provider: SpeechProvider) {
  let busy = false;
  const controllers = new Set<AbortController>();
  app.post<{ Body: { text: string } }>('/v1/speech/synthesize', {
    schema: { body: { type: 'object', required: ['text'], additionalProperties: false, properties: {
      text: { type: 'string', minLength: 1, maxLength: 1200 },
    } } },
  }, async (request, reply) => {
    if (!provider.configured) throw new DomainError('speech_not_configured', 503);
    if (!request.body.text.trim()) throw new DomainError('empty_message');
    if (busy) throw new DomainError('speech_busy', 409);
    busy = true;
    const controller = new AbortController();
    controllers.add(controller);
    const abort = () => { if (!reply.raw.writableEnded) controller.abort(); };
    reply.raw.on('close', abort);
    const timeout = setTimeout(() => controller.abort(), 45000);
    try {
      const audio = await provider.synthesize(request.body.text, controller.signal);
      if (!coordinator.store.authenticate(request.headers.authorization!.slice(7))) throw new DomainError('unauthorized', 401);
      return { audio: audio.toString('base64'), mimeType: 'audio/mpeg' };
    } finally {
      clearTimeout(timeout); reply.raw.off('close', abort);
      controllers.delete(controller); busy = false;
    }
  });
  app.get('/v1/speech/recognize', { websocket: true }, (socket, request) => {
    const reject = (error: string) => {
      socket.send(JSON.stringify({ type: 'error', error })); socket.close(1008, error);
    };
    if (!provider.configured) { reject('speech_not_configured'); return; }
    if (busy) { reject('speech_busy'); return; }
    busy = true;
    let session: Recognition | undefined, ready = false, finishing = false, closed = false, bytes = 0;
    let pending = Buffer.alloc(0), finalTimer: NodeJS.Timeout | undefined;
    const token = request.headers.authorization!.slice(7);
    const cleanup = () => {
      if (closed) return;
      closed = true; busy = false;
      clearTimeout(deadline); clearTimeout(finalTimer); clearInterval(authTimer);
      session?.close();
    };
    const fail = (error: string) => {
      if (closed) return;
      if (socket.readyState === 1) reject(error);
      cleanup();
    };
    const deadline = setTimeout(() => fail('speech_timeout'), (recordingSeconds + 15) * 1000);
    const authTimer = setInterval(() => {
      if (!coordinator.store.authenticate(token)) fail('unauthorized');
    }, 1000);
    socket.on('close', cleanup);
    socket.on('error', cleanup);
    socket.on('message', (data, binary) => {
      if (closed) return;
      if (!coordinator.store.authenticate(token)) { fail('unauthorized'); return; }
      try {
        if (!ready || finishing) throw new Error();
        if (binary) {
          const chunk = Buffer.from(data as Buffer);
          bytes += chunk.length;
          if (bytes > recordingSeconds * pcmBytesPerSecond || !chunk.length || chunk.length % 2) { fail('speech_audio_limit'); return; }
          pending = Buffer.concat([pending, chunk]);
          while (pending.length >= 6400) { session!.write(pending.subarray(0, 6400)); pending = pending.subarray(6400); }
        } else {
          if (data.toString().length > 128 || JSON.parse(data.toString()).type !== 'finish') throw new Error();
          if (!bytes) { fail('speech_empty_audio'); return; }
          finishing = true;
          if (pending.length) session!.write(pending);
          pending = Buffer.alloc(0);
          session!.finish();
          finalTimer = setTimeout(() => fail('speech_timeout'), 12000);
        }
      } catch { fail('speech_protocol_error'); }
    });
    try {
      session = provider.recognize((text, final) => {
        if (closed) return;
        if (socket.readyState !== 1 || socket.bufferedAmount > 128000) { cleanup(); socket.close(); return; }
        if (!coordinator.store.authenticate(token)) { fail('unauthorized'); return; }
        if (text || final) socket.send(JSON.stringify({ type: final ? 'final' : 'partial', text }));
        if (final) { cleanup(); socket.close(1000); }
      }, error => fail(error.code));
      void session.ready.then(() => {
        if (closed) return;
        ready = true;
        socket.send(JSON.stringify({ type: 'ready', sampleRate: 16000, maxSeconds: recordingSeconds }));
      }).catch(() => fail('speech_provider_failed'));
    } catch { fail('speech_provider_failed'); }
  });
  app.addHook('preClose', async () => { for (const controller of controllers) controller.abort(); });
}
