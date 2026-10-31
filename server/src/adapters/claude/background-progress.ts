import type { AgentEvent, BackgroundTask } from '../../domain/types.js';

function taskDetails(value: Record<string, any>): BackgroundTask {
  const kinds: Record<string, BackgroundTask['kind']> = { local_bash: 'command', bash: 'command', shell: 'command', local_agent: 'agent', remote_agent: 'agent', local_workflow: 'workflow', monitor: 'monitor' };
  const kind = kinds[value.task_type] ?? 'task';
  const fallback = { command: '后台命令', agent: '后台 Agent', workflow: '后台工作流', monitor: '后台监控', task: '后台任务' }[kind];
  const description = typeof value.description === 'string' ? value.description : '';
  const name = description.replace(/[\u0000-\u001f\u007f]/g, ' ')
    .replace(/\bBearer\s+\S+/gi, 'Bearer [已隐藏]')
    .replace(/\b(api[_-]?key|access[_-]?token|refresh[_-]?token|token|secret|password|authorization)\s*[=:]\s*("[^"]*"|'[^']*'|\S+)/gi, '$1=[已隐藏]')
    .replace(/\s+/g, ' ').trim();
  return { id: value.task_id, name: [...(name || fallback)].slice(0, 120).join(''), kind };
}

// Native background lifecycle is distinct from a Bash tool returning its task ID.
export class ClaudeBackgroundProgress {
  private tasks = new Map<string, BackgroundTask>();
  private finishedTasks = new Set<string>();
  private waiting = false;
  private ended = false;
  private levelSeen = false;
  get count() { return this.tasks.size; }
  get taskIds() { return [...this.tasks.keys()]; }
  get details() { return [...this.tasks.values()]; }
  get fingerprint() { return JSON.stringify(this.details); }
  private progress(): AgentEvent {
    return { type: 'run.progress', payload: { phase: this.tasks.size ? 'waiting_background' : 'finalizing', backgroundTasks: this.tasks.size } };
  }
  consume(value: Record<string, any>): AgentEvent[] {
    if (value.parent_tool_use_id) return [];
    if (value.type === 'system' && value.subtype === 'background_tasks_changed' && Array.isArray(value.tasks)) {
      this.levelSeen = true;
      this.tasks = new Map(value.tasks.filter((task: any) => task && task.ambient !== true && typeof task.task_id === 'string' && task.task_id)
        .map((task: any) => [task.task_id, taskDetails(task)]));
      return this.waiting ? [this.progress()] : [];
    }
    if (value.type === 'system' && typeof value.task_id === 'string' && value.task_id) {
      if (this.levelSeen) return [];
      if (value.subtype === 'task_started' && !this.finishedTasks.has(value.task_id)) this.tasks.set(value.task_id, taskDetails(value));
      else if (value.subtype === 'task_notification' && ['completed', 'failed', 'stopped'].includes(value.status)) {
        this.tasks.delete(value.task_id);
        this.finishedTasks.add(value.task_id);
      } else return [];
      return this.waiting ? [this.progress()] : [];
    }
    if (value.type === 'stream_event') {
      const event = value.event;
      if (event?.type === 'message_start') {
        this.ended = false;
        if (!this.waiting) return [];
        this.waiting = false;
        return [{ type: 'run.progress', payload: { phase: 'working', backgroundTasks: this.tasks.size } }];
      }
      if (event?.type === 'message_delta') this.ended = event.delta?.stop_reason === 'end_turn';
      if (event?.type === 'message_stop' && this.ended && this.tasks.size && !this.waiting) {
        this.waiting = true;
        return [this.progress()];
      }
    }
    // CLI versions differ in whether the complete assistant envelope precedes
    // message_stop. Reassert after the text projection in either ordering.
    if (value.type === 'assistant' && value.message?.stop_reason === 'end_turn' &&
        value.message.content?.some((block: { type: string }) => block.type === 'text') && this.tasks.size) {
      this.waiting = true;
      return [this.progress()];
    }
    if (value.type === 'result' && this.waiting) {
      this.waiting = false;
      return [{ type: 'run.progress', payload: { phase: 'finalizing', backgroundTasks: this.tasks.size } }];
    }
    return [];
  }
}
