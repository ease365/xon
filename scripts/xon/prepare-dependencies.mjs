import { readFile } from 'node:fs/promises';
import { prefetchUpstreamDependencies } from './upstream-dependencies.mjs';
import { hasVoiceConfiguration } from './environment.mjs';
import { installItem } from './install-output.mjs';

try {
  const plan = JSON.parse(await readFile(process.argv[2], 'utf8'));
  await installItem('服务端 npm 依赖', progress => prefetchUpstreamDependencies(plan.dependencies, 'base', { progress }));
  if (await hasVoiceConfiguration()) {
    await installItem('LiveKit 连续语音依赖', progress => prefetchUpstreamDependencies(plan.dependencies, 'voice', { progress }));
  }
} catch (error) { console.error(`  安装依赖失败：${error.message}`); process.exitCode = 1; }
