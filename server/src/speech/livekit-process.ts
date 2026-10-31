import { spawn, type ChildProcess } from 'node:child_process';
import { once } from 'node:events';
import { createServer } from 'node:net';
import type { LiveKitConfig } from './livekit-config.js';

// A development child of Server; never install a system service or adopt a PID.
export class LiveKitProcess {
  private child?: ChildProcess;
  get pid() { return this.child?.exitCode === null ? this.child.pid : undefined; }
  async start(config: LiveKitConfig | undefined, env = process.env) {
    if (!config || !env.XON_LIVEKIT_BINARY || !env.XON_LIVEKIT_CONFIG) return;
    const endpoint = new URL(config.url);
    await new Promise<void>((resolve, reject) => {
      const port = createServer();
      port.once('error', () => reject(new Error('livekit_port_in_use')));
      port.listen(Number(endpoint.port), '127.0.0.1', () => port.close(error => error ? reject(error) : resolve()));
    });
    const child = spawn(env.XON_LIVEKIT_BINARY, ['--config', env.XON_LIVEKIT_CONFIG], { stdio: 'ignore' });
    this.child = child;
    let failed = false;
    child.on('error', () => { failed = true; });
    const kill = () => { if (child.exitCode === null) child.kill('SIGTERM'); };
    process.once('exit', kill);
    child.once('exit', () => process.off('exit', kill));
    for (let i = 0; i < 50; i++) {
      if (failed || child.exitCode !== null) throw new Error('livekit_start_failed');
      try {
        if ((await fetch(config.url.replace(/^ws/, 'http'), { signal: AbortSignal.timeout(300) })).ok) return;
      } catch { /* wait for the owned child */ }
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    await this.stop(); throw new Error('livekit_start_failed');
  }
  async stop() {
    const child = this.child; this.child = undefined;
    if (!child || child.exitCode !== null) return;
    const closed = once(child, 'exit');
    child.kill('SIGTERM');
    const timer = setTimeout(() => child.kill('SIGKILL'), 5000);
    try { await closed; } finally { clearTimeout(timer); }
  }
}
