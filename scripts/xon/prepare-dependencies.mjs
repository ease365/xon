import { readFile } from 'node:fs/promises';
import { prefetchUpstreamDependencies } from './upstream-dependencies.mjs';
import { hasVoiceConfiguration } from './environment.mjs';
import { installItem } from './install-output.mjs';

try {
  const [file, repository, tag] = process.argv.slice(2);
  const plan = JSON.parse(await readFile(file, 'utf8'));
  if (plan.format !== 4 || plan.repository !== repository || 'v' + plan.version !== tag || plan.platform !== 'linux-x64') {
    throw new Error('依赖下载清单的版本、仓库或平台不匹配。');
  }
  await installItem('服务端 npm 依赖', progress => prefetchUpstreamDependencies(plan.dependencies, 'base', { progress }));
  if (await hasVoiceConfiguration()) {
    await installItem('LiveKit 连续语音依赖', progress => prefetchUpstreamDependencies(plan.dependencies, 'voice', { progress }));
  }
} catch (error) { console.error(`  安装依赖失败：${error.message}`); process.exitCode = 1; }
