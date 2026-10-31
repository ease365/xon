import { createServer, type Server } from 'node:http';
import { once } from 'node:events';
import { randomBytes, timingSafeEqual } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import type { AgentEvent, Decision, ToolRequest } from '../../domain/types.js';
import { permissionKey, permissionOptions } from './permissions.js';
import { ModelTelemetry } from './telemetry.js';

export class ClaudePermissionBridge {
  private token = randomBytes(32).toString('base64url');
  private telemetry = new ModelTelemetry();
  private server: Server;
  private port?: number;
  private closed = false;
  private metadata = new Map<string, { suggestions: unknown; at: number }>();
  private calls = new Map<string, string[]>();
  private waiting = new Map<string, Set<(suggestions: unknown) => void>>();
  constructor(onEvent: (event: AgentEvent) => void, onInteraction: (request: ToolRequest) => Promise<Decision>, active = () => true, telemetryScope: (at: unknown) => string | undefined = () => 'default') {
    this.server = createServer(async (req, res) => {
      const authorization = Buffer.from(req.headers.authorization ?? '');
      const expected = Buffer.from(`Bearer ${this.token}`);
      if (req.method !== 'POST' || !['/', '/telemetry'].includes(req.url ?? '') || authorization.length !== expected.length || !timingSafeEqual(authorization, expected)) {
        res.writeHead(401).end(); return;
      }
      try {
        let body = '';
        for await (const chunk of req) {
          body += chunk;
          if (Buffer.byteLength(body) > (req.url === '/telemetry' ? 16_000_000 : 1_000_000)) throw new Error('too_large');
        }
        if (this.closed) throw new Error('bridge_closed');
        const input = JSON.parse(body);
        if (req.url === '/telemetry') {
          for (const event of this.telemetry.consume(input, telemetryScope)) onEvent(event);
          res.writeHead(200, { 'content-type': 'application/json' }).end('{}'); return;
        }
        if (!active()) throw new Error('turn_ended');
        if (!['Read', 'Glob', 'Grep', 'Write', 'Edit', 'Bash', 'AskUserQuestion'].includes(input.tool_name) || !input.tool_input || typeof input.tool_input !== 'object' || Array.isArray(input.tool_input)) throw new Error('invalid_hook');
        const key = permissionKey(input.tool_name, input.tool_input);
        if (input.hook_event_name === 'PreToolUse' && input.tool_name !== 'AskUserQuestion') {
          if (typeof input.tool_use_id !== 'string') throw new Error('invalid_hook');
          if (this.calls.size >= 100 && !this.calls.has(key)) this.calls.delete(this.calls.keys().next().value!);
          const ids = this.calls.get(key) ?? [];
          ids.push(input.tool_use_id);
          if (ids.length > 32) ids.shift();
          this.calls.set(key, ids);
          res.writeHead(200, { 'content-type': 'application/json' }).end('{}'); return;
        }
        if (input.hook_event_name === 'PermissionRequest') {
          // Metadata only. The MCP permission server is the single decision maker.
          const callbacks = this.waiting.get(key);
          if (callbacks?.size) for (const resolve of [...callbacks]) resolve(input.permission_suggestions);
          else {
            if (this.metadata.size >= 100) this.metadata.delete(this.metadata.keys().next().value!);
            this.metadata.set(key, { suggestions: input.permission_suggestions, at: Date.now() });
          }
          res.writeHead(200, { 'content-type': 'application/json' }).end('{}'); return;
        }
        const question = input.hook_event_name === 'PreToolUse' && input.tool_name === 'AskUserQuestion' && typeof input.tool_use_id === 'string';
        if (!question && input.hook_event_name !== 'XonPermissionPrompt') throw new Error('invalid_hook');
        const toolUseId = question ? input.tool_use_id : this.calls.get(key)?.shift();
        if (!toolUseId) throw new Error('permission_context_missing');
        if (!this.calls.get(key)?.length) this.calls.delete(key);
        let suggestions: unknown;
        if (!question) {
          const entry = this.metadata.get(key); this.metadata.delete(key);
          if (entry && Date.now() - entry.at < 5000) suggestions = entry.suggestions;
          else suggestions = await new Promise(resolve => {
            const callbacks = this.waiting.get(key) ?? new Set();
            const finish = (value: unknown) => { clearTimeout(timer); callbacks.delete(finish); if (!callbacks.size) this.waiting.delete(key); resolve(value); };
            const timer = setTimeout(() => finish(undefined), 500);
            callbacks.add(finish); this.waiting.set(key, callbacks);
          });
        }
        if (this.closed || !active()) throw new Error('bridge_closed');
        const options = question ? [] : permissionOptions(input.tool_name, input.tool_input, suggestions);
        const decision = await onInteraction({ toolUseId, toolName: input.tool_name, input: input.tool_input, ...(options.length ? { permissionOptions: options } : {}) });
        if (!question) {
          const option = options.find(option => option.id === decision.remember);
          res.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify({
            behavior: decision.allow ? 'allow' : 'deny',
            ...(decision.allow ? { updatedInput: input.tool_name === 'AskUserQuestion' ? { ...input.tool_input, answers: decision.answers } : input.tool_input,
              ...(option ? { updatedPermissions: [{ type: 'addRules', rules: option.rules, behavior: 'allow', destination: 'session' }] } : {}),
            } : { message: 'User denied or request expired in Xon. Do not retry or use a workaround.' }),
          })); return;
        }
        const updatedInput = input.tool_name === 'AskUserQuestion' && decision.allow ? { ...input.tool_input, answers: decision.answers } : undefined;
        res.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify({ hookSpecificOutput: {
          hookEventName: 'PreToolUse', permissionDecision: decision.allow ? 'allow' : 'deny',
          permissionDecisionReason: decision.allow ? 'User approved in Xon' : 'User denied or request expired in Xon. Do not retry or use a workaround.',
          ...(updatedInput ? { updatedInput } : {}),
        } }));
      } catch { if (!res.headersSent) res.writeHead(503).end(); }
    });
  }
  async listen() {
    try {
      this.server.requestTimeout = 160000;
      this.server.listen(0, '127.0.0.1');
      await once(this.server, 'listening');
      const address = this.server.address();
      if (!address || typeof address === 'string') throw new Error('bridge_unavailable');
      this.port = address.port;
    } catch (error) { this.close(); throw error; }
  }
  settings() {
    const hook = {
      type: 'command', command: process.execPath, args: [fileURLToPath(new URL('./hook-client.mjs', import.meta.url))], timeout: 155, onFailure: 'block',
    };
    return { hooks: {
      PreToolUse: [{ matcher: 'Read|Glob|Grep|Write|Edit|Bash|AskUserQuestion', hooks: [hook] }],
      PermissionRequest: [{ matcher: 'Read|Glob|Grep|Write|Edit|Bash', hooks: [hook] }],
    } };
  }
  mcpConfig() {
    return { mcpServers: { xon: { command: process.execPath, args: [fileURLToPath(new URL('./permission-server.mjs', import.meta.url))] } } };
  }
  environment(): NodeJS.ProcessEnv {
    return {
      XON_HOOK_URL: `http://127.0.0.1:${this.port}/`, XON_HOOK_TOKEN: this.token,
      // Native API bodies stay on the authenticated loopback bridge. The CLI
      // redacts extended thinking; its visible thinking stream stays separate.
      CLAUDE_CODE_ENABLE_TELEMETRY: '1', OTEL_LOG_RAW_API_BODIES: '1',
      OTEL_LOGS_EXPORTER: 'otlp', OTEL_METRICS_EXPORTER: 'none', OTEL_TRACES_EXPORTER: 'none',
      CLAUDE_CODE_ENHANCED_TELEMETRY_BETA: '0', ENABLE_ENHANCED_TELEMETRY_BETA: '0', BETA_TRACING_ENDPOINT: '',
      OTEL_EXPORTER_OTLP_HEADERS: '',
      OTEL_EXPORTER_OTLP_LOGS_PROTOCOL: 'http/json',
      OTEL_EXPORTER_OTLP_LOGS_ENDPOINT: `http://127.0.0.1:${this.port}/telemetry`,
      OTEL_EXPORTER_OTLP_LOGS_HEADERS: `Authorization=Bearer ${this.token}`,
      OTEL_LOGS_EXPORT_INTERVAL: '1000',
    };
  }
  completeTool(toolUseId: unknown) {
    for (const [key, ids] of this.calls) {
      const remaining = ids.filter(id => id !== toolUseId);
      if (remaining.length) this.calls.set(key, remaining); else this.calls.delete(key);
    }
  }
  startTurn(scopes: ReadonlySet<string>) {
    for (const callbacks of this.waiting.values()) for (const finish of [...callbacks]) finish(undefined);
    this.waiting.clear(); this.metadata.clear(); this.calls.clear();
    this.telemetry.retain(scopes);
  }
  close() {
    this.closed = true;
    // Release metadata waiters before closing; resumed handlers cannot ask anew.
    for (const callbacks of this.waiting.values()) for (const finish of [...callbacks]) finish(undefined);
    this.waiting.clear(); this.metadata.clear(); this.calls.clear();
    this.server.closeAllConnections(); this.server.close();
  }
}
