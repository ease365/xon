import { randomUUID } from 'node:crypto';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { ReadableStream } from 'node:stream/web';
import { initializeLogger, voice } from '@livekit/agents';
import { VAD } from '@livekit/agents-plugin-silero';
import { Room, RoomEvent } from '@livekit/rtc-node';
import { AccessToken, RoomServiceClient, TokenVerifier, TrackSource } from 'livekit-server-sdk';
import type { Coordinator } from '../domain/coordinator.js';
import type { AssistantSession } from '../domain/assistant.js';
import { DomainError } from '../domain/types.js';
import type { SpeechProvider } from './volcengine.js';
import { LiveKitSTT, LiveKitTTS, compatibleVAD } from './livekit-speech.js';
import type { LiveKitConfig } from './livekit-config.js';
export { liveKitConfig } from './livekit-config.js';
export type { LiveKitConfig } from './livekit-config.js';
type Session = {
  id: string; conversationId: string; deviceId: string; authToken: string;
  roomName: string; phone: string; token: string; room: Room; agent: voice.AgentSession; xonNarration: boolean;
  startupMs: Record<string, number>;
  assistant?: AssistantSession; callId?: string; assistantConnected?: boolean;
  timer?: NodeJS.Timeout; authTimer?: NodeJS.Timeout; speechId?: string; narrationRunId?: string; closed: boolean; turns: Map<string, string>;
};
type RoomCreation = { id: string; cancelled: boolean; session?: Session };
class BridgeAgent extends voice.Agent {
  constructor(private transcript: (text: string) => void) { super({ instructions: '' }); }
  override async onUserTurnCompleted(_context: unknown, message: { textContent?: string }) {
    const text = message.textContent?.trim();
    if (text) this.transcript(text);
  }
  override async llmNode() { return null; }
}

