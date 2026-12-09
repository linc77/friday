import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { gunzipSync } from 'node:zlib';
import { Engine } from '../src/engine.js';
import { Auth } from '../src/auth.js';
import { createAPI } from '../src/api.js';
import type { ApprovalDecision, ExecutionRequest, Executor, Workspace } from '../src/types.js';

class ControlledExecutor implements Executor {
  runs = 0;
  answers: Array<{ taskId: string; approvalId: string; decision: ApprovalDecision }> = [];
  private resolvers = new Map<string, (value: string) => void>();

  async run(request: ExecutionRequest): Promise<string> {
    this.runs++;
    await request.update({ kind: 'session', threadId: `pi-thread-${this.runs}` });
    await request.update({ kind: 'turn', turnId: `turn-${this.runs}` });
    await request.beforeStart?.();
    await request.update({ kind: 'item', item: { id: 'tool-1', kind: 'tool', tool: 'bash', text: 'echo ok', at: new Date().toISOString(), status: 'completed' } });
    await request.update({ kind: 'output', text: 'streaming output' });
    return new Promise<string>((resolve, reject) => {
      this.resolvers.set(request.task.id, resolve);
      request.signal.addEventListener('abort', () => reject(new Error('cancelled')), { once: true });
    });
  }

  finish(taskId: string, text: string) {
    this.resolvers.get(taskId)?.(text);
    this.resolvers.delete(taskId);
  }

  async answer(taskId: string, approvalId: string, decision: ApprovalDecision) {
    this.answers.push({ taskId, approvalId, decision });
  }

  async cancel(taskId: string) {
    this.resolvers.delete(taskId);
  }
}

async function until(engine: Engine, predicate: (state: Workspace) => boolean) {
  for (let i = 0; i < 400; i++) {
    const state = await engine.snapshot();
    if (predicate(state)) return state;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  throw new Error('Timed out waiting for workspace transition');
}

test('Pi execution persists session before work, streams events, and does not replay after restart', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-core-'));
  const executor = new ControlledExecutor();
  let engine = await new Engine(directory, executor).open();
  try {
    const id = await engine.createTask({ prompt: 'Run check', projectId: null, mode: 'code', agent: 'pi', requestId: 'req-1' });
    // Duplicate requestId is idempotent.
    assert.equal(await engine.createTask({ prompt: 'Run check', projectId: null, mode: 'code', agent: 'pi', requestId: 'req-1' }), id);
    await until(engine, s => s.tasks[0]?.threadId === 'pi-thread-1' && s.tasks[0]?.events.length === 1);
    assert.equal(executor.runs, 1);

    // Simulate process restart while external Pi execution is in flight.
    await engine.close();
    engine = await new Engine(directory, executor).open();
    const state = await until(engine, s => s.tasks[0]?.status === 'interrupted');
    assert.equal(state.tasks[0].status, 'interrupted');
    assert.equal(executor.runs, 1);
  } finally {
    await engine.close();
    await rm(directory, { recursive: true, force: true });
  }
});

test('Core HTTP API serves state, memories, workspaces, metadata updates, and rejects retired agents', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-api-'));
  const executor = new ControlledExecutor();
  const engine = await new Engine(directory, executor).open();
  const auth = new Auth(directory);
  try {
    const app = createAPI(engine, auth);
    const headers = { Authorization: `Bearer ${auth.token}`, 'Content-Type': 'application/json' };

    const badAgent = await app.request('/api/tasks', {
      method: 'POST',
      headers,
      body: JSON.stringify({ prompt: 'hi', agent: 'codex', requestId: 'r-codex' }),
    });
    assert.equal(badAgent.status, 400);

    const created = await app.request('/api/tasks', {
      method: 'POST',
      headers,
      body: JSON.stringify({ prompt: 'Hello Pi', agent: 'pi', requestId: 'r-pi' }),
    });
    assert.equal(created.status, 201);
    const { id } = await created.json() as { id: string };
    await until(engine, s => s.tasks.find(t => t.id === id)?.status === 'running');
    executor.finish(id, 'Done by Pi');
    await until(engine, s => s.tasks.find(t => t.id === id)?.status === 'completed');

    assert.equal((await app.request(`/api/tasks/${id}`, { method: 'PATCH', headers, body: JSON.stringify({ title: 'Renamed', pinned: true, read: true }) })).status, 200);
    const state = await (await app.request('/api/state', { headers })).json() as any;
    assert.equal(state.tasks[0].title, 'Renamed');
    assert.ok(state.tasks[0].pinnedAt);
    assert.equal(state.tasks[0].unread, false);
    assert.deepEqual(state.agents.map((a: any) => a.id), ['pi']);

    assert.equal((await app.request(`/api/tasks/${id}`, { method: 'DELETE', headers })).status, 200);
    assert.equal((await engine.snapshot()).tasks.length, 0);
  } finally {
    auth.close();
    await engine.close();
    await rm(directory, { recursive: true, force: true });
  }
});

