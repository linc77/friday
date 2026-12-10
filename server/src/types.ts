import type { PersonalWorkspaceSettings } from './personal-workspace.js';

export const mainConversationId = 'friday-main';

export type TaskStatus = 'queued' | 'running' | 'waiting' | 'needs_project' | 'completed' | 'failed' | 'cancelled' | 'interrupted';
export type TaskMode = 'auto' | 'assistant' | 'research' | 'code';
export type ApprovalDecision = 'accept' | 'acceptForSession' | 'decline' | 'cancel';

export type IdeaImage = { id: string; name: string; mediaType: string };
export type Idea = { id: string; text: string; createdAt: string; taskId: string | null; title?: string; updatedAt?: string; images?: IdeaImage[]; lastEditId?: string };
export type Project = { id: string; name: string; path: string; context: string; icon?: string; color?: string; createdAt?: string; updatedAt?: string };
export type Memory = { id: string; text: string; updatedAt: string };

export type Question = { id: string; header: string; question: string; options: { label: string; description: string; value?: string }[]; multiSelect?: boolean; isOther?: boolean; isSecret?: boolean };
export type Approval = {
  id: string;
  method: string;
  title: string;
  detail: string;
  questions: Question[];
  state: 'pending' | 'answered' | 'expired';
  decision?: ApprovalDecision;
  answers?: Record<string, string[]>;
};

export type AssistantTool = { id: string; name: string; status: 'preparing' | 'pending' | 'running' | 'completed' | 'failed' | 'interrupted'; output?: string };
export type AssistantActivity = { phase: 'preparing' | 'thinking' | 'responding' | 'preparingTool' | 'tools' | 'retrying' | 'compacting'; round: number; tool?: string };
export type ChatSource = { title: string; url: string; host: string; favicon?: string };
export type ChatMessage = {
  id: string;
  role: 'user' | 'assistant' | 'divider';
  text: string;
  thinking?: string;
  tools?: AssistantTool[];
  sources?: ChatSource[];
  streaming?: boolean;
  at?: string;
  images?: IdeaImage[];
};

export type ExecutionImage = IdeaImage & { path: string };

export type TaskEvent = {
  id: string;
  kind: string;
  text: string;
  at: string;
  status?: 'running' | 'completed' | 'failed' | 'interrupted';
  tool?: string;
  command?: string;
  exitCode?: number | null;
};

export type WorkItem = {
  id: string;
  title: string;
  prompt: string;
  projectId: string | null;
  cwd: string;
  agent: string;
  mode: TaskMode;
  status: TaskStatus;
  createdAt: string;
  updatedAt: string;
  durableId: number | null;
  threadId: string | null;
  turnId: string | null;
  result: string;
  error: string | null;
  events: TaskEvent[];
  approvals: Approval[];
  conversationId?: number;
  messages?: ChatMessage[];
  prefixMessages?: ChatMessage[];
  assistantActivity?: AssistantActivity;
  personalTopic?: 'health';
  healthContext?: boolean;
  parentId?: string;
  model?: string;
  reasoningEffort?: string;
  artifact: string | null;
  lastRequestId: string;
  workspaceRequest?: string | null;
  pinnedAt?: string | null;
  archivedAt?: string | null;
  unread?: boolean;
  readAt?: string | null;
};

export type Workspace = {
  revision: number;
  personalWorkspace?: PersonalWorkspaceSettings;
  ideas: Idea[];
  projects: Project[];
  memories: Memory[];
  tasks: WorkItem[];
  requests: Record<string, string>;
  queueTail?: number | null;
  assistantQueueTail?: number | null;
};

export type AgentInfo = {
  id: string;
  name: string;
  installed: boolean;
  executable: string | null;
  executableSupported: boolean;
  description: string;
};

export type ExecutionUpdate =
  | { kind: 'session'; threadId: string; model?: string; reasoningEffort?: string }
  | { kind: 'turn'; turnId: string }
  | { kind: 'item'; item: TaskEvent }
  | { kind: 'output'; text: string }
  | { kind: 'approval'; approval: Approval };

export type ExecutionRequest = {
  task: WorkItem;
  prompt: string;
  images?: ExecutionImage[];
  signal: AbortSignal;
  update: (update: ExecutionUpdate) => Promise<void>;
  beforeStart?: () => Promise<void>;
};

export interface Executor {
  run(request: ExecutionRequest): Promise<string>;
  answer(taskId: string, approvalId: string, decision: ApprovalDecision, answers: Record<string, string[]>): Promise<void>;
  cancel(taskId: string): Promise<void>;
  close?(): Promise<void>;
}

export const activeStatuses: TaskStatus[] = ['queued', 'running', 'waiting'];
export const isApprovalDecision = (value: unknown): value is ApprovalDecision =>
  value === 'accept' || value === 'acceptForSession' || value === 'decline' || value === 'cancel';
