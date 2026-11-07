export interface AssistantSession {
  id: string;
  deviceId: string;
  conversationId: string;
}

export interface AssistantTurn {
  id: string;
  sessionId: string;
  text: string;
  status: 'received' | 'completed' | 'interrupted' | 'failed';
  reply?: string;
  taskId?: string;
  callId?: string;
  createdAt: string;
}

export type AssistantTaskStatus = 'queued' | 'running' | 'waiting' | 'reviewing' | 'completed' | 'failed' | 'cancelled' | 'interrupted';

export interface AssistantTask {
  id: string;
  sessionId: string;
  conversationId: string;
  deviceId: string;
  instruction: string;
  model: string;
  reportBack: boolean;
  status: AssistantTaskStatus;
  requestId: string;
  nextPrompt: string;
  runIds: string[];
  summary?: string;
  nextSteps: string[];
  resumeRequests?: string[];
  createdAt: string;
}

export interface AssistantCall {
  id: string;
  taskId: string;
  conversationId: string;
  deviceId: string;
  source: string;
  kind: 'question' | 'approval' | 'result';
  status: 'offered' | 'accepted' | 'declined' | 'handled';
  text: string;
  interactionId?: string;
  interactionExpiresAt?: string;
  createdAt: string;
  ringUntil: string;
}

export interface AssistantAnswer {
  interactionId: string;
  taskId: string;
  answers: Record<string, string>;
  evidence: string;
  source: 'assistant' | 'voice';
  questions: string[];
}

export const assistantBusyStatuses = ['queued', 'running', 'waiting', 'reviewing'] as const;
