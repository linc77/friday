import { randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import type { Approval, ApprovalDecision, ExecutionImage, ExecutionRequest, Executor, TaskEvent } from './types.js';
import { PiConnection } from './pi-provider.js';
import { PiRpc, piRecord } from './pi-rpc.js';

type PendingPrompt = { nativeId: string; method: string; approval: Approval };
type ActivePiRun = { rpc: PiRpc; approvals: Map<string, PendingPrompt>; cancel: () => void };

const now = () => new Date().toISOString();

function toolResultText(value: unknown): string {
  const record = piRecord(value);
  if (!Array.isArray(record?.content)) return '';
  return record.content
    .filter((part: any) => part?.type === 'text' && typeof part.text === 'string')
    .map((part: any) => part.text)
    .join('\n')
    .slice(0, 8000);
}

function assistantText(message: unknown): string {
  const record = piRecord(message);
  if (!record) return '';
  if (typeof record.content === 'string') return record.content;
  if (!Array.isArray(record.content)) return '';
  return record.content
    .filter((part: any) => part?.type === 'text' && typeof part.text === 'string')
    .map((part: any) => part.text)
    .join('\n');
}

async function encodeImages(images: ExecutionImage[] = []) {
  return Promise.all(images.map(async image => ({
    type: 'image',
    data: (await readFile(image.path)).toString('base64'),
    mimeType: image.mediaType,
  })));
}

/** Minimal Pi CLI RPC executor: prompt -> stream -> optional approval -> result. */
export class PiExecutor implements Executor {
  private runs = new Map<string, ActivePiRun>();

  constructor(private readonly connection: PiConnection) {}

  async run(request: ExecutionRequest): Promise<string> {
    const { task, update, signal } = request;
    if (this.runs.has(task.id)) throw new Error('这条 Pi 任务仍在执行');
    if (signal.aborted) throw new Error('任务已中止');

    const runtime = await this.connection.runtime({ model: task.model, reasoningEffort: task.reasoningEffort });
    const rpc = this.connection.client(runtime, task.cwd, false, task.threadId || undefined);

    let done = false;
    let resolveDone!: () => void;
    let rejectDone!: (error: Error) => void;
    const completion = new Promise<void>((resolve, reject) => { resolveDone = resolve; rejectDone = reject; });
    void completion.catch(() => {});

    const settle = (error?: Error) => {
      if (done) return;
      done = true;
      error ? rejectDone(error) : resolveDone();
    };

    const active: ActivePiRun = { rpc, approvals: new Map(), cancel: () => settle(new Error('任务已中止')) };
    this.runs.set(task.id, active);

    const turnId = `pi:${randomUUID()}`;
    let latestText = '';
    let failure: Error | undefined;
    let chain = Promise.resolve();
    const enqueue = (fn: () => Promise<void>) => {
      chain = chain.then(fn).catch(err => settle(err instanceof Error ? err : new Error('Pi 状态更新失败')));
    };

    const abort = () => {
      void rpc.send({ type: 'abort' }).catch(() => {});
      settle(new Error('任务已中止'));
    };
    signal.addEventListener('abort', abort, { once: true });

    try {
      const state = await rpc.request({ type: 'get_state' }, 15_000);
      const sessionFile = typeof state?.sessionFile === 'string' && state.sessionFile ? state.sessionFile : task.threadId || `pi-session:${randomUUID()}`;

      if (runtime.model && runtime.model !== 'default') {
        const split = runtime.model.indexOf('/');
        if (split > 0) {
          await rpc.request({ type: 'set_model', provider: runtime.model.slice(0, split), modelId: runtime.model.slice(split + 1) }, 15_000);
        }
      }
      if (runtime.effort) {
        await rpc.request({ type: 'set_thinking_level', level: runtime.effort }, 15_000);
      }

      // Persist session and turn IDs before dispatching external prompt.
      await update({ kind: 'session', threadId: sessionFile, model: runtime.model, reasoningEffort: runtime.effort });
      await update({ kind: 'turn', turnId });
      await request.beforeStart?.();
      signal.throwIfAborted();

      rpc.onExit = error => settle(error);
      rpc.onEvent = event => {
        if (done) return;
        if (event.type === 'message_update' || event.type === 'message_end') {
          const msg = piRecord(event.message);
          if (msg?.role === 'assistant') {
            if (msg.stopReason === 'error') {
              failure = new Error(typeof msg.errorMessage === 'string' && msg.errorMessage ? msg.errorMessage : 'Pi 执行失败');
            }
            const text = assistantText(msg);
            if (text && text !== latestText) {
              latestText = text;
              enqueue(() => update({ kind: 'output', text: latestText }));
            }
          }
          return;
        }
        if (event.type === 'tool_execution_start') {
          const id = `pi:${turnId}:tool:${event.toolCallId ?? randomUUID()}`;
          const toolName = typeof event.toolName === 'string' ? event.toolName : 'tool';
          const detail = event.args ? JSON.stringify(event.args).slice(0, 400) : '';
          const item: TaskEvent = { id, kind: 'tool', tool: toolName, text: detail ? `${toolName}: ${detail}` : toolName, at: now(), status: 'running' };
          enqueue(() => update({ kind: 'item', item }));
          return;
        }
        if (event.type === 'tool_execution_end') {
          const id = `pi:${turnId}:tool:${event.toolCallId ?? randomUUID()}`;
          const toolName = typeof event.toolName === 'string' ? event.toolName : 'tool';
          const output = toolResultText(event.result);
          const item: TaskEvent = {
            id,
            kind: 'tool',
            tool: toolName,
            text: output || `${toolName} 完成`,
            at: now(),
            status: event.isError ? 'failed' : 'completed',
          };
          enqueue(() => update({ kind: 'item', item }));
          return;
        }
        if (event.type === 'extension_ui_request' && typeof event.id === 'string') {
          const method = String(event.method ?? '');
          if (!['confirm', 'select', 'input', 'editor'].includes(method)) return;
          const approvalId = `pi:${event.id}`;
          const title = typeof event.title === 'string' && event.title ? event.title : 'Pi 请求确认';
          const detail = typeof event.message === 'string' ? event.message : '';
          const options = Array.isArray(event.options)
            ? event.options.filter((v: unknown): v is string => typeof v === 'string').map(label => ({ label, description: '' }))
            : [];
          const approval: Approval = {
            id: approvalId,
            method: method === 'confirm' ? 'pi/confirm' : 'pi/requestUserInput',
            title,
            detail,
            questions: method === 'confirm' ? [] : [{ id: 'value', header: title, question: detail || title, options }],
            state: 'pending',
          };
          active.approvals.set(approvalId, { nativeId: event.id, method, approval });
          enqueue(() => update({ kind: 'approval', approval }));
          return;
        }
        if (event.type === 'agent_settled' || event.type === 'agent_end') {
          enqueue(async () => {
            if (done || active.approvals.size > 0) return;
            const current = await rpc.request({ type: 'get_state' }, 5_000).catch(() => undefined);
            if (current?.isStreaming === true || (current?.pendingMessageCount ?? 0) > 0) return;
            settle(failure);
          });
        }
      };

      const images = await encodeImages(request.images);
      await rpc.request({ type: 'prompt', message: request.prompt, ...(images.length ? { images } : {}) }, 30_000);
      await completion;
      await chain;

      const last = await rpc.request({ type: 'get_last_assistant_text' }, 5_000).catch(() => undefined);
      const finalText = typeof last?.text === 'string' && last.text.trim() ? last.text : latestText;
      return finalText || 'Pi 已完成执行。';
    } finally {
      signal.removeEventListener('abort', abort);
      this.runs.delete(task.id);
      await this.connection.release(rpc);
    }
  }

  async answer(taskId: string, approvalId: string, decision: ApprovalDecision, answers: Record<string, string[]>): Promise<void> {
    const active = this.runs.get(taskId);
    const pending = active?.approvals.get(approvalId);
    if (!active || !pending) throw new Error('这条 Pi 授权请求已失效');
    active.approvals.delete(approvalId);
    const accepted = decision === 'accept' || decision === 'acceptForSession';
    if (pending.method === 'confirm') {
      await active.rpc.send({ type: 'extension_ui_response', id: pending.nativeId, confirmed: accepted });
    } else if (!accepted) {
      await active.rpc.send({ type: 'extension_ui_response', id: pending.nativeId, cancelled: true });
    } else {
      const value = Object.values(answers).flat()[0] ?? '';
      await active.rpc.send({ type: 'extension_ui_response', id: pending.nativeId, value });
    }
  }

  async cancel(taskId: string): Promise<void> {
    const active = this.runs.get(taskId);
    if (!active) return;
    await active.rpc.send({ type: 'abort' }).catch(() => {});
    active.cancel();
  }

  async close(): Promise<void> {
    await Promise.all([...this.runs.keys()].map(id => this.cancel(id)));
    await this.connection.close();
  }
}
