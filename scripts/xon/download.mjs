import { spawn } from 'node:child_process';
import { createReadStream, readFileSync, statSync, rmSync } from 'node:fs';
import { createHash, randomUUID } from 'node:crypto';

export async function fileHash(path) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(path)) hash.update(chunk);
  return hash.digest('hex');
}
export function downloadFile(url, destination, { testing = process.env.XON_INSTALL_TESTING === '1', label, output = process.stdout } = {}) {
  const location = new URL(url);
  if (location.username || location.password || location.hash || (location.protocol !== 'https:' && !(testing && location.protocol === 'http:' && location.hostname === '127.0.0.1'))) throw new Error('下载地址必须使用 HTTPS。');
  if (label === undefined) label = location.pathname.split('/').at(-1);
  const headers = `${destination}.headers-${randomUUID()}`;
  const interactive = output.isTTY && process.env.TERM !== 'dumb';
  const render = state => {
    if (!label || (!interactive && state === 'running')) return;
    let bytes = 0, total = 0;
    try { bytes = statSync(destination).size; } catch {}
    try {
      for (const line of readFileSync(headers, 'utf8').split(/\r?\n/)) {
        if (/^HTTP\//i.test(line)) total = 0;
        const match = /^content-length:\s*(\d+)\s*$/i.exec(line);
        if (match) total = Number(match[1]);
      }
    } catch {}
    const percent = state === 'complete' ? '100%' : total > 0 ? `${Math.min(99, Math.floor(bytes / total * 100))}%` : '--%';
    const row = `下载 ${label}  ${(bytes / 1e6).toFixed(1)} MB · ${percent}${state === 'failed' ? '（失败）' : ''}`;
    output.write(`${interactive ? '\r\x1b[2K' : ''}${row}${state === 'running' ? '' : '\n'}`);
  };
  return new Promise((resolve, reject) => {
    const args = ['-fsSL', '--connect-timeout', '15', '--max-time', '600', '--retry', '2', '--dump-header', headers];
    if (location.protocol === 'https:') args.push('--proto', '=https', '--proto-redir', '=https');
    const child = spawn('curl', [...args, url, '-o', destination], { stdio: ['ignore', 'ignore', 'pipe'] });
    let errors = '', finished = false;
    child.stderr.on('data', chunk => { errors = (errors + chunk.toString()).slice(-4096); });
    render('running');
    const timer = setInterval(() => render('running'), 200);
    const finish = error => {
      if (finished) return;
      finished = true; clearInterval(timer); render(error ? 'failed' : 'complete');
      try { rmSync(headers, { force: true }); } catch {}
      if (error) {
        if (errors) process.stderr.write(errors);
        reject(error);
      } else resolve();
    };
    child.once('error', () => finish(new Error('无法运行 curl，请检查安装环境。')));
    child.once('close', code => finish(code === 0 ? null : new Error('下载失败，请检查网络后重试。')));
  });
}
