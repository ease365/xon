import type { Coordinator } from '../domain/coordinator.js';
import type { P2pService } from '../relay/p2p.js';
import type { LiveKitService } from '../speech/livekit-config.js';
import { recordingSeconds, type SpeechProvider } from '../speech/provider.js';
import type { computerInfo } from './computer-info.js';

const capabilities = {
  agentSelection: true,
  agentWorkspaces: true,
  text: true,
  streaming: true,
  resume: true,
  approvals: true,
  questions: true,
  cancel: true,
  tracing: true,
  executionProcess: true,
  permissionRules: true,
  approvalModes: true,
  thinkingSummary: true,
  conversationDeletion: true,
  conversationTitles: true,
  titleSuggestions: true,
  fileChanges: true,
  modelSelection: true,
  attachments: true,
};

export async function hostInfo({
  coordinator, computer, speech, livekit, workspaceManagement, p2p,
}: {
  coordinator: Coordinator;
  computer: Awaited<ReturnType<typeof computerInfo>>;
  speech: SpeechProvider;
  livekit: Pick<LiveKitService, 'configured' | 'available'>;
  workspaceManagement: boolean;
  p2p: ReturnType<P2pService['info']>;
}) {
  const agents = coordinator.agents();
  const available = await livekit.available();
  const assistant = livekit.configured
    ? agents.filter(agent => coordinator.narration.available(agent.id)).map(agent => agent.id)
    : undefined;
  return {
    name: 'Xon',
    computer,
    protocolVersion: 1,
    p2p,
    provider: 'claude',
    agents,
    capabilities: {
      ...capabilities,
      workspaceManagement,
      workspacePathPlanning: workspaceManagement,
      directoryCreation: workspaceManagement,
      workspaceDeletion: workspaceManagement,
      workspaceRenaming: workspaceManagement,
    },
    speech: {
      provider: speech.id ?? 'volcengine',
      configured: speech.configured,
      maxRecordingSeconds: recordingSeconds,
      livekit: {
        configured: livekit.configured,
        available,
        ...(assistant ? { assistant } : {}),
        xonNarration: !!speech.streamSynthesize && (assistant?.length ?? 0) > 0,
      },
    },
    configuration: 'isolated-settings-and-mcp',
  };
}
