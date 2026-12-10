import { readFile, access } from 'node:fs/promises';
import { join, dirname, resolve } from 'node:path';
import { homedir } from 'node:os';

export const configFile = () => resolve(process.env.XON_CONFIG ?? join(process.env.XDG_CONFIG_HOME ?? join(homedir(), '.config'), 'xon/config.json'));
export async function optionalJson(path) {
  try { return JSON.parse(await readFile(path, 'utf8')); }
  catch (error) { if (error.code === 'ENOENT') return null; throw error; }
}
export function parseEnvironment(text, label = 'runtime.env') {
  const result = {};
  for (const [index, raw] of text.split(/\r?\n/).entries()) {
    const line = raw.trim();
    if (!line || line.startsWith('#')) continue;
    const match = /^([A-Za-z_][A-Za-z0-9_]*)="((?:[^"\\]|\\["\\])*)"$/.exec(line);
    if (!match) throw new Error(`${label} 第 ${index + 1} 行格式无效；配置值需使用双引号。`);
    result[match[1]] = match[2].replace(/\\(["\\])/g, '$1');
  }
  return result;
}
export async function runtimeEnvironment(path = configFile()) {
  try { return parseEnvironment(await readFile(process.env.XON_ENV_FILE ?? join(dirname(path), 'runtime.env'), 'utf8')); }
  catch (error) { if (error.code === 'ENOENT') return {}; throw error; }
}
export function withBundledNodePath(root, env) {
  if (process.execPath !== join(root, 'runtime/bin/node')) return env;
  return { ...env, PATH: `${dirname(process.execPath)}:${env.PATH ?? '/usr/local/bin:/usr/bin:/bin'}` };
}
export async function hasVoiceConfiguration() {
  const runtime = await runtimeEnvironment();
  if (runtime.XON_LIVEKIT_URL || process.env.XON_LIVEKIT_URL) return true;
  try { await access(join(dirname(configFile()), 'livekit.env')); return true; }
  catch (error) { if (error.code === 'ENOENT') return false; throw error; }
}
export function encodeEnvironment(values) {
  return Object.entries(values).map(([name, value]) => {
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name) || /[\r\n\0]/.test(value)) throw new Error('不支持多行环境变量。');
    return `${name}="${String(value).replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"`;
  }).join('\n') + '\n';
}
