import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';
import { once } from 'node:events';

export class ClaudeRunProcess {
  readonly child: ChildProcessWithoutNullStreams;
  readonly closed: Promise<unknown[]>;
  cancelled = false;
  private terminateTimer: NodeJS.Timeout | undefined;
  private killTimer: NodeJS.Timeout | undefined;
  constructor(binary: string, args: string[], cwd: string, env: NodeJS.ProcessEnv) {
    this.child = spawn(binary, args, { cwd, detached: true, stdio: ['pipe', 'pipe', 'pipe'], env });
    this.closed = once(this.child, 'close');
  }

  signal(kind: NodeJS.Signals) {
    if (!this.child.pid) return;
    try { process.kill(-this.child.pid, kind); } catch (error) { if ((error as NodeJS.ErrnoException).code !== 'ESRCH') throw error; }
  }
  interrupt() {
    if (this.cancelled || this.child.exitCode !== null || this.child.signalCode !== null) return;
    this.cancelled = true;
    clearTimeout(this.terminateTimer); clearTimeout(this.killTimer);
    this.signal('SIGINT');
    this.terminateTimer = setTimeout(() => this.signal('SIGTERM'), 4000);
    this.killTimer = setTimeout(() => this.signal('SIGKILL'), 8000);
  }
  finishInput() {
    this.child.stdin.end();
    this.terminateTimer ??= setTimeout(() => this.signal('SIGTERM'), 4000);
    this.killTimer ??= setTimeout(() => this.signal('SIGKILL'), 8000);
  }
  dispose() { clearTimeout(this.terminateTimer); clearTimeout(this.killTimer); this.terminateTimer = undefined; this.killTimer = undefined; }
}