test('/api/state supports gzip compression, ETag 304 short-circuit, and strips legacy fields', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-state-opt-'));
  const executor = new ControlledExecutor();
  const engine = await new Engine(directory, executor).open();
  const auth = new Auth(directory);
  try {
    const app = createAPI(engine, auth);
    const headers = { Authorization: `Bearer ${auth.token}`, 'Content-Type': 'application/json' };
    await engine.mutate(s => {
      s.ideas.push({ id: 'large-note', text: '测试笔记内容 '.repeat(200), createdAt: new Date().toISOString(), taskId: null });
      (s as any).titleRequests = { old: true };
    });

    const gzRes = await app.request('/api/state', { headers: { ...headers, 'Accept-Encoding': 'gzip' } });
    assert.equal(gzRes.status, 200);
    assert.equal(gzRes.headers.get('Content-Encoding'), 'gzip');
    const etag = gzRes.headers.get('ETag');
    assert.ok(etag && etag.startsWith('"friday-'));
    const decoded = JSON.parse(gunzipSync(Buffer.from(await gzRes.arrayBuffer())).toString('utf8'));
    assert.equal(decoded.ideas.length, 1);
    assert.equal(decoded.titleRequests, undefined);

    const notModified = await app.request('/api/state', { headers: { ...headers, 'If-None-Match': etag! } });
    assert.equal(notModified.status, 304);

    await engine.mutate(s => { s.memories.push({ id: 'm1', text: '记住这条', updatedAt: new Date().toISOString() }); });
    const changed = await app.request('/api/state', { headers: { ...headers, 'If-None-Match': etag! } });
    assert.equal(changed.status, 200);
    assert.notEqual(changed.headers.get('ETag'), etag);
  } finally {
    auth.close();
    await engine.close();
    await rm(directory, { recursive: true, force: true });
  }
});

test('/api/events?incremental=1 sends only changed tasks and skips unchanged notes/history', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-sse-patch-'));
  const executor = new ControlledExecutor();
  const engine = await new Engine(directory, executor).open();
  const auth = new Auth(directory);
  try {
    const app = createAPI(engine, auth);
    const headers = { Authorization: `Bearer ${auth.token}` };
    await engine.mutate(s => {
      s.ideas.push({ id: 'note-1', text: '不应该被重复发送的笔记正文', createdAt: new Date().toISOString(), taskId: null });
    });
    const initialRev = (await engine.snapshot()).revision;

    const controller = new AbortController();
    const res = await app.request(`/api/events?incremental=1&since=${initialRev}`, { headers, signal: controller.signal });
    assert.equal(res.status, 200);
    const reader = res.body!.getReader();
    let buffer = '';
    const nextFrame = async () => {
      const deadline = Date.now() + 3000;
      while (Date.now() < deadline) {
        const sep = buffer.indexOf('\n\n');
        if (sep >= 0) {
          const frame = buffer.slice(0, sep);
          buffer = buffer.slice(sep + 2);
          return frame;
        }
        const { value, done } = await reader.read();
        if (done) break;
        buffer += new TextDecoder().decode(value);
      }
      throw new Error('Timed out waiting for SSE frame');
    };

    const id = await engine.createTask({ prompt: 'Run incremental check', projectId: null, mode: 'code', agent: 'pi', requestId: 'inc-1' });
    const frame = await nextFrame();
    assert.match(frame, /^event: patch/m);
    const dataLine = frame.split('\n').find(line => line.startsWith('data:'))!;
    const patch = JSON.parse(dataLine.slice(5).trim());
    assert.equal(patch.ideas, undefined, 'Unchanged notes must not be resent in patch');
    assert.equal(patch.projects, undefined);
    assert.equal(patch.memories, undefined);
    assert.ok(Array.isArray(patch.upsertTasks) && patch.upsertTasks.some((t: any) => t.id === id));

    executor.finish(id, 'done');
    await until(engine, s => s.tasks.find(t => t.id === id)?.status === 'completed');
    await engine.deleteTask(id);
    let sawRemoval = false;
    for (let i = 0; i < 6 && !sawRemoval; i++) {
      const f = await nextFrame();
      const line = f.split('\n').find(l => l.startsWith('data:'))!;
      const p = JSON.parse(line.slice(5).trim());
      if (Array.isArray(p.removedTaskIds) && p.removedTaskIds.includes(id)) sawRemoval = true;
    }
    assert.equal(sawRemoval, true);

    controller.abort();
    await reader.cancel().catch(() => {});
  } finally {
    auth.close();
    await engine.close();
    await rm(directory, { recursive: true, force: true });
  }
});