export class LiveKitVoice {
  private sessions = new Map<string, Session>();
  private creating = new Map<string, RoomCreation>();
  private stopped = false;
  constructor(readonly config: LiveKitConfig | undefined, private coordinator: Coordinator, private speech: SpeechProvider) {
    // rtc-node has a separate logger. Never log native events or credentials.
    const require = createRequire(import.meta.url);
    require(join(dirname(require.resolve('@livekit/rtc-node')), 'log.cjs')).log.level = 'silent';
    delete process.env.LIVEKIT_DEBUG_LOG_ROOM_EVENTS;
  }
  get configured() { return !!this.config && this.speech.configured; }
  async available() {
    if (!this.configured || this.stopped) return false;
    try { return (await fetch(this.config!.url.replace(/^ws/, 'http'), { signal: AbortSignal.timeout(700) })).ok; } catch { return false; }
  }
  private client() { const c = this.config!; return new RoomServiceClient(c.url.replace(/^ws/, 'http'), c.apiKey, c.apiSecret); }
  private async token(roomName: string, identity: string) {
    const c = this.config!;
    const token = new AccessToken(c.apiKey, c.apiSecret, { identity, ttl: '5m' });
    token.addGrant({ roomJoin: true, room: roomName, canPublish: true, canPublishSources: [TrackSource.MICROPHONE], canSubscribe: true, canPublishData: identity.startsWith('agent-'), canUpdateOwnMetadata: false });
    return token.toJwt();
  }
  async create(id: string, conversationId: string, deviceId: string, authToken: string, xonNarration = false, assistantSessionId?: string, callId?: string) {
    const startupMs: Record<string, number> = {};
    const started = performance.now();
    let previous = started;
    const mark = (phase: string) => {
      const now = performance.now();
      startupMs[phase] = Math.round(now - previous);
      previous = now;
    };
    if (this.creating.has(deviceId)) throw new DomainError('speech_busy', 409);
    if ([...this.creating.values()].some(creation => creation.id === id)) throw new DomainError('voice_session_conflict', 409);
    const creation: RoomCreation = { id, cancelled: false };
    this.creating.set(deviceId, creation);
    const check = () => {
      if (this.stopped) throw new DomainError('host_stopping', 503);
      if (creation.cancelled || creation.session?.closed) throw new DomainError('voice_session_not_found', 404);
    };
    try {
      const available = await this.available();
      check();
      if (!available) throw new DomainError('livekit_unavailable', 503);
      mark('availability');
      const existing = this.sessions.get(id);
      if (existing) {
        if (existing.deviceId !== deviceId || existing.conversationId !== conversationId || existing.xonNarration !== xonNarration || existing.assistant?.id !== assistantSessionId || existing.callId !== callId) throw new DomainError('voice_session_conflict', 409);
        return this.response(existing);
      }
      const conversation = this.coordinator.store.conversation(conversationId);
      const assistant = assistantSessionId ? this.coordinator.assistant.validateSession(assistantSessionId, conversationId, deviceId) : undefined;
      if (callId) {
        if (!assistant) throw new DomainError('invalid_request');
        this.coordinator.assistant.validateCall(callId, assistant);
      }
      if (assistant && (xonNarration || !this.coordinator.assistant.available(conversationId))) throw new DomainError('assistant_unavailable', 503);
      if (xonNarration && (!this.speech.streamSynthesize || !this.coordinator.narration.available(conversation.provider))) throw new DomainError('narration_unavailable',503);
      this.coordinator.workspace(conversation.workspaceId, conversation.provider);
      for (const s of this.sessions.values()) if (s.deviceId === deviceId) await this.closeSession(s.id, deviceId);
      check();
      mark('previous_room');
      initializeLogger({ pretty: false, level: 'silent' });
      // Keep closed VAD streams and their audio buffers out of future sessions.
      const detector = compatibleVAD(await VAD.load({ minSpeechDuration: 500, minSilenceDuration: 1200, prefixPaddingDuration: 300, maxBufferedSpeech: 60000 }));
      mark('vad');
      check();
      const roomName = `xon-${id}`, phone = `phone-${id}`;
      const client = this.client();
      try {
        await client.createRoom({ name: roomName, maxParticipants: 2, emptyTimeout: 20, departureTimeout: 10 });
        check();
        mark('create_room');
        const token = await this.token(roomName, phone);
        check();
        const room = new Room();
        const agent = new voice.AgentSession({
          vad: detector, stt: new LiveKitSTT(this.speech, detector, () => { const current = this.sessions.get(id); if (current) void this.send(current, { type: 'speech.empty' }); }), tts: new LiveKitTTS(this.speech,xonNarration),
          turnHandling: { turnDetection: 'stt', endpointing: { minDelay: 0, maxDelay: 0 },
            interruption: { mode: 'vad', minDuration: 500, falseInterruptionTimeout: 2000, resumeFalseInterruption: true },
            preemptiveGeneration: { enabled: false } },
        });
        const s: Session = { id, conversationId, deviceId, authToken, roomName, phone, token, room, agent, closed: false, turns: new Map(),xonNarration,assistant,callId,startupMs };
        creation.session = s;
        this.sessions.set(id, s);
        s.authTimer = setInterval(() => { if (this.coordinator.store.authenticate(authToken) !== deviceId) void this.closeSession(id, deviceId); }, 1000);
        s.timer = setTimeout(() => { void this.closeSession(id, deviceId); }, 30000);
        room.on(RoomEvent.ParticipantConnected, p => { if (p.identity === phone) clearTimeout(s.timer); });
        room.on(RoomEvent.ParticipantDisconnected, p => { if (p.identity === phone) void this.closeSession(id, deviceId); });
        room.on(RoomEvent.Disconnected, () => { void this.closeSession(id, deviceId); });
        agent.on(voice.AgentSessionEventTypes.Error, () => { this.coordinator.narration.failSession(s.id); void this.send(s, { type: 'error', error: 'speech_provider_failed' }); void this.closeSession(id, deviceId); });
        agent.on(voice.AgentSessionEventTypes.UserInputTranscribed, e => { if (!e.isFinal) void this.send(s, { type: 'partial', text: e.transcript }); });
        agent.on(voice.AgentSessionEventTypes.UserStateChanged, e => { if (e.newState === 'speaking') void this.send(s, { type: 'speech.start' }); });
        agent.on(voice.AgentSessionEventTypes.AgentStateChanged, e => {
          if (e.newState === 'speaking' && s.speechId) void this.send(s, { type: 'playing', speechId: s.speechId });
          if (e.newState === 'speaking' && s.narrationRunId) void this.send(s,{type:'narration.playing',runId:s.narrationRunId});
        });
        const agentToken = await this.token(roomName, `agent-${id}`);
        check();
        await room.connect(this.config!.url, agentToken, { autoSubscribe: true, dynacast: false });
        check();
        mark('agent_join');
        await agent.start({ room, record: false, inputOptions: { participantIdentity: phone, textEnabled: false }, outputOptions: { transcriptionEnabled: false },
          agent: new BridgeAgent(text => {
            if (s.closed || this.coordinator.store.authenticate(s.authToken) !== s.deviceId) return;
            const turnId = randomUUID();
            if (s.assistant) {
              try {
                this.coordinator.assistant.receive(s.assistant, turnId, text, s.id);
                void this.send(s, { type: 'assistant.received', turnId, text });
              } catch {
                void this.send(s, { type: 'assistant.turn', turnId, status: 'failed' });
              }
              return;
            }
            this.coordinator.narration.utterance(s.id);
            s.turns.set(turnId, text);
            if (s.turns.size > 8) { void this.closeSession(id, deviceId); return; }
            void this.send(s, { type: 'final', turnId, text });
          }),
        });
        check();
        mark('agent_start');
        if (xonNarration) {
          this.coordinator.narration.connect(id,{
            conversationId,deviceId,
            stop:() => { s.agent.interrupt(); },
            notice:event => {
              if (event.type === 'narration.start') s.narrationRunId = String(event.runId);
              if (event.type === 'narration.done' && event.runId === s.narrationRunId) s.narrationRunId = undefined;
              void this.send(s,event);
            },
            speak:async (text,speechId,signal) => {
              if (signal.aborted || s.closed) return;
              s.speechId = speechId;
              const stream = new ReadableStream<string>({ async start(controller) {
                try { for await (const delta of text) { if (signal.aborted) break; controller.enqueue(delta); } controller.close(); }
                catch(error) { try { controller.error(error); } catch { /* Already cancelled. */ } }
              }});
              const handle = s.agent.say(stream,{allowInterruptions:true,addToChatCtx:false});
              const abort = () => { handle.interrupt(true); };
              signal.addEventListener('abort',abort,{once:true});
              if (signal.aborted) abort();
              try {
                await handle.waitForPlayout();
                if (handle.exception()) throw new Error('speech_provider_failed');
              } finally { signal.removeEventListener('abort',abort); }
            },
          });
        }
        startupMs.total = Math.round(performance.now() - started);
        return this.response(s);
      } catch (error) {
        if (creation.session) await this.closeSession(id, deviceId);
        else await client.deleteRoom(roomName).catch(() => {});
        if (error instanceof DomainError) throw error;
        throw new DomainError('livekit_unavailable', 503);
      }
    } finally { this.creating.delete(deviceId); }
  }
  private response(s: Session) { return { id: s.id, token: s.token, path: '/v1/livekit', startupMs: s.startupMs, xonNarration:s.xonNarration, ...(s.assistant ? { assistant: true } : {}), narrationBusy:this.coordinator.narration.busy(s.id), pending: [...s.turns].map(([turnId, text]) => ({ type: 'final', turnId, text })) }; }
  private owned(id: string, deviceId: string) {
    const s = this.sessions.get(id);
    if (!s || s.closed || s.deviceId !== deviceId || this.coordinator.store.authenticate(s.authToken) !== deviceId) throw new DomainError('voice_session_not_found', 404);
    return s;
  }
  async admit(token: string) {
    if (!this.config) return false;
    try {
      const claim = await new TokenVerifier(this.config.apiKey, this.config.apiSecret).verify(token);
      const s = [...this.sessions.values()].find(s => s.phone === claim.sub && s.roomName === claim.video?.room);
      return !!s && !s.closed && this.coordinator.store.authenticate(s.authToken) === s.deviceId;
    } catch { return false; }
  }
  private async send(s: Session, event: Record<string, unknown>) {
    if (s.closed) return;
    if (this.coordinator.store.authenticate(s.authToken) !== s.deviceId) { await this.closeSession(s.id, s.deviceId); return; }
    try { await s.room.localParticipant?.publishData(Buffer.from(JSON.stringify(event)), { reliable: true, topic: 'xon.voice', destination_identities: [s.phone] }); } catch { await this.closeSession(s.id, s.deviceId); }
  }
  async control(id: string, deviceId: string, body: { type: string; speechId?: string; turnId?: string; text?: string; runId?: string; purpose?: string }) {
    const s = this.owned(id, deviceId);
    if (body.type === 'ack') { if (body.turnId) s.turns.delete(body.turnId); }
    else if (body.type === 'sync') {
      if (s.assistant && !s.assistantConnected) {
        if (s.callId) this.coordinator.assistant.validateCall(s.callId, s.assistant);
        s.assistantConnected = true;
        this.coordinator.assistant.connect(s.id, s.assistant, {
          notice: event => { void this.send(s, event); },
          speak: text => this.speakAssistant(s, text),
        }, s.callId);
      }
      return { pending: this.response(s).pending,narrationBusy:this.coordinator.narration.busy(s.id) };
    }
    else if (body.type === 'skip') { this.coordinator.narration.skip(s.id); s.agent.interrupt(); }
    else if (body.type === 'stop') { if (!body.speechId || body.speechId === s.speechId) s.agent.interrupt(); }
    else if (body.type === 'finish') s.agent.commitUserTurn();
    else if (body.type === 'speak') {
      if (!body.text?.trim() || !body.speechId) throw new DomainError('invalid_request');
      if (body.purpose === 'reply') {
        const run = body.runId ? this.coordinator.store.run(body.runId) : undefined;
        if (!run || run.conversationId !== s.conversationId || run.status !== 'completed') throw new DomainError('voice_reply_not_completed', 409);
      }
      s.agent.interrupt();
      s.speechId = body.speechId;
      const handle = s.agent.say(body.text, { allowInterruptions: true, addToChatCtx: false });
      void handle.waitForPlayout().then(() => this.send(s, { type: 'speech.done', speechId: body.speechId, completed: !handle.interrupted }), () => this.send(s, { type: 'error', error: 'speech_provider_failed' }));
    } else throw new DomainError('invalid_request');
    return { accepted: true };
  }
  private async speakAssistant(s: Session, text: string) {
    if (s.closed) return false;
    const speechId = randomUUID();
    s.speechId = speechId;
    void this.send(s, { type: 'assistant.reply', speechId, text });
    let completed = false;
    try {
      const handle = s.agent.say(text, { allowInterruptions: true, addToChatCtx: false });
      await handle.waitForPlayout();
      completed = !s.closed && !handle.interrupted && !handle.exception();
    } catch { /* Keep the reply in assistant records on playback failure. */ }
    void this.send(s, { type: 'speech.done', speechId, completed });
    return completed;
  }
  async close(id: string, deviceId: string) {
    const creation = this.creating.get(deviceId);
    if (creation?.id === id) {
      creation.cancelled = true;
      // Let the creation own cleanup if a native operation is still pending.
      if (creation.session || !this.sessions.has(id)) return;
    }
    await this.closeSession(id, deviceId);
  }
  private async closeSession(id: string, deviceId: string) {
    const s = this.sessions.get(id);
    if (!s) return;
    if (s.deviceId !== deviceId) throw new DomainError('voice_session_not_found', 404);
    if (s.closed) return;
    this.coordinator.narration.disconnect(s.id);
    this.coordinator.assistant.disconnect(s.id);
    s.closed = true; this.sessions.delete(id); clearTimeout(s.timer); clearInterval(s.authTimer); s.turns.clear();
    await s.agent.close().catch(() => {});
    await s.room.disconnect().catch(() => {});
    await this.client().deleteRoom(s.roomName).catch(() => {});
  }
  async shutdown() { this.stopped = true; await Promise.all([...this.sessions.values()].map(s => this.closeSession(s.id, s.deviceId))); }
}
