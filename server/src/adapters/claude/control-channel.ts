import { randomUUID } from 'node:crypto';
import { wireObject, wireText } from '../native-wire.js';
import type { ApprovalMode, AgentEvent } from '../../domain/types.js';

type ModeControl = { resolve: () => void; reject: (error: Error) => void; timer: NodeJS.Timeout; reportedMode?: ApprovalMode };
export const nativeModes = { ask: 'default', assist: 'auto', full: 'bypassPermissions' } as const;
function approvalMode(value: unknown): ApprovalMode | undefined {
  return value === 'default' || value === 'manual' ? 'ask' : value === 'auto' ? 'assist' : value === 'bypassPermissions' ? 'full' : undefined;
}

export class ClaudeControlChannel {
  private controls = new Map<string, ModeControl>();
  private closedInput = false;
  constructor(
    private requestedMode: ApprovalMode,
    private write: (value: unknown) => void,
    private active: () => boolean,
    private onEvent: (event: AgentEvent) => void,
  ) {}
  setApprovalMode(mode: ApprovalMode): Promise<void> {
    if (this.closedInput || !this.active()) return Promise.reject(new Error('approval_mode_task_ended'));
    return new Promise((resolve, reject) => {
      const id = randomUUID();
      const timer = setTimeout(() => { this.controls.delete(id); reject(new Error('approval_mode_timeout')); }, 12000);
      const control: ModeControl = { resolve: () => {
        try { this.requestedMode = mode; this.onEvent({ type: 'approval.mode', payload: { mode: control.reportedMode ?? mode, requestedMode: mode } }); resolve(); }
        catch (error) { reject(new Error('approval_mode_unconfirmed')); throw error; }
      }, reject, timer };
      this.controls.set(id, control);
      this.write({ type: 'control_request', request_id: id, request: { subtype: 'set_permission_mode', mode: nativeModes[mode] } });
    });
  }
  consume(value: Record<string, unknown>): boolean {
    if (value.type === 'control_response') {
      const response = wireObject(value.response);
      const id = wireText(response.request_id);
      const control = this.controls.get(id);
      if (control) {
        clearTimeout(control.timer); this.controls.delete(id);
        if (response.subtype === 'success') control.resolve();
        else control.reject(new Error('approval_mode_rejected'));
      }
      return true;
    }
    if (value.type === 'system' && (value.subtype === 'init' || value.subtype === 'status')) {
      const effective = approvalMode(value.permissionMode);
      if (effective) {
        for (const control of this.controls.values()) control.reportedMode = effective;
        this.onEvent({ type: 'approval.mode', payload: { mode: effective, requestedMode: this.requestedMode } });
      }
    }
    return false;
  }
  closeInput() { this.closedInput = true; }
  close() {
    this.closeInput();
    for (const control of this.controls.values()) { clearTimeout(control.timer); control.reject(new Error('approval_mode_task_ended')); }
    this.controls.clear();
  }
}
