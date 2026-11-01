// Explicitly loaded with extension discovery disabled. Every tool needs a
// decision from the paired device; missing UI/bridge/decision fails closed.
export default function (pi) {
  const token = process.env.XON_PI_PERMISSION_TOKEN;
  pi.on('session_start', async (_event, ctx) => {
    if (token && ctx.mode === 'rpc') ctx.ui.setStatus('xon-permission-gate', token);
  });
  pi.on('tool_call', async (event, ctx) => {
    if (!token || ctx.mode !== 'rpc' || !ctx.hasUI) return { block: true, reason: 'Xon approval unavailable' };
    const allowed = await ctx.ui.confirm(`xon-tool:${token}`, JSON.stringify({
      toolUseId: event.toolCallId, toolName: event.toolName, input: event.input,
    }));
    if (allowed !== true) return { block: true, reason: 'Not approved by the user' };
  });
}
