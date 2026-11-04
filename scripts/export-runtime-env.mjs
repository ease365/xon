// Run explicitly inside the Debian login shell. Writes secrets locally, never to stdout.
import { mkdir, writeFile, rename } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join, dirname } from 'node:path';
import { randomUUID } from 'node:crypto';

const destination = process.argv[2] ?? join(process.env.XDG_CONFIG_HOME ?? join(homedir(), '.config'), 'xon', 'runtime.env');
const names = ['PATH', 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL', 'ANTHROPIC_MODEL', 'ANTHROPIC_DEFAULT_OPUS_MODEL', 'ANTHROPIC_DEFAULT_SONNET_MODEL', 'ANTHROPIC_DEFAULT_HAIKU_MODEL', 'CLAUDE_CODE_OAUTH_TOKEN', 'CLAUDE_CONFIG_DIR', 'CODEX_HOME', 'OPENAI_API_KEY', 'OPENAI_BASE_URL', 'OPENCODE_CONFIG', 'OPENCODE_CONFIG_DIR', 'PI_CODING_AGENT_DIR', 'PI_CODING_AGENT_SESSION_DIR', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_CACHE_HOME', 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy', 'NODE_EXTRA_CA_CERTS'];
const lines = [];
for (const name of names) {
  const value = process.env[name];
  if (value === undefined) continue;
  if (/[\n\r\0]/.test(value)) throw new Error(`Unsupported multiline environment variable: ${name}`);
  // systemd EnvironmentFile supports quoted values; $ is literal in this file.
  lines.push(`${name}="${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"`);
}
await mkdir(dirname(destination), { recursive: true, mode: 0o700 });
const temporary = `${destination}.${randomUUID()}.tmp`;
await writeFile(temporary, lines.join('\n') + '\n', { mode: 0o600, flag: 'wx' });
await rename(temporary, destination);
console.log(`Saved ${lines.length} runtime variable(s) to ${destination} with mode 0600. Values were not printed.`);
