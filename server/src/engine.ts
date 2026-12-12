import { EventEmitter } from 'node:events';
import { randomUUID } from 'node:crypto';
import { chmod, mkdir, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { BACKGROUND_CONTEXT as context } from '@earendil-works/chord/context';
import type { Models } from '@earendil-works/pi-ai/models';
import {
  configure,
  createRegistry,
  defineExtension,
  defineTask,
  Harness,
  type Conversation,
  type ConversationId,
  type DocumentWatch,
  type ModelRef,
  type TaskId,
} from '@earendil-works/pi-durable';
import { WorkspaceDoc } from './state.js';
import {
  activeStatuses,
  mainConversationId,
  type ApprovalDecision,
  type Executor,
  type IdeaImage,
  type TaskMode,
  type WorkItem,
  type Workspace,
} from './types.js';
import { ModelConnection } from './model.js';
import { FridayAssistant } from './assistant.js';
import { finishAssistantTranscript } from './assistant-transcript.js';
import { Proactive } from './proactive.js';
import type { PushSender } from './notifications.js';
import { IdeaImages } from './ideas.js';
import { openFridayStorage } from './durable-image-storage.js';
import { PersonalWorkspace } from './personal-workspace.js';
import { PiConnection } from './pi-provider.js';
import { PiExecutor } from './pi.js';
import { WebSearchConnection } from './web-search.js';

type TaskInput = {
  id: string;
  prompt: string;
  predecessor: number | null;
  images?: IdeaImage[];
  requestId?: string;
  proactiveSource?: 'health' | 'pi';
};

type TaskCheckpoint = { phase: 'queued' } | { phase: 'execute'; externalStarted?: boolean };

const now = () => new Date().toISOString();
const deriveTitle = (prompt: string) => {
  const first = prompt.trim().split(/\r?\n/)[0]?.trim() ?? '';
  return first ? first.slice(0, 60) : '新对话';
};

export type CreateTaskInput = {
  prompt: string;
  images?: IdeaImage[];
  projectId: string | null;
  mode: TaskMode;
  agent?: string;
  model?: string;
  reasoningEffort?: string;
  requestId: string;
  ideaId?: string;
  parentId?: string;
  continueId?: string;
};

export type TaskMetadataPatch = {
  title?: string;
  pinned?: boolean;
  archived?: boolean;
  read?: boolean;
};

export class Engine extends EventEmitter {
  harness!: Harness;
  images!: IdeaImages;
  root!: Conversation;
  watch?: DocumentWatch<Workspace>;
  private imageStorage?: Awaited<ReturnType<typeof openFridayStorage>>['storage'];
  private lease!: DatabaseSync;
  private closed = false;

  readonly execution;
  readonly response;
  readonly proactive: Proactive;
  readonly modelConnection: ModelConnection;
  readonly piConnection: PiConnection;
  readonly webSearch: WebSearchConnection;
  readonly executor: Executor;
  readonly assistant: FridayAssistant;
  readonly personalWorkspace: PersonalWorkspace;
  private readonly personalClock?: () => number;

  constructor(
    readonly directory: string,
    executor?: Executor,
    readonly agentOptions?: { models: Models; model: ModelRef },
    personalOptions?: { push?: PushSender; now?: () => number; pollMs?: number; webSearchFetch?: typeof fetch },
  ) {
    super();
    this.personalClock = personalOptions?.now;
    this.personalWorkspace = new PersonalWorkspace(this);
    this.modelConnection = new ModelConnection(directory);
    this.piConnection = new PiConnection(directory);
    this.webSearch = new WebSearchConnection(directory, personalOptions?.webSearchFetch);
    this.executor = executor ?? new PiExecutor(this.piConnection);
    this.assistant = new FridayAssistant(this);
    this.proactive = new Proactive(this, personalOptions);

    this.execution = defineTask<TaskInput, TaskCheckpoint, { status: string }, {}>({
      name: 'friday.execute',
      version: 1,
      initial: () => ({ phase: 'queued' }),
      phases: {
        queued: async (task, runtime, ctx) => {
          await runtime.commit(
            () =>
              task.input.predecessor === null
                ? { status: 'running', checkpoint: { phase: 'execute' } }
                : { status: 'waiting', checkpoint: { phase: 'execute' }, on: [task.input.predecessor as TaskId], policy: 'allSettled' },
            ctx,
          );
        },
        execute: async (task, runtime, ctx) => {
          const current = (await this.snapshot()).tasks.find(t => t.id === task.input.id);
          if (!current) {
            await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'missing' } } }), ctx);
            return;
          }
          // Never blindly replay an uncertain external execution after restart.
          if (task.state.checkpoint.externalStarted) {
            const errorText = '服务曾中断，Pi 执行结果未知，请确认当前文件状态后再继续。';
            await this.patchTask(current.id, item => {
              item.status = 'interrupted';
              item.error = errorText;
              item.approvals.forEach(a => { if (a.state === 'pending') a.state = 'expired'; });
            });
            await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'interrupted' } } }), ctx);
            if (current.parentId) {
              await this.reportPiOutcome(current.parentId, current.id, 'interrupted', errorText).catch(() => {});
            }
            return;
          }
          try {
            await this.patchTask(current.id, item => { item.status = 'running'; item.error = null; });
            const executionImages = await this.images.resolve(task.input.images ?? []);
            const result = await this.executor.run({
              task: current,
              prompt: task.input.prompt,
              images: executionImages,
              signal: runtime.signal,
              beforeStart: async () => {
                await runtime.commit(() => ({ status: 'running', checkpoint: { phase: 'execute', externalStarted: true } }), ctx);
              },
              update: async update => {
                await this.patchTask(current.id, item => {
                  if (update.kind === 'session') {
                    item.threadId = update.threadId;
                    if (update.model !== undefined) item.model = update.model;
                    if (update.reasoningEffort !== undefined) item.reasoningEffort = update.reasoningEffort;
                  } else if (update.kind === 'turn') {
                    item.turnId = update.turnId;
                  } else if (update.kind === 'output') {
                    item.result = update.text;
                  } else if (update.kind === 'item') {
                    const idx = item.events.findIndex(e => e.id === update.item.id);
                    if (idx >= 0) item.events[idx] = update.item;
                    else item.events.push(update.item);
                    if (item.events.length > 200) item.events = item.events.slice(-200);
                  } else if (update.kind === 'approval') {
                    if (!item.approvals.some(a => a.id === update.approval.id)) item.approvals.push(update.approval);
                    item.status = 'waiting';
                  }
                });
              },
            });
            await writeFile(join(this.directory, 'artifacts', `${current.id}.md`), `# ${current.title}\n\n${result}\n`, { mode: 0o600 });
            await this.patchTask(current.id, item => {
              item.status = 'completed';
              item.result = result;
              item.artifact = `${current.id}.md`;
              item.unread = true;
              item.approvals.forEach(a => { if (a.state === 'pending') a.state = 'expired'; });
            });
            await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'completed' } } }), ctx);
            if (current.parentId) {
              await this.reportPiOutcome(current.parentId, current.id, 'completed', result).catch(() => {});
            }
          } catch (error) {
            if (runtime.signal.aborted) throw error;
            const errorText = error instanceof Error ? error.message : 'Pi 执行失败';
            await this.patchTask(current.id, item => {
              item.status = 'failed';
              item.error = errorText;
              item.approvals.forEach(a => { if (a.state === 'pending') a.state = 'expired'; });
            });
            await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'failed' } } }), ctx);
            if (current.parentId) {
              await this.reportPiOutcome(current.parentId, current.id, 'failed', errorText).catch(() => {});
            }
          }
        },
      },
      abort: async (task, runtime, ctx) => {
        await this.executor.cancel(task.input.id).catch(() => {});
        await this.patchTask(task.input.id, item => {
          item.status = 'cancelled';
          item.approvals.forEach(a => { if (a.state === 'pending') a.state = 'expired'; });
        });
        await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'cancelled' } } }), ctx);
      },
    });

    this.response = defineTask<TaskInput & { requestId: string }, TaskCheckpoint, { status: string }, {}>({
      name: 'friday.respond',
      version: 1,
      initial: () => ({ phase: 'queued' }),
      phases: {
        queued: async (task, runtime, ctx) => {
          await runtime.commit(
            () =>
              task.input.predecessor === null
                ? { status: 'running', checkpoint: { phase: 'execute' } }
                : { status: 'waiting', checkpoint: { phase: 'execute' }, on: [task.input.predecessor as TaskId], policy: 'allSettled' },
            ctx,
          );
        },
        execute: async (task, runtime, ctx) => {
          try {
            if (!this.agentOptions) await this.modelConnection.ready();
            const work = (await this.snapshot()).tasks.find(t => t.id === task.input.id);
            if (!work) {
              await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'missing' } } }), ctx);
              return;
            }
            await this.patchTask(work.id, item => {
              item.status = item.approvals.some(a => a.state === 'pending') ? 'waiting' : 'running';
              item.error = null;
            });
            const result = await this.assistant.run(work, task.input.prompt, task.input.requestId, ctx, task.input.proactiveSource ?? false);
            if ((await this.snapshot()).tasks.find(t => t.id === work.id)?.workspaceRequest) {
              await this.patchTask(work.id, item => { item.status = 'needs_project'; item.result = result; item.artifact = null; });
              await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'needs_project' } } }), ctx);
              return;
            }
            await writeFile(join(this.directory, 'artifacts', `${work.id}.md`), `# ${work.title}\n\n${result}\n`, { mode: 0o600 });
            await this.patchTask(work.id, item => {
              if (item.durableId === Number(task.id)) item.status = 'completed';
              item.result = result;
              item.artifact = `${work.id}.md`;
              item.unread = true;
              finishAssistantTranscript(item);
              item.approvals.forEach(a => { if (a.state === 'pending') a.state = 'expired'; });
            });
            await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'completed' } } }), ctx);
          } catch (error) {
            if (runtime.signal.aborted) throw error;
            await this.patchTask(task.input.id, item => {
              if (item.durableId === Number(task.id)) item.status = 'failed';
              item.error = error instanceof Error ? error.message : 'Friday 执行失败';
              finishAssistantTranscript(item);
              item.approvals.forEach(a => { if (a.state === 'pending') a.state = 'expired'; });
            });
            await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'failed' } } }), ctx);
          }
        },
      },
      abort: async (task, runtime, ctx) => {
        const work = (await this.snapshot()).tasks.find(t => t.id === task.input.id);
        if (work) await this.assistant.abort(work);
        await this.patchTask(task.input.id, item => {
          item.status = 'cancelled';
          finishAssistantTranscript(item);
          item.approvals.forEach(a => { if (a.state === 'pending') a.state = 'expired'; });
        });
        await runtime.commit(() => ({ status: 'terminal', outcome: { status: 'completed', result: { status: 'cancelled' } } }), ctx);
      },
    });
  }

  async open() {
    await mkdir(this.directory, { recursive: true, mode: 0o700 });
    await chmod(this.directory, 0o700);
    await mkdir(join(this.directory, 'artifacts'), { recursive: true, mode: 0o700 });
    this.lease = new DatabaseSync(join(this.directory, 'owner.sqlite'));
    try { this.lease.exec('PRAGMA busy_timeout=0; CREATE TABLE IF NOT EXISTS owner (id INTEGER); BEGIN IMMEDIATE'); }
    catch { this.lease.close(); throw new Error('已有 Friday 服务正在使用这个数据目录。'); }

    try {
      await this.modelConnection.open();
      await this.webSearch.open();
      const registry = createRegistry();
      registry.install(defineExtension({
        name: 'friday',
        tasks: [this.proactive.scheduler, this.proactive.share, this.proactive.notify, this.execution, this.response],
      }));
      registry.install(this.assistant.extension);
      registry.install(this.proactive.assistantExtension);

      const persistence = await openFridayStorage(this.directory);
      this.images = persistence.images;
      this.imageStorage = persistence.storage;
      this.harness = await Harness.open(
        persistence.storage,
        {
          models: this.agentOptions?.models ?? this.modelConnection.models,
          registry,
          settings: {
            toolExecution: 'sequential',
            retry: { maxRetries: 2 },
            // Keep recent history well below conservative 32K gateway windows so compaction can always reclaim headroom.
            compaction: { enabled: true, reserveTokens: 12000, keepRecentTokens: 8000, backgroundTokens: 8000 },
          },
          onReport: () => console.error('[Friday runtime] runtime failure'),
          ...(this.personalClock ? { now: this.personalClock } : {}),
        },
        context,
      );
      this.root = await this.harness.root(context);

      // Expire non-question pending approvals from a previous process and converge legacy
      // multi-conversation Friday items into the single friday-main session (keeping latest).
      await this.mutate(state => {
        for (const task of state.tasks) {
          if (task.agent === 'friday') {
            for (const approval of task.approvals) {
              if (approval.state === 'pending' && approval.method !== 'friday/requestUserInput') approval.state = 'expired';
            }
          }
        }
        const activeFriday = state.tasks.filter(t => t.agent === 'friday' && !t.archivedAt);
        let main = state.tasks.find(t => t.id === mainConversationId);
        if (!main && activeFriday.length > 0) {
          const regular = activeFriday.filter(t => t.personalTopic !== 'health');
          const pool = regular.length > 0 ? regular : activeFriday;
          const latest = [...pool].sort((a, b) => b.updatedAt.localeCompare(a.updatedAt))[0]!;
          const oldId = latest.id;
          latest.id = mainConversationId;
          latest.title = 'Friday';
          delete latest.personalTopic;
          for (const child of state.tasks) {
            if (child.parentId === oldId) child.parentId = mainConversationId;
          }
          for (const idea of state.ideas) {
            if (idea.taskId === oldId) idea.taskId = mainConversationId;
          }
          for (const [reqKey, mapped] of Object.entries(state.requests)) {
            if (mapped === oldId) state.requests[reqKey] = mainConversationId;
          }
          main = latest;
        }
        if (main) {
          main.archivedAt = null;
          const stamp = now();
          for (const task of state.tasks) {
            if (task.agent === 'friday' && task.id !== mainConversationId && !task.archivedAt) {
              task.archivedAt = stamp;
            }
          }
        }
      });

      this.watch = await this.harness.watchDoc(WorkspaceDoc, context);
      this.watch?.start(async () => { this.emit('change'); });
      await this.proactive.start();
      this.harness.resume();
      return this;
    } catch (error) {
      await this.harness?.close(context).catch(() => {});
      await this.imageStorage?.close(context).catch(() => {});
      this.lease.close();
      throw error;
    }
  }

  async close() {
    if (this.closed) return;
    this.closed = true;
    await this.watch?.stop().catch(() => {});
    await this.executor.close?.().catch(() => {});
    await this.piConnection.close().catch(() => {});
    await this.webSearch.close().catch(() => {});
    await this.modelConnection.close().catch(() => {});
    await this.harness?.close(context).catch(() => {});
    await this.imageStorage?.close(context).catch(() => {});
    try { this.lease?.close(); } catch { /* Already closed. */ }
  }

  async snapshot(): Promise<Workspace> {
    const doc = await this.harness.snapshot(WorkspaceDoc, context);
    return structuredClone(doc ?? { revision: 0, ideas: [], projects: [], memories: [], tasks: [], requests: {}, queueTail: null });
  }

  async mutate(fn: (state: Workspace) => void) {
    await this.root.commit(async tx => {
      const state = await tx.doc(WorkspaceDoc);
      fn(state);
      state.revision++;
    }, context);
  }

  async patchTask(id: string, fn: (task: WorkItem) => void) {
    await this.root.commit(async tx => {
      const state = await tx.doc(WorkspaceDoc);
      const task = state.tasks.find(t => t.id === id);
      if (!task) return;
      fn(task);
      task.updatedAt = now();
      state.revision++;
    }, context);
  }

  async createTask(input: CreateTaskInput): Promise<string> {
    const agent = input.agent ?? 'friday';
    if (!['friday', 'pi'].includes(agent)) throw new Error('仅支持 Friday 对话或 Pi 执行');
    const personalCwd = await this.personalWorkspace.ensure();
    const modelRef = this.agentOptions?.model ?? this.modelConnection.model;

    let taskId = '';
    await this.root.commit(async tx => {
      const state = await tx.doc(WorkspaceDoc);
      if (Object.hasOwn(state.requests, input.requestId)) {
        taskId = state.requests[input.requestId]!;
        return;
      }

      if (agent === 'friday') {
        if (input.ideaId) {
          const linked = state.ideas.find(i => i.id === input.ideaId)?.taskId;
          if (linked && state.tasks.some(t => t.id === linked)) {
            state.requests[input.requestId] = linked;
            state.revision++;
            taskId = linked;
            return;
          }
        }

        const timestamp = now();
        let existing = state.tasks.find(t => t.id === mainConversationId);
        if (!existing && input.continueId) {
          existing = state.tasks.find(t => t.id === input.continueId && t.agent === 'friday');
        }

        if (existing) {
          if (input.projectId && input.projectId !== existing.projectId) {
            const project = state.projects.find(p => p.id === input.projectId);
            if (!project) throw new Error('项目不存在');
            existing.projectId = project.id;
            existing.cwd = project.path;
          } else if (!existing.projectId && !input.projectId) {
            existing.cwd = personalCwd;
          }
          existing.archivedAt = null;
          existing.mode = input.mode;
          existing.workspaceRequest = null;
          existing.status = 'queued';
          existing.error = null;
          existing.lastRequestId = input.requestId;
          existing.updatedAt = timestamp;
          existing.messages = [...(existing.messages ?? []), { id: input.requestId, role: 'user' as const, text: input.prompt, at: timestamp, ...(input.images?.length ? { images: input.images } : {}) }].slice(-100);
          await configure(tx, existing.conversationId! as ConversationId, { model: modelRef, extensions: [this.assistant.extension] });
          const durable = await tx.createTask(
            this.response,
            {
              id: existing.id,
              prompt: input.prompt,
              predecessor: state.assistantQueueTail ?? null,
              ...(input.images?.length ? { images: input.images } : {}),
              requestId: input.requestId,
            },
            { ownership: { kind: 'conversation' } },
          );
          existing.durableId = Number(durable);
          state.assistantQueueTail = Number(durable);
          if (input.ideaId) {
            const idea = state.ideas.find(i => i.id === input.ideaId);
            if (idea) idea.taskId = existing.id;
          }
          state.requests[input.requestId] = existing.id;
          state.revision++;
          taskId = existing.id;
          return;
        }

        const project = input.projectId ? state.projects.find(p => p.id === input.projectId) : undefined;
        if (input.projectId && !project) throw new Error('项目不存在');
        const cwd = project?.path ?? personalCwd;
        const conversation = await tx.createConversation({ ownership: { kind: 'ownerless' } });
        await configure(tx, conversation.id, { model: modelRef, extensions: [this.assistant.extension] });
        const durable = await tx.createTask(
          this.response,
          {
            id: mainConversationId,
            prompt: input.prompt,
            predecessor: state.assistantQueueTail ?? null,
            ...(input.images?.length ? { images: input.images } : {}),
            requestId: input.requestId,
          },
          { ownership: { kind: 'conversation' } },
        );
        const item: WorkItem = {
          id: mainConversationId,
          title: 'Friday',
          prompt: input.prompt,
          projectId: project?.id ?? null,
          cwd,
          agent: 'friday',
          mode: input.mode,
          status: 'queued',
          createdAt: timestamp,
          updatedAt: timestamp,
          durableId: Number(durable),
          threadId: null,
          turnId: null,
          result: '',
          error: null,
          events: [],
          approvals: [],
          conversationId: Number(conversation.id),
          messages: [{ id: input.requestId, role: 'user', text: input.prompt, at: timestamp, ...(input.images?.length ? { images: input.images } : {}) }],
          artifact: null,
          lastRequestId: input.requestId,
          workspaceRequest: null,
        };
        state.tasks.push(item);
        state.assistantQueueTail = Number(durable);
        if (input.ideaId) {
          const idea = state.ideas.find(i => i.id === input.ideaId);
          if (idea) idea.taskId = mainConversationId;
        }
        state.requests[input.requestId] = mainConversationId;
        state.revision++;
        taskId = mainConversationId;
        return;
      }

      if (input.continueId) {
        const existing = state.tasks.find(t => t.id === input.continueId && t.agent === 'pi');
        if (!existing) throw new Error('任务不存在');
        if (input.projectId && input.projectId !== existing.projectId) {
          const project = state.projects.find(p => p.id === input.projectId);
          if (!project) throw new Error('项目不存在');
          existing.projectId = project.id;
          existing.cwd = project.path;
        }
        existing.workspaceRequest = null;
        existing.status = 'queued';
        existing.error = null;
        existing.lastRequestId = input.requestId;
        existing.updatedAt = now();
        const durable = await tx.createTask(
          this.execution,
          {
            id: existing.id,
            prompt: input.prompt,
            predecessor: existing.durableId,
            ...(input.images?.length ? { images: input.images } : {}),
            requestId: input.requestId,
          },
          { ownership: { kind: 'conversation' } },
        );
        existing.durableId = Number(durable);
        state.requests[input.requestId] = existing.id;
        state.revision++;
        taskId = existing.id;
        return;
      }

      const project = input.projectId ? state.projects.find(p => p.id === input.projectId) : undefined;
      if (input.projectId && !project) throw new Error('项目不存在');
      const cwd = project?.path ?? personalCwd;
      const id = randomUUID();
      const timestamp = now();

      const durable = await tx.createTask(
        this.execution,
        {
          id,
          prompt: input.prompt,
          predecessor: null,
          ...(input.images?.length ? { images: input.images } : {}),
          requestId: input.requestId,
        },
        { ownership: { kind: 'conversation' } },
      );
      const item: WorkItem = {
        id,
        title: deriveTitle(input.prompt),
        prompt: input.prompt,
        projectId: project?.id ?? null,
        cwd,
        agent: 'pi',
        mode: input.mode,
        status: 'queued',
        createdAt: timestamp,
        updatedAt: timestamp,
        durableId: Number(durable),
        threadId: null,
        turnId: null,
        result: '',
        error: null,
        events: [],
        approvals: [],
        ...(input.parentId ? { parentId: input.parentId } : {}),
        ...(input.model ? { model: input.model } : {}),
        ...(input.reasoningEffort ? { reasoningEffort: input.reasoningEffort } : {}),
        artifact: null,
        lastRequestId: input.requestId,
        workspaceRequest: null,
      };
      state.tasks.push(item);

      state.requests[input.requestId] = id;
      state.revision++;
      taskId = id;
    }, context);

    this.harness.resume();
    return taskId;
  }

  private async reportPiOutcome(parentId: string, childId: string, outcome: 'completed' | 'failed' | 'interrupted', detail: string) {
    const requestId = `pi-report:${childId}:${outcome}`;
    const modelRef = this.agentOptions?.model ?? this.modelConnection.model;
    const summary = detail.trim().slice(0, 12_000);
    const prompt = outcome === 'completed'
      ? `这是后台 Pi 任务（ID: ${childId}）的完成汇报。请根据以下结果向用户简洁总结完成了什么；不要假定用户刚发了这条消息。\n\n${summary || '（无文本输出）'}`
      : outcome === 'interrupted'
        ? `后台 Pi 任务（ID: ${childId}）因服务中断而中止（interrupted），外部副作用状态未知：${summary}。请提醒用户先核对当前文件状态再决定是否继续；不要假定用户刚发了这条消息。`
        : `后台 Pi 任务（ID: ${childId}）执行失败：${summary}。请向用户简洁说明失败原因并建议下一步；不要假定用户刚发了这条消息。`;

    let scheduled = false;
    await this.root.commit(async tx => {
      const state = await tx.doc(WorkspaceDoc);
      if (Object.hasOwn(state.requests, requestId)) return;
      const parent = state.tasks.find(t => t.id === parentId && t.agent === 'friday');
      if (!parent?.conversationId) return;
      await configure(tx, parent.conversationId as ConversationId, { model: modelRef, extensions: [this.assistant.extension] });
      const durable = await tx.createTask(
        this.response,
        {
          id: parent.id,
          prompt,
          predecessor: state.assistantQueueTail ?? null,
          requestId,
          proactiveSource: 'pi',
        },
        { ownership: { kind: 'conversation' } },
      );
      parent.durableId = Number(durable);
      parent.status = 'queued';
      parent.error = null;
      parent.lastRequestId = requestId;
      parent.updatedAt = now();
      state.assistantQueueTail = Number(durable);
      state.requests[requestId] = parent.id;
      state.revision++;
      scheduled = true;
    }, context);

    if (scheduled) this.harness.resume();
  }

  async startNewTopic(label = '新话题', options: { force?: boolean; preserveProject?: boolean } = {}) {
    const personalCwd = await this.personalWorkspace.ensure();
    const modelRef = this.agentOptions?.model ?? this.modelConnection.model;
    const current = (await this.snapshot()).tasks.find(t => t.id === mainConversationId);
    if (!current) return { ok: true };
    if (activeStatuses.includes(current.status)) {
      if (!options.force) throw new Error('Friday 正在回复中，请稍候或先停止后再开启新话题');
      await this.cancel(mainConversationId);
    }

    await this.root.commit(async tx => {
      const state = await tx.doc(WorkspaceDoc);
      const main = state.tasks.find(t => t.id === mainConversationId);
      if (!main) return;
      const conversation = await tx.createConversation({ ownership: { kind: 'ownerless' } });
      await configure(tx, conversation.id, { model: modelRef, extensions: [this.assistant.extension] });
      const existing = (main.messages ?? []).map(m => {
        const copy = { ...m };
        delete copy.streaming;
        return copy;
      });
      const timestamp = now();
      const shouldAppendDivider = existing.length > 0 && !(existing.at(-1)?.role === 'divider' && existing.at(-1)?.text === label);
      const frozen = (shouldAppendDivider
        ? [...existing, { id: `divider-${randomUUID()}`, role: 'divider' as const, text: label, at: timestamp }]
        : existing).slice(-100);
      main.conversationId = Number(conversation.id);
      main.prefixMessages = frozen;
      main.messages = frozen;
      main.healthContext = false;
      main.workspaceRequest = null;
      main.error = null;
      main.result = '';
      main.status = 'completed';
      main.approvals.forEach(a => { if (a.state === 'pending') a.state = 'expired'; });
      delete main.assistantActivity;
      if (!options.preserveProject) {
        main.projectId = null;
        main.cwd = personalCwd;
        main.mode = 'auto';
      }
      main.updatedAt = timestamp;
      state.revision++;
    }, context);
    return { ok: true };
  }

  async setMainWorkspace(projectId: string | null) {
    const personalCwd = await this.personalWorkspace.ensure();
    await this.root.commit(async tx => {
      const state = await tx.doc(WorkspaceDoc);
      const project = projectId ? state.projects.find(p => p.id === projectId) : undefined;
      if (projectId && !project) throw new Error('Workspace 不存在');
      const main = state.tasks.find(t => t.id === mainConversationId);
      if (!main) return;
      main.projectId = project?.id ?? null;
      main.cwd = project?.path ?? personalCwd;
      main.workspaceRequest = null;
      main.updatedAt = now();
      state.revision++;
    }, context);
  }

  async answer(taskId: string, approvalId: string, decision: ApprovalDecision, answers: Record<string, string[]>) {
    const state = await this.snapshot();
    const task = state.tasks.find(t => t.id === taskId);
    if (!task) throw new Error('对话或任务不存在');
    const approval = task.approvals.find(a => a.id === approvalId);
    if (!approval || approval.state !== 'pending') throw new Error('该确认请求已处理或已过期');

    if (task.agent === 'pi') {
      await this.executor.answer(taskId, approvalId, decision, answers);
    }

    await this.patchTask(taskId, item => {
      const target = item.approvals.find(a => a.id === approvalId);
      if (!target || target.state !== 'pending') return;
      target.state = 'answered';
      target.decision = decision;
      target.answers = answers;
      if (!item.approvals.some(a => a.state === 'pending') && item.status === 'waiting') item.status = 'running';
    });
  }

  async cancel(taskId: string) {
    const state = await this.snapshot();
    const task = state.tasks.find(t => t.id === taskId);
    if (!task) throw new Error('对话或任务不存在');
    if (task.durableId !== null) {
      await this.harness.abortTask(task.durableId as TaskId, context).catch(() => {});
      await this.harness.waitForTask(task.durableId as TaskId, context).catch(() => {});
    }
  }

  async updateTaskMetadata(taskId: string, patch: TaskMetadataPatch) {
    await this.patchTask(taskId, item => {
      if (patch.title !== undefined) item.title = patch.title;
      if (patch.pinned !== undefined) item.pinnedAt = patch.pinned ? (item.pinnedAt ?? now()) : null;
      if (patch.archived !== undefined) item.archivedAt = patch.archived ? (item.archivedAt ?? now()) : null;
      if (patch.read === true) { item.unread = false; item.readAt = now(); }
    });
  }

  async deleteTask(taskId: string) {
    const state = await this.snapshot();
    const task = state.tasks.find(t => t.id === taskId);
    if (!task) return;
    if (activeStatuses.includes(task.status)) await this.cancel(taskId);
    await this.mutate(s => {
      s.tasks = s.tasks.filter(t => t.id !== taskId && t.parentId !== taskId);
    });
  }

  async artifact(taskId: string): Promise<string> {
    const task = (await this.snapshot()).tasks.find(t => t.id === taskId);
    if (!task?.artifact) throw new Error('成果文件不存在');
    return readFile(join(this.directory, 'artifacts', task.artifact), 'utf8');
  }
}
