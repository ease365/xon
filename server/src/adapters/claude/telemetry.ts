import type { AgentEvent } from '../../domain/types.js';

const sensitive = /^(authorization|proxy-authorization|x-api-key|api[_-]?key|access[_-]?token|refresh[_-]?token|signature|signature_delta|metadata)$/i;
const maxBody = 40_000;
// Only per-call content enters the private trace, never resource/account
// attributes, exporter headers or unrelated CLI telemetry.
export class ModelTelemetry {
  private scopes = new Map<string, { seen: Set<string>; bodyBudget: number }>();
  retain(scopes: ReadonlySet<string>) { for (const key of this.scopes.keys()) if (!scopes.has(key)) this.scopes.delete(key); }
  consume(input: unknown, scopeFor: (at: unknown) => string | undefined = () => 'default'): AgentEvent[] {
    const events: AgentEvent[] = [];
    const data = input as { resourceLogs?: { scopeLogs?: { logRecords?: unknown[] }[] }[] };
    if (!Array.isArray(data?.resourceLogs)) return events;
    for (const resource of data.resourceLogs) for (const scope of resource.scopeLogs ?? []) {
      if (!Array.isArray(scope.logRecords)) continue;
      for (const raw of scope.logRecords.slice(0, 2000)) {
        const record = raw as { body?: { stringValue?: string }; attributes?: { key: string; value?: { stringValue?: string; intValue?: string | number; boolValue?: boolean } }[] };
        const attrs: Record<string, unknown> = Object.fromEntries((record.attributes ?? []).map(a => [a.key, a.value?.stringValue ?? a.value?.intValue ?? a.value?.boolValue]));
        const name = record.body?.stringValue;
        const phase = name === 'claude_code.api_request_body' ? 'request' : name === 'claude_code.api_response_body' ? 'response' : name === 'claude_code.api_error' ? 'error' : undefined;
        if (!phase) continue;
        const scopeId = scopeFor(attrs['event.timestamp']);
        if (scopeId === undefined) continue;
        let scope = this.scopes.get(scopeId);
        if (!scope) { scope = { seen: new Set(), bodyBudget: 4_000_000 }; this.scopes.set(scopeId, scope); }
        const id = attrs.request_body_id;
        if (phase !== 'error' && (typeof id !== 'string' || !/^[\w-]{1,200}$/.test(id))) continue;
        const key = `${phase}:${phase === 'error' ? attrs['event.sequence'] : id}`;
        if (scope.seen.has(key) || scope.seen.size >= 2000) continue;
        scope.seen.add(key);
        const payload: Record<string, unknown> = { callId: phase === 'error' ? `error-${attrs['event.sequence']}` : id };
        for (const [from, to] of [['model', 'model'], ['request_id', 'requestId'], ['message.id', 'messageId'], ['query_source', 'source'], ['event.timestamp', 'at']] as const) {
          if (typeof attrs[from] === 'string') payload[to] = String(attrs[from]).slice(0, 200);
        }
        if (phase === 'error') {
          if (Number.isSafeInteger(Number(attrs.status_code))) payload.statusCode = Number(attrs.status_code);
          if (Number.isFinite(Number(attrs.duration_ms))) payload.durationMs = Number(attrs.duration_ms);
        } else {
          let body = typeof attrs.body === 'string' ? attrs.body : '';
          try {
            const value = JSON.parse(body);
            if (phase === 'response') {
              if (value.usage && typeof value.usage === 'object') payload.usage = Object.fromEntries(
                ['input_tokens', 'output_tokens', 'cache_read_input_tokens', 'cache_creation_input_tokens']
                  .filter(k => Number.isFinite(value.usage[k])).map(k => [k, value.usage[k]]));
              if (typeof value.stop_reason === 'string') payload.stopReason = value.stop_reason;
            }
            body = JSON.stringify(value, (k, v) => sensitive.test(k) ? '[已隐藏]' : v, 2);
          } catch {
            // Native inline bodies may already be truncated and invalid JSON.
            body = body.replace(/"(?:authorization|x-api-key|api[_-]?key|access[_-]?token|refresh[_-]?token|signature)"\s*:\s*"(?:\\.|[^"\\])*"/gi, '"凭据":"[已隐藏]"');
          }
          const limit = Math.min(maxBody, scope.bodyBudget);
          payload.body = body.slice(0, limit);
          payload.bodyTruncated = attrs.body_truncated === true || attrs.body_truncated === 'true' || body.length > limit;
          scope.bodyBudget -= Math.min(body.length, limit);
        }
        events.push({ type: `model.${phase}`, payload });
      }
    }
    return events;
  }
}
