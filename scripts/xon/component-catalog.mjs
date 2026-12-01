// Format 3 uses these names when installing previously published releases.
export const componentCatalog = {
  claude: { label: 'Claude SDK' },
  livekit: { label: 'LiveKit' },
  onnx: { label: 'ONNX Runtime' },
  opentelemetry: { label: 'OpenTelemetry' },
  sharp: { label: 'Sharp' },
  openai: { label: 'OpenAI SDK' },
  ffmpeg: { label: 'FFmpeg wrapper' },
};
const componentKeys = Object.keys(componentCatalog);
export const componentAsset = key => `xon-${key}-linux-x64.tar.gz`;
export const packageNamePattern = /^(?:@[A-Za-z0-9_-]+\/)?[A-Za-z0-9_][A-Za-z0-9_.-]*$/;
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
