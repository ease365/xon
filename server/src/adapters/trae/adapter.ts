import { AcpAdapter } from '../acp/adapter.js';
import type { acpSession } from '../acp/wire.js';
import type { RpcProcess } from '../rpc-process.js';
import type { RunRequest } from '../../domain/types.js';

export class TraeAdapter extends AcpAdapter {
  constructor(binary: string) {
    super(binary, ['--permission-mode', 'default', 'acp', 'serve'], 'trae_run_failed');
  }

  protected async configureSession(_rpc: RpcProcess, session: ReturnType<typeof acpSession>, _sessionId: string, request: RunRequest) {
    if (request.model && request.model !== 'default') throw new Error('models_unavailable');
    if (request.approvalMode && request.approvalMode !== 'ask') throw new Error('agent_permission_mismatch');
    if (session.currentMode && session.currentMode !== 'default') throw new Error('agent_permission_mismatch');
    return session.currentModel;
  }
}
