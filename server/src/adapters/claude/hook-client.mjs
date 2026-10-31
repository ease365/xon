// Exec-form hook. Fail closed if Xon is unavailable, invalid, or times out.
let input = '';
try {
  for await (const chunk of process.stdin) {
    input += chunk;
    if (Buffer.byteLength(input) > 1_000_000) throw new Error('Input too large');
  }
  const response = await fetch(process.env.XON_HOOK_URL, {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: `Bearer ${process.env.XON_HOOK_TOKEN}` },
    body: input,
    signal: AbortSignal.timeout(150_000),
  });
  if (!response.ok) throw new Error('Bridge unavailable');
  const output = await response.json();
  const event = JSON.parse(input).hook_event_name;
  const question = event === 'PreToolUse' && JSON.parse(input).tool_name === 'AskUserQuestion';
  if (question && !['allow', 'deny'].includes(output.hookSpecificOutput?.permissionDecision)) throw new Error('Invalid decision');
  if (!question && Object.keys(output).length) throw new Error('Invalid metadata response');
  process.stdout.write(JSON.stringify(output));
} catch {
  process.stderr.write('Xon bridge unavailable; operation denied.');
  process.exitCode = 2;
}
