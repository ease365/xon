import { validateDependencyPlan } from './xon/upstream-dependencies.mjs';

const voiceRoots = new Set(['@livekit/agents', '@livekit/agents-plugin-silero', '@livekit/rtc-node', 'livekit-server-sdk']);
const claudePlatforms = '@anthropic-ai/claude-agent-sdk-';

function supports(values, target) {
  return !values || (!values.includes('!' + target) &&
    (values.every(value => value.startsWith('!')) || values.includes(target)));
}

export function dependencyPlan(lock) {
  if (lock.lockfileVersion !== 3 || !lock.packages?.server?.dependencies) throw new Error('发布需要有效的 npm 工作区锁文件。');
  const packages = lock.packages;
  const roots = Object.keys(packages.server.dependencies);

  // Match Node resolution, including nested duplicates pinned by npm.
  function resolve(from, name) {
    for (let parent = from; ; parent = parent.slice(0, Math.max(0, parent.lastIndexOf('/node_modules/')))) {
      const path = (parent ? parent + '/' : '') + 'node_modules/' + name;
      if (Object.hasOwn(packages, path)) return path;
      if (!parent) return;
    }
  }

  function collect(names, excluded = new Set()) {
    const found = new Map();
    function visit(from, name, optional = false) {
      // Claude history needs the SDK JavaScript. The CLI is supplied by the user.
      if (name.startsWith(claudePlatforms)) {
        if (!optional) throw new Error('Claude SDK 平台包变为必需依赖。');
        return;
      }
      const path = resolve(from, name);
      const entry = packages[path];
      if (!entry || !supports(entry.os, 'linux') || !supports(entry.cpu, 'x64') || !supports(entry.libc, 'glibc')) {
        if (optional) return;
        throw new Error(`缺少 Linux x64 锁定依赖：${name}`);
      }
      if (entry.dev || entry.link) throw new Error(`发布依赖不能引用开发包或工作区链接：${path}`);
      if (excluded.has(path) || found.has(path)) return;
      found.set(path, { path, name, version: entry.version, url: entry.resolved, integrity: entry.integrity });
      const optionalDeps = entry.optionalDependencies ?? {};
      for (const dep of Object.keys(entry.dependencies ?? {})) if (!Object.hasOwn(optionalDeps, dep)) visit(path, dep);
      for (const dep of Object.keys(optionalDeps)) visit(path, dep, true);
      for (const dep of Object.keys(entry.peerDependencies ?? {})) {
        // LiveKit imports this transformer's runtime helpers, never its compiler entry.
        if (name === '@livekit/throws-transformer' && dep === 'typescript') continue;
        visit(path, dep, entry.peerDependenciesMeta?.[dep]?.optional);
      }
    }
    for (const name of names) visit('server', name);
    return found;
  }

  const base = collect(roots.filter(name => !voiceRoots.has(name)));
  const voice = collect(roots.filter(name => voiceRoots.has(name)), base);
  const sorted = entries => Array.from(entries.values()).sort((a, b) => a.path.localeCompare(b.path, 'en'));
  return validateDependencyPlan({ base: sorted(base), voice: sorted(voice) });
}
