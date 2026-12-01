// Release components are fixed product boundaries, not arbitrary npm packages.
export const componentCatalog = {
  claude: { label: 'Claude SDK', roots: ['@anthropic-ai/claude-agent-sdk'], prefixes: ['@anthropic-ai/'] },
  livekit: { label: 'LiveKit', roots: ['@livekit/agents', '@livekit/agents-plugin-silero', '@livekit/rtc-node', 'livekit-server-sdk'], prefixes: ['@livekit/'] },
  onnx: { label: 'ONNX Runtime', roots: ['onnxruntime-node', 'onnxruntime-common'] },
  opentelemetry: { label: 'OpenTelemetry', roots: [], prefixes: ['@opentelemetry/'] },
  sharp: { label: 'Sharp', roots: ['sharp'], prefixes: ['@img/'] },
  openai: { label: 'OpenAI SDK', roots: ['openai'] },
  ffmpeg: { label: 'FFmpeg wrapper', roots: ['fluent-ffmpeg'] },
};
export const componentKeys = Object.keys(componentCatalog);
export const requiredComponents = ['claude'];
export const voiceComponents = componentKeys.filter(key => key !== 'claude');
// The small telemetry API is also used by Claude's MCP SDK. Keeping it shared
// avoids downloading the voice telemetry exporters for ordinary Claude history.
export const sharedPackages = ['@opentelemetry/api'];
export const componentAsset = key => `xon-${key}-linux-x64.tar.gz`;
export const packageNamePattern = /^(?:@[A-Za-z0-9_-]+\/)?[A-Za-z0-9_][A-Za-z0-9_.-]*$/;
export const componentOwner = name => componentKeys.find(key => componentCatalog[key].roots.includes(name) || componentCatalog[key].prefixes?.some(prefix => name.startsWith(prefix)));

export function componentPlan(release, requested = release.requiredComponents) {
  if (release.format !== 3 || !Array.isArray(requested)) throw new Error('依赖组件清单无效。');
  const owners = new Set();
  for (const [key, descriptor] of Object.entries(release.components ?? {})) {
    if (key === 'node') continue;
    if (!componentKeys.includes(key) || descriptor?.asset !== componentAsset(key) ||
        !/^[a-f0-9]{64}$/.test(descriptor.sha256 ?? '') || !/^[a-f0-9]{64}$/.test(descriptor.manifestSha256 ?? '') ||
        !Array.isArray(descriptor.packages) || !descriptor.packages.length || !Array.isArray(descriptor.requires)) throw new Error('依赖组件声明无效。');
    for (const name of descriptor.packages) {
      if (typeof name !== 'string' || !packageNamePattern.test(name) || owners.has(name)) throw new Error('依赖包名称无效或重复。');
      owners.add(name);
    }
    if (descriptor.requires.some(name => !componentKeys.includes(name))) throw new Error('未知依赖组件。');
  }
  const plan = [], done = new Set(), visiting = new Set();
  function visit(key) {
    if (done.has(key)) return;
    if (!componentKeys.includes(key) || !release.components?.[key]) throw new Error('缺少依赖组件声明。');
    if (visiting.has(key)) throw new Error('依赖组件存在循环。');
    visiting.add(key);
    for (const dependency of release.components[key].requires) visit(dependency);
    visiting.delete(key); done.add(key); plan.push(key);
  }
  requested.forEach(visit);
  return plan;
}
