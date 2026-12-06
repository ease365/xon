export const modelPattern = '^[a-zA-Z0-9][a-zA-Z0-9#._:/\\[\\]-]{0,199}$';
export const validModel = (value: unknown): value is string => typeof value === 'string' && new RegExp(modelPattern).test(value);
export type RunStatus = 'queued' | 'starting' | 'running' | 'waiting_approval' | 'waiting_input' | 'cancelling' | 'completed' | 'failed' | 'cancelled' | 'interrupted';
export const activeStatuses: RunStatus[] = ['queued', 'starting', 'running', 'waiting_approval', 'waiting_input', 'cancelling'];
export const providers = ['claude', 'codex', 'opencode', 'pi', 'trae'] as const;
export type Provider = typeof providers[number];
export interface AgentInfo { id: Provider; name: string; available: boolean; capabilities: { titleSuggestions: boolean; conversationTitles: boolean; permissionRules: boolean; approvalModes?: boolean; historySync?: boolean; modelSelection?: boolean } }
export interface Workspace { id: string; name: string; path: string; provider?: Provider; fileDiff?: boolean }
export interface WorkspaceAgentMove { fromId: string; toId: string; provider: Provider }
export const workspaceProvider = (workspace: Workspace): Provider => workspace.provider ?? 'claude';
export interface Conversation { id: string; workspaceId: string; title: string; provider: Provider; providerSessionId: string | null; createdAt: string; model?: string; titleSource?: string; titleRevision?: number }
export interface TitleRequest { provider?: Provider; question: string; answer: string; model: string; recentTurns?: { question: string; answer: string }[] }
export interface ProviderModel { value: string; displayName: string; description: string; resolvedModel?: string }
export type InputSource = 'text' | 'voice_draft' | 'voice_conversation' | 'unknown';
export const approvalModes = ['ask', 'assist', 'full'] as const;
export type ApprovalMode = typeof approvalModes[number];
export interface ApprovalPreference { mode: ApprovalMode; revision: number }
export interface CreateConversationInput {
  workspaceId: string;
  title: string;
  autoTitle?: boolean;
  provider?: Provider;
  approvalMode?: ApprovalMode;
  model?: string;
}
export interface Run { id: string; conversationId: string; requestId: string; prompt: string; status: RunStatus; error: string | null; createdAt: string; inputSource?: InputSource; approvalMode?: ApprovalMode; model?: string; voiceSessionId?: string | null; attachments?: import('../storage/attachments.js').Attachment[] }
export interface NarratorSession { generate(prompt: string, onText: (text: string) => void): Promise<void>; close(): Promise<void> }
export interface AgentEvent { type: string; payload: Record<string, unknown> }
export interface ServerEvent extends AgentEvent { eventId: string; conversationId: string; runId: string; seq: number; schemaVersion: 1; createdAt: string }
export interface Question { question: string; options: { label: string; description?: string }[]; multiSelect?: boolean }
export interface PermissionRule { toolName: string; ruleContent: string }
export interface PermissionOption { id: string; label: string; rules: PermissionRule[] }
export interface ToolRequest { toolUseId: string; toolName: string; input: Record<string, unknown>; permissionOptions?: PermissionOption[] }
export interface Decision { allow: boolean; answers?: Record<string, string>; remember?: string }
export interface Interaction extends ToolRequest { id: string; runId: string; conversationId: string; deviceId: string; kind: 'approval' | 'question'; digest: string; status: 'pending' | 'resolved' | 'expired'; response: Decision | null; expiresAt: string }
export interface RunRequest { signal?: AbortSignal; provider?: Provider; scope?: string; cwd: string; prompt: string; sessionId: string | null; permissionRules?: PermissionRule[]; approvalMode?: ApprovalMode; model?: string }
export interface BackgroundTask { id: string; name: string; kind: 'command' | 'agent' | 'workflow' | 'monitor' | 'task' }
export interface BackgroundStatus { count: number; state: 'running' | 'none' | 'unknown'; tasks?: BackgroundTask[] }
export interface AgentHandle { done: Promise<{ cancelled: boolean }>; interrupt(): void; setApprovalMode?(mode: ApprovalMode): Promise<void> }
export interface AgentAdapter {
  historyReader?(provider?: Provider): import('./history.js').HistoryReader;
  canSyncHistory?(provider: Provider): boolean;
  openNarrator?(model: string, signal: AbortSignal, provider?: Provider, instructions?: string): Promise<NarratorSession>;
  canNarrate?(provider: Provider): boolean;
  backgroundStatus?(sessionId: string | null, provider?: Provider): BackgroundStatus | undefined;
  shutdown?(): Promise<void>;
  failureReason?(diagnostic: Record<string, unknown>, provider?: Provider): string | null;
  agents?(): AgentInfo[];
  canGenerateTitle?(provider: Provider): boolean;
  generateTitle?(request: TitleRequest, signal: AbortSignal): Promise<string>;
  listModels?(provider?: Provider): Promise<ProviderModel[]>;
  start(request: RunRequest, onEvent: (event: AgentEvent) => void, onInteraction: (request: ToolRequest) => Promise<Decision>): Promise<AgentHandle>;
}
export class DomainError extends Error {
  constructor(public code: string, public statusCode = 400) { super(code); }
}
