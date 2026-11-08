import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { tmpdir } from 'node:os';
import { validModel, type ProviderModel } from '../../domain/types.js';



// The SDK's supportedModels() reads this initialize response. No user prompt,
// model inference, workspace tools or session persistence are needed.
export function queryClaudeModels(binary: string, timeoutMs = 20000): Promise<ProviderModel[]> {
  return new Promise((resolve, reject) => {
    const env = { ...process.env };
    if (env.ANTHROPIC_BASE_URL) {
      env.CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY ??= '1';
    }
    const child = spawn(binary, ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose',
      '--setting-sources', '', '--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}', '--tools', '', '--no-session-persistence'],
    { cwd: tmpdir(), env, detached: true, stdio: ['pipe', 'pipe', 'pipe'] });
    const id = randomUUID();
    let buffer = '', settled = false;
    const stop = (signal: NodeJS.Signals) => {
      if (child.pid && child.exitCode === null && child.signalCode === null) {
        try { process.kill(-child.pid, signal); } catch { /* Process already exited. */ }
      }
    };
    const finish = (models?: ProviderModel[], code = 'models_unavailable') => {
      if (settled) return;
      settled = true; clearTimeout(timer);
      child.stdin.end(); stop('SIGTERM');
      killTimer = setTimeout(() => stop('SIGKILL'), 2000); killTimer.unref();
      if (models) resolve(models); else reject(new Error(code));
    };
    let killTimer: NodeJS.Timeout | undefined;
    const timer = setTimeout(() => finish(undefined, 'models_timeout'), timeoutMs);
    child.stdin.on('error', () => {});
    child.stderr.resume(); // Never forward stderr or initialize account metadata.
    child.on('error', () => finish());
    child.on('close', () => { finish(); clearTimeout(killTimer); });
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk: string) => {
      if (settled) return;
      buffer += chunk;
      if (Buffer.byteLength(buffer) > 1_000_000) { finish(); return; }
      let end;
      while (!settled && (end = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, end); buffer = buffer.slice(end + 1);
        if (!line.trim()) continue;
        try {
          const value = JSON.parse(line);
          if (value.type !== 'control_response' || value.response?.request_id !== id) continue;
          if (value.response.subtype !== 'success' || !Array.isArray(value.response.response?.models)) { finish(); return; }
          const seen = new Set<string>();
          const models: ProviderModel[] = [];
          for (const entry of value.response.response.models.slice(0, 100)) {
            if (!validModel(entry?.value) || seen.has(entry.value) || typeof entry.displayName !== 'string') continue;
            seen.add(entry.value);
            models.push({ value: entry.value, displayName: entry.displayName.slice(0, 160),
              description: typeof entry.description === 'string' ? entry.description.slice(0, 1000) : '',
              ...(validModel(entry.resolvedModel) ? { resolvedModel: entry.resolvedModel } : {}) });
          }
          finish(models.length ? models : undefined);
        } catch { finish(); }
      }
    });
    child.stdin.write(JSON.stringify({ type: 'control_request', request_id: id, request: { subtype: 'initialize' } }) + '\n');
  });
}
