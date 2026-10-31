// Claude calls this only when its native permissions require a decision.
// PermissionRequest hooks supply rule suggestions; this server alone asks Xon.
import { createInterface } from 'node:readline';

async function handle(request) {
  if (request.id === undefined) return;
  let result;
  switch (request.method) {
    case 'initialize':
      result = { protocolVersion: request.params.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: 'xon-permissions', version: '0.2.0' } }; break;
    case 'tools/list':
      result = { tools: [{ name: 'approve', description: 'Ask the paired Xon user for a tool permission decision.', inputSchema: { type: 'object', properties: { tool_name: { type: 'string' }, input: { type: 'object' } }, required: ['tool_name', 'input'] } }] }; break;
    case 'tools/call': {
      let decision = { behavior: 'deny', message: 'Xon permission bridge unavailable. Do not retry using another tool.' };
      try {
        if (request.params.name !== 'approve') throw new Error('invalid_tool');
        const { tool_name, input } = request.params.arguments;
        const response = await fetch(process.env.XON_HOOK_URL, {
          method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${process.env.XON_HOOK_TOKEN}` },
          body: JSON.stringify({ hook_event_name: 'XonPermissionPrompt', tool_name, tool_input: input }),
          signal: AbortSignal.timeout(150_000),
        });
        if (!response.ok) throw new Error('bridge_unavailable');
        const value = await response.json();
        if (!['allow', 'deny'].includes(value.behavior)) throw new Error('invalid_decision');
        decision = value;
      } catch { /* Fail closed, without logging input or inherited credentials. */ }
      result = { content: [{ type: 'text', text: JSON.stringify(decision) }] }; break;
    }
    case 'ping': result = {}; break;
    default:
      process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: request.id, error: { code: -32601, message: 'Method not found' } }) + '\n'); return;
  }
  process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: request.id, result }) + '\n');
}

for await (const line of createInterface({ input: process.stdin })) {
  try { void handle(JSON.parse(line)).catch(() => {}); }
  catch { /* Never log request bodies. */ }
}
