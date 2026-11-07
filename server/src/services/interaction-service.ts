import { randomUUID } from 'node:crypto';
import { Store, hash } from '../storage/store.js';
import { canonical } from '../domain/canonical.js';
import { DomainError, activeStatuses } from '../domain/types.js';
import type { Decision, Interaction, Question, Run, ToolRequest } from '../domain/types.js';
import type { RunEventWriter } from './run-event-writer.js';

export class InteractionService {
  private stopping = false;
  private pending = new Map<string, { runId: string; resolve: (value: Decision) => void; timer: NodeJS.Timeout }>();
  constructor(private store: Store, private writer: RunEventWriter, private timeoutMs = 120000) {}
  request(run: Run, request: ToolRequest, deviceId: string): Promise<Decision> {
    const status = this.store.run(run.id).status;
    if (this.stopping || status === 'cancelling' || !activeStatuses.includes(status)) return Promise.resolve({ allow: false });
    const question = request.toolName === 'AskUserQuestion';
    if (question) {
      const questions = request.input.questions as Question[] | undefined;
      if (!Array.isArray(questions) || !questions.length || questions.some(q => typeof q.question !== 'string' || !Array.isArray(q.options))) return Promise.resolve({ allow: false });
    }
    const timeout = this.store.assistant.taskForRun(run.id) ? 600000 : this.timeoutMs;
    const interaction: Interaction = {
      ...request, id: randomUUID(), runId: run.id, conversationId: run.conversationId, deviceId,
      kind: question ? 'question' : 'approval', digest: hash(canonical(request)), status: 'pending', response: null,
      expiresAt: new Date(Date.now() + timeout).toISOString(),
    };
    return new Promise(resolve => {
      const timer = setTimeout(() => this.expire(interaction.id), timeout);
      this.pending.set(interaction.id, { runId: run.id, resolve, timer });
      const event = this.store.transaction(() => {
        this.store.saveInteraction(interaction);
        this.store.status(run.id, question ? 'waiting_input' : 'waiting_approval');
        return this.store.append(run.conversationId, run.id, { type: question ? 'question.requested' : 'approval.requested', payload: { interaction } });
      });
      this.writer.publish(event);
    });
  }
  respond(id: string, digest: string, decision: Decision, deviceId: string, afterResolve?: () => void) {
    const interaction = this.store.interaction(id);
    if (interaction.deviceId !== deviceId) throw new DomainError('interaction_device_mismatch', 403);
    if (interaction.digest !== digest) throw new DomainError('interaction_digest_mismatch', 409);
    if (interaction.status === 'resolved' && canonical(interaction.response) === canonical(decision)) return interaction;
    if (interaction.status !== 'pending' || !this.pending.has(id) || Date.parse(interaction.expiresAt) <= Date.now() || !activeStatuses.includes(this.store.run(interaction.runId).status) || this.store.run(interaction.runId).status === 'cancelling') throw new DomainError('interaction_expired', 409);
    if (decision.remember && (interaction.kind !== 'approval' || !decision.allow || !interaction.permissionOptions?.some(option => option.id === decision.remember))) throw new DomainError('invalid_permission_option');
    if (interaction.kind === 'question' && decision.allow) {
      const questions = interaction.input.questions as Question[];
      if (!decision.answers || Object.keys(decision.answers).length !== questions.length || questions.some(q => typeof decision.answers?.[q.question] !== 'string' || !decision.answers[q.question]!.trim() || decision.answers[q.question]!.length > 4000)) throw new DomainError('invalid_answers');
    } else if (decision.answers) throw new DomainError('unexpected_answers');
    interaction.status = 'resolved'; interaction.response = decision;
    this.resolve(interaction, decision, afterResolve);
    return interaction;
  }
  private resolve(interaction: Interaction, decision: Decision, afterResolve?: () => void) {
    const waiter = this.pending.get(interaction.id);
    if (!waiter) return;
    const event = this.store.transaction(() => {
      if (decision.remember) this.store.rememberPermission(interaction.conversationId, interaction.deviceId, interaction.permissionOptions!.find(option => option.id === decision.remember)!);
      this.store.saveInteraction(interaction);
      const status = this.store.run(interaction.runId).status;
      afterResolve?.();
      const remaining = [...this.pending].some(([id, value]) => id !== interaction.id && value.runId === interaction.runId);
      if (!remaining && (status === 'waiting_input' || status === 'waiting_approval')) this.store.status(interaction.runId, 'running');
      return this.store.append(interaction.conversationId, interaction.runId, { type: 'interaction.resolved', payload: { id: interaction.id, status: interaction.status, decision } });
    });
    clearTimeout(waiter.timer); this.pending.delete(interaction.id);
    this.writer.publish(event);
    waiter.resolve(decision);
  }
  private expire(id: string) {
    const interaction = this.store.interaction(id);
    interaction.status = 'expired';
    this.resolve(interaction, { allow: false });
  }
  expireRun(runId: string) {
    for (const [id, waiter] of this.pending) if (waiter.runId === runId) this.expire(id);
  }
  stop() { this.stopping = true; }
}
