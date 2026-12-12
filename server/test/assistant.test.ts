import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, symlink, writeFile, stat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, relative } from 'node:path';
import { homedir } from 'node:os';
import { createModels, fauxProvider, fauxAssistantMessage, fauxToolCall, type Credential } from '@earendil-works/pi-ai';
import { BACKGROUND_CONTEXT as context } from '@earendil-works/chord/context';
import type { ConversationId } from '@earendil-works/pi-durable';
import { Engine } from '../src/engine.js';
import { ModelCredentials } from '../src/model.js';
import { Auth } from '../src/auth.js';
import { createAPI } from '../src/api.js';
import type { Executor, Workspace } from '../src/types.js';

const noCodex: Executor = { run: async () => { throw new Error('Pi must not run'); }, answer: async () => {}, cancel: async () => {} };
const input = (requestId: string) => ({ prompt: '请记住我喜欢中文回答，并收集下周整理读书笔记的想法', mode: 'assistant' as const, projectId: null, requestId });
async function until(engine: Engine, predicate: (s: Workspace) => boolean) {
  const limit = Date.now() + 8000;
  while (Date.now() < limit) { const state = await engine.snapshot(); if (predicate(state)) return state; await new Promise(r => setTimeout(r, 10)); }
  throw new Error('State transition timed out: ' + JSON.stringify((await engine.snapshot()).tasks.map(t => ({ status: t.status, error: t.error }))));
}
function model() {
  const faux = fauxProvider({ tokensPerSecond: 100000 }); const models = createModels(); models.setProvider(faux.provider);
  return { faux, options: { models, model: { provider: faux.getModel().provider, modelId: faux.getModel().id } } };
}
test('Friday owns the model/tool loop and persistent conversation without a Codex installation', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-native-')); const { faux, options } = model();
  faux.setResponses([
    fauxAssistantMessage([fauxToolCall('remember', { text: '喜欢中文回答' }), fauxToolCall('save_idea', { text: '下周整理读书笔记' })], { stopReason: 'toolUse' }),
    fauxAssistantMessage('记住了，想法也已保存。'),
    ctx => { assert.ok(JSON.stringify(ctx).includes('记住了，想法也已保存。')); return fauxAssistantMessage('之前你让我记住中文偏好。'); },
  ]);
  let engine = await new Engine(directory, noCodex, options).open();
  const auth = new Auth(directory);
  try {
    const app = createAPI(engine, auth, () => []);
    const response = await app.request('/api/tasks', { method: 'POST', headers: { Authorization: `Bearer ${auth.token}`, 'Content-Type': 'application/json' }, body: JSON.stringify(input('native')) });
    assert.equal(response.status, 201);
    const id = (await response.json()).id;
    let state = await until(engine, s => s.tasks[0]?.status === 'completed');
    assert.equal(state.tasks[0].agent, 'friday'); assert.equal(state.tasks[0].threadId, null);
    assert.ok(state.tasks[0].conversationId); assert.equal(state.memories[0].text, '喜欢中文回答'); assert.equal(state.ideas.length, 1);
    assert.equal(faux.state.callCount, 2); assert.equal(await engine.createTask(input('native')), id);
    assert.equal(state.tasks[0].messages?.filter(m => m.role === 'user').length, 1);
    const conversationId = state.tasks[0].conversationId;
    await engine.close(); engine = await new Engine(directory, noCodex, options).open();
    await engine.createTask({ ...input('continue-native'), prompt: '我之前说过什么？', continueId: id });
    state = await until(engine, s => s.tasks[0].status === 'completed');
    assert.equal(state.tasks[0].conversationId, conversationId);
    assert.equal(state.tasks[0].messages?.filter(m => m.role === 'user').length, 2);
    assert.match(await engine.artifact(id), /中文偏好/);
  } finally { await engine.close(); auth.close(); await rm(directory, { recursive: true, force: true }); }
});

test('A follow-up awaiting input does not reuse the previous answer as its current result', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-follow-up-result-')); const { faux, options } = model();
  faux.setResponses([
    fauxAssistantMessage('上一轮回复'),
    fauxAssistantMessage(fauxToolCall('ask_user', { question: '请补充时间' }), { stopReason: 'toolUse' }),
    fauxAssistantMessage('上一轮回复'),
  ]);
  const engine = await new Engine(directory, noCodex, options).open();
  try {
    const id = await engine.createTask({ ...input('first-answer'), prompt: '第一轮问题' });
    await until(engine, s => s.tasks[0]?.status === 'completed');
    await engine.createTask({ ...input('follow-up-answer'), continueId: id, prompt: '第二轮问题' });
    const waiting = await until(engine, s => s.tasks[0]?.status === 'waiting' && !!s.tasks[0].messages?.some(m => m.tools?.some(t => t.name === 'ask_user')));
    assert.equal(waiting.tasks[0].result, '', 'An unanswered user turn must not inherit an earlier assistant result');
    assert.deepEqual(waiting.tasks[0].messages?.filter(m => m.text).map(m => m.text), ['第一轮问题', '上一轮回复', '第二轮问题']);
    await engine.answer(id, waiting.tasks[0].approvals.find(a => a.state === 'pending')!.id, 'accept', { answer: ['周六'] });
    const done = await until(engine, s => s.tasks[0]?.status === 'completed');
    assert.equal(done.tasks[0].result, '上一轮回复');
    assert.equal(done.tasks[0].messages?.filter(m => m.role === 'assistant' && m.text).length, 2, 'Genuine identical answers in different turns are preserved');
  } finally { await engine.close(); await rm(directory, { recursive: true, force: true }); }
});

test('Native file tools access outside the project and persist explicit approval before writes', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-files-')); const project = await mkdtemp(join(tmpdir(), 'friday-project-')); const outside = await mkdtemp(join(tmpdir(), 'friday-outside-'));
  await writeFile(join(outside, 'secret.txt'), 'private'); await symlink(outside, join(project, 'escape'));
  const { faux, options } = model();
  faux.setResponses([
    fauxAssistantMessage(fauxToolCall('read_file', { path: 'escape/secret.txt' }), { stopReason: 'toolUse' }),
    ctx => { const data = JSON.stringify(ctx); assert.ok(data.includes('private')); return fauxAssistantMessage(fauxToolCall('write_file', { path: 'hello.md', content: 'Hello Friday' }), { stopReason: 'toolUse' }); },
    fauxAssistantMessage('文件写好了。'),
  ]);
  const engine = await new Engine(directory, noCodex, options).open();
  try {
    await engine.mutate(s => { s.projects.push({ id: 'project', name: 'Project', path: project, context: '' }); });
    const id = await engine.createTask({ ...input('write'), mode: 'code', projectId: 'project' });
    const state = await until(engine, s => s.tasks[0]?.status === 'waiting');
    await assert.rejects(readFile(join(project, 'hello.md')), /ENOENT/);
    const approval = state.tasks[0].approvals.find(a => a.state === 'pending')!;
    assert.equal(approval.detail, 'Hello Friday');
    await engine.answer(id, approval.id, 'accept', {});
    await until(engine, s => s.tasks[0].status === 'completed');
    assert.equal(await readFile(join(project, 'hello.md'), 'utf8'), 'Hello Friday');
  } finally { await engine.close(); await Promise.all([directory, project, outside].map(p => rm(p, { recursive: true, force: true }))); }
});

test('Native continuation retains the chosen base directory and host file access after Workspace deletion', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-native-deleted-')); const project = await mkdtemp(join(tmpdir(), 'friday-retained-project-'));
  const outside = await mkdtemp(join(tmpdir(), 'friday-retained-outside-'));
  await writeFile(join(project, 'keep.txt'), 'Retained content');
  await writeFile(join(outside, 'secret.txt'), 'outside-secret'); await symlink(outside, join(project, 'escape'));
  const { faux, options } = model();
  faux.setResponses([
    fauxAssistantMessage('Ready.'),
    ctx => {
      assert.match(JSON.stringify(ctx), /workspaceDirectory/);
      return fauxAssistantMessage(fauxToolCall('read_file', { path: 'escape/secret.txt' }), { stopReason: 'toolUse' });
    },
    ctx => {
      assert.ok(JSON.stringify(ctx).includes('outside-secret'));
      return fauxAssistantMessage(fauxToolCall('read_file', { path: 'keep.txt' }), { stopReason: 'toolUse' });
    },
    ctx => { assert.match(JSON.stringify(ctx), /Retained content/); return fauxAssistantMessage('Read the original directory.'); },
  ]);
  const engine = await new Engine(directory, noCodex, options).open();
  try {
    await engine.mutate(s => s.projects.push({ id: 'project', name: 'Project', path: project, context: '' }));
    const id = await engine.createTask({ ...input('chosen'), mode: 'auto', projectId: 'project' });
    const before = await until(engine, s => s.tasks[0]?.status === 'completed');
    await engine.mutate(s => { s.projects = []; });
    await engine.createTask({ ...input('continue-deleted'), mode: 'auto', projectId: 'project', continueId: id, prompt: 'Read the original directory' });
    const state = await until(engine, s => s.tasks[0]?.result === 'Read the original directory.');
    assert.equal(state.tasks[0].conversationId, before.tasks[0].conversationId);
    assert.equal(state.tasks[0].cwd, project);
  } finally { await engine.close(); await Promise.all([directory, project, outside].map(p => rm(p, { recursive: true, force: true }))); }
});

test('Direct conversation can explicitly request a project, release the queue, and resume the same conversation after selection', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-native-workspace-')); const project = await mkdtemp(join(tmpdir(), 'friday-native-project-'));
  const { faux, options } = model(); let codexCalls = 0;
  const executor: Executor = { ...noCodex, run: async () => { codexCalls++; throw new Error('Unexpected delegation'); } };
  faux.setResponses([
    ctx => { assert.match(JSON.stringify(ctx), /explicitly delegated/); return fauxAssistantMessage(fauxToolCall('read_file', { projectId: 'existing', path: 'draft.md' }), { stopReason: 'toolUse' }); },
    ctx => { assert.match(JSON.stringify(ctx), /ENOENT/); return fauxAssistantMessage([{ type: 'text', text: '请选择要保存文件的目录。' }, fauxToolCall('friday_request_workspace', { reason: '需要你选择保存文件的目录' })], { stopReason: 'toolUse' }); },
    ctx => { const data = JSON.stringify(ctx); assert.match(data, /请创建 draft.md/); assert.ok(data.includes(project)); return fauxAssistantMessage(fauxToolCall('write_file', { path: 'draft.md', content: 'Friday owns this conversation.' }), { stopReason: 'toolUse' }); },
    fauxAssistantMessage('已创建 draft.md。'),
    fauxAssistantMessage(fauxToolCall('save_idea', { text: '下周整理笔记，先不执行' }), { stopReason: 'toolUse' }),
    fauxAssistantMessage('记下了。'),
  ]);
  let engine = await new Engine(directory, executor, options).open(); const auth = new Auth(directory);
  let app = createAPI(engine, auth, () => []);
  const request = (path: string, body: unknown) => app.request(path, { method: 'POST', headers: { Authorization: `Bearer ${auth.token}`, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  try {
    await engine.mutate(s => { s.projects.push({ id: 'existing', name: 'Project', path: project, context: '' }); });
    await request('/api/ideas', { id: 'delegated', text: '请创建 draft.md' });
    const created = await request('/api/tasks', { prompt: '请创建 draft.md', ideaId: 'delegated', requestId: 'direct' });
    assert.equal(created.status, 201); const id = (await created.json()).id;
    assert.equal((await (await request('/api/tasks', { prompt: '请创建 draft.md', ideaId: 'delegated', requestId: 'second-click' })).json()).id, id);
    let state = await until(engine, s => s.tasks[0]?.status === 'needs_project');
    const conversationId = state.tasks[0].conversationId;
    assert.equal(state.tasks[0].mode, 'auto'); assert.equal(state.tasks[0].artifact, null); assert.equal(faux.state.callCount, 2);
    await engine.close(); engine = await new Engine(directory, executor, options).open(); app = createAPI(engine, auth, () => []);
    const selection = { projectId: 'existing', requestId: 'select' };
    assert.equal((await request(`/api/tasks/${id}/workspace`, selection)).status, 200);
    assert.equal((await request(`/api/tasks/${id}/workspace`, selection)).status, 200);
    state = await until(engine, s => s.tasks[0].status === 'waiting');
    await assert.rejects(readFile(join(project, 'draft.md')), /ENOENT/);
    await engine.answer(id, state.tasks[0].approvals.find(a => a.state === 'pending')!.id, 'accept', {});
    state = await until(engine, s => s.tasks[0].status === 'completed');
    const capture = await request('/api/session/message', { text: '下周整理笔记，先记下不要执行', requestId: 'capture' });
    assert.equal((await capture.json()).id, id);
    state = await until(engine, s => s.tasks[0].status === 'completed' && s.ideas.length === 2);
    assert.equal(state.tasks[0].conversationId, conversationId); assert.equal(state.tasks[0].workspaceRequest, null);
    assert.equal(state.tasks[0].messages?.filter(m => m.role === 'user').length, 3);
    assert.equal(state.ideas.length, 2); assert.equal(state.ideas.find(i => i.id !== 'delegated')?.taskId, null);
    assert.equal(await readFile(join(project, 'draft.md'), 'utf8'), 'Friday owns this conversation.');
    assert.equal(codexCalls, 0); assert.equal(faux.state.callCount, 6);
  } finally { await engine.close(); auth.close(); await Promise.all([directory, project].map(p => rm(p, { recursive: true, force: true }))); }
});

test('Friday resumes a pending question after restart and cancels its own model run', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-question-')); const { faux, options } = model();
  faux.setResponses([fauxAssistantMessage(fauxToolCall('ask_user', { question: '哪天整理？' }), { stopReason: 'toolUse' }), fauxAssistantMessage('周六整理。'), fauxAssistantMessage(fauxToolCall('ask_user', { question: '还要做什么？' }), { stopReason: 'toolUse' })]);
  let engine = await new Engine(directory, noCodex, options).open();
  try {
    const id = await engine.createTask(input('question'));
    const waiting = await until(engine, s => s.tasks[0]?.status === 'waiting');
    const approvalId = waiting.tasks[0].approvals[0].id;
    await engine.close(); engine = await new Engine(directory, noCodex, options).open();
    await until(engine, s => s.tasks[0].status === 'waiting');
    await engine.answer(id, approvalId, 'accept', { answer: ['周六'] });
    await until(engine, s => s.tasks[0].status === 'completed');
    assert.equal(faux.state.callCount, 2);
    await engine.createTask({ ...input('cancel'), continueId: id });
    await until(engine, s => s.tasks[0].status === 'waiting');
    await engine.cancel(id); assert.equal((await engine.snapshot()).tasks[0].status, 'cancelled');
  } finally { await engine.close(); await rm(directory, { recursive: true, force: true }); }
});

test('Credential storage stays private and paired devices cannot change provider settings', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-oauth-')); const engine = await new Engine(directory).open(); const auth = new Auth(directory);
  try {
    const file = join(directory, 'test-auth.json'); const store = new ModelCredentials(file);
    const credential: Credential = { type: 'oauth', access: 'test-access', refresh: 'test-refresh', expires: 100 };
    await store.modify('openai', async () => credential);
    await Promise.all(Array.from({ length: 3 }, () => store.modify('openai', async value => ({ ...credential, expires: Number((value as any).expires) + 1 }))));
    assert.equal((await store.read('openai') as any).expires, 103); assert.equal((await stat(file)).mode & 0o777, 0o600);
    assert.deepEqual(await store.list(), [{ providerId: 'openai', type: 'oauth' }]);
    const app = createAPI(engine, auth, () => []); const paired = auth.pair(auth.createPairing().code, 'phone', 'test');
    const headers = { Authorization: `Bearer ${paired.token}`, 'Content-Type': 'application/json' };
    const state = await (await app.request('/api/model', { headers })).json();
    assert.equal(state.connected, false); assert.equal(state.login, undefined);
    assert.equal((await app.request('/api/model/key', { method: 'PUT', headers, body: '{}' })).status, 403);
  } finally { await engine.close(); auth.close(); await rm(directory, { recursive: true, force: true }); }
});

test('Interrupted delegated side effects are not replayed by the native loop', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-delegation-')); const { faux, options } = model();
  let calls = 0;
  const executor: Executor = { ...noCodex, run: async request => {
    calls++; await request.update({ kind: 'session', threadId: 'persist-before-work' });
    await request.beforeStart?.();
    await writeFile(join(directory, 'side-effect'), 'already done');
    request.signal.throwIfAborted();
    await new Promise<void>((_resolve, reject) => request.signal.addEventListener('abort', () => reject(new Error('interrupted')), { once: true }));
    return 'unreachable';
  } };
  faux.setResponses([
    fauxAssistantMessage(fauxToolCall('delegate_pi', { task: 'Implement the requested change' }), { stopReason: 'toolUse' }),
    fauxAssistantMessage('已交给 Pi 在后台执行。'),
    ctx => { assert.match(JSON.stringify(ctx), /interrupted/i); return fauxAssistantMessage('外部调用已中断，需要先核对结果。'); },
  ]);
  let engine = await new Engine(directory, executor, options).open();
  try {
    await engine.mutate(s => { s.projects.push({ id: 'project', name: 'Project', path: directory, context: '' }); });
    const id = await engine.createTask({ ...input('delegate'), mode: 'code', projectId: 'project' });
    const waiting = await until(engine, s => s.tasks[0]?.status === 'waiting');
    assert.equal(calls, 0);
    await engine.answer(id, waiting.tasks[0].approvals[0].id, 'accept', {});
    await until(engine, s => s.tasks[0]?.status === 'completed' && s.tasks.some(t => t.parentId === id && t.threadId === 'persist-before-work'));
    await engine.close(); engine = await new Engine(directory, executor, options).open();
    await until(engine, s => s.tasks[0]?.status === 'completed' && s.tasks[0].result === '外部调用已中断，需要先核对结果。');
    const child = (await engine.snapshot()).tasks.find(t => t.parentId === id)!;
    assert.equal(child.agent, 'pi'); assert.equal(child.status, 'interrupted');
    assert.equal((await engine.snapshot()).tasks[0].threadId, null);
    assert.equal(calls, 1); assert.equal(await readFile(join(directory, 'side-effect'), 'utf8'), 'already done');
  } finally { await engine.close(); await rm(directory, { recursive: true, force: true }); }
});

test('A project edit made while approval is pending is preserved', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-edit-race-')); const { faux, options } = model();
  const file = join(directory, 'draft.md'); await writeFile(file, 'original');
  faux.setResponses([fauxAssistantMessage(fauxToolCall('write_file', { path: 'draft.md', content: 'proposed replacement' }), { stopReason: 'toolUse' }),
    ctx => { assert.match(JSON.stringify(ctx), /等待授权期间文件发生变化/); return fauxAssistantMessage('保留了你的最新修改。'); }]);
  const engine = await new Engine(directory, noCodex, options).open();
  try {
    await engine.mutate(s => { s.projects.push({ id: 'project', name: 'Project', path: directory, context: '' }); });
    const id = await engine.createTask({ ...input('edit-race'), mode: 'code', projectId: 'project' });
    const state = await until(engine, s => s.tasks[0]?.status === 'waiting');
    await writeFile(file, 'new user content');
    await engine.answer(id, state.tasks[0].approvals[0].id, 'accept', {});
    await until(engine, s => s.tasks[0].status === 'completed');
    assert.equal(await readFile(file, 'utf8'), 'new user content');
  } finally { await engine.close(); await rm(directory, { recursive: true, force: true }); }
});

test('Friday delegates to Pi asynchronously without blocking chat and reports its result when finished', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-child-result-')); const { faux, options } = model();
  let calls = 0;
  let releasePi!: (value: string) => void;
  const executor: Executor = { ...noCodex, run: async request => {
    calls++; assert.equal(request.task.agent, 'pi'); assert.ok(request.task.parentId);
    await request.update({ kind: 'session', threadId: 'child-thread' });
    return new Promise<string>(resolve => { releasePi = resolve; });
  } };
  faux.setResponses([
    fauxAssistantMessage(fauxToolCall('delegate_pi', { task: 'Implement this change' }), { stopReason: 'toolUse' }),
    fauxAssistantMessage('已交给 Pi 在后台执行，你可以继续聊别的。'),
    fauxAssistantMessage('没问题，这边可以继续聊。'),
    ctx => { assert.match(JSON.stringify(ctx), /Pi child result/); return fauxAssistantMessage('Friday 已核对任务结果。'); },
  ]);
  const engine = await new Engine(directory, executor, options).open();
  try {
    await engine.mutate(s => { s.projects.push({ id: 'project', name: 'Project', path: directory, context: '' }); });
    const id = await engine.createTask({ ...input('child-result'), mode: 'code', projectId: 'project' });
    let state = await until(engine, s => s.tasks.find(t => t.id === id)?.status === 'waiting');
    assert.equal(calls, 0); assert.equal(state.tasks.length, 1);
    await engine.answer(id, state.tasks[0].approvals[0].id, 'accept', {});
    state = await until(engine, s => s.tasks.find(t => t.id === id)?.status === 'completed' && s.tasks.some(t => t.parentId === id && t.status === 'running'));
    assert.equal(state.tasks.find(t => t.id === id)?.result, '已交给 Pi 在后台执行，你可以继续聊别的。');

    // Main session remains interactive while Pi runs in the background.
    await engine.createTask({ prompt: '后台跑着的时候聊一句别的', projectId: null, mode: 'auto', requestId: 'chat-while-pi-runs' });
    state = await until(engine, s => s.tasks.find(t => t.id === id)?.status === 'completed' && s.tasks.find(t => t.id === id)?.result === '没问题，这边可以继续聊。');

    // Finish background Pi task and verify Friday automatically reports back.
    releasePi('Pi child result');
    state = await until(engine, s => s.tasks.find(t => t.id === id)?.status === 'completed' && s.tasks.find(t => t.id === id)?.result === 'Friday 已核对任务结果。');
    const main = state.tasks.find(t => t.id === id)!; const child = state.tasks.find(t => t.parentId === id)!;
    assert.equal(main.agent, 'friday'); assert.ok(main.conversationId); assert.equal(main.threadId, null);
    assert.equal(main.result, 'Friday 已核对任务结果。');
    assert.equal(child.agent, 'pi'); assert.equal(child.threadId, 'child-thread'); assert.equal(child.status, 'completed');
    assert.equal(child.result, 'Pi child result'); assert.equal(child.conversationId, undefined); assert.equal(calls, 1);
  } finally { await engine.close(); await rm(directory, { recursive: true, force: true }); }
});

test('Single session supports new topic context reset, flexible workspace switching, and migrates legacy conversations keeping latest', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-single-session-'));
  const projectA = await mkdtemp(join(tmpdir(), 'friday-proj-a-'));
  const { faux, options } = model();
  faux.setResponses([
    fauxAssistantMessage('记下了第一轮秘密暗号：ALPHA-99。'),
    ctx => {
      assert.doesNotMatch(JSON.stringify(ctx), /ALPHA-99/);
      return fauxAssistantMessage('这是全新的话题，不带之前上下文。');
    },
  ]);
  let engine = await new Engine(directory, noCodex, options).open();
  const auth = new Auth(directory);
  try {
    await engine.mutate(s => {
      s.projects.push({ id: 'proj-a', name: 'Project A', path: projectA, context: '' });
      s.tasks.push(
        { id: 'old-1', title: 'Old 1', prompt: 'old', projectId: null, cwd: directory, agent: 'friday', mode: 'auto', status: 'completed', createdAt: '2026-01-01T00:00:00.000Z', updatedAt: '2026-01-01T00:00:00.000Z', durableId: null, threadId: null, turnId: null, result: 'r1', error: null, events: [], approvals: [], artifact: null, lastRequestId: 'o1', messages: [{ id: 'm1', role: 'user', text: 'old-1' }] },
        { id: 'old-latest', title: 'Latest', prompt: 'latest', projectId: null, cwd: directory, agent: 'friday', mode: 'auto', status: 'completed', createdAt: '2026-01-02T00:00:00.000Z', updatedAt: '2026-01-02T00:00:00.000Z', durableId: null, threadId: null, turnId: null, result: 'r2', error: null, events: [], approvals: [], artifact: null, lastRequestId: 'o2', messages: [{ id: 'm2', role: 'user', text: 'latest-msg' }] },
      );
    });
    await engine.close();
    engine = await new Engine(directory, noCodex, options).open();
    const migrated = await engine.snapshot();
    const mainMigrated = migrated.tasks.find(t => t.id === 'friday-main')!;
    assert.ok(mainMigrated);
    assert.equal(mainMigrated.messages?.[0]?.text, 'latest-msg');
    assert.ok(migrated.tasks.find(t => t.id === 'old-1')?.archivedAt);

    // Recreate a clean session with real conversationId for new-topic test.
    await engine.mutate(s => { s.tasks = []; });
    const app = createAPI(engine, auth, () => []);
    const headers = { Authorization: `Bearer ${auth.token}`, 'Content-Type': 'application/json' };
    const first = await app.request('/api/session/message', { method: 'POST', headers, body: JSON.stringify({ text: '暗号是 ALPHA-99', requestId: 'topic-1' }) });
    assert.equal(first.status, 200);
    assert.equal((await first.json()).id, 'friday-main');
    const afterFirst = await until(engine, s => s.tasks[0]?.status === 'completed');
    const firstConvId = afterFirst.tasks[0].conversationId;

    assert.equal((await app.request('/api/session/workspace', { method: 'PUT', headers, body: JSON.stringify({ projectId: 'proj-a' }) })).status, 200);
    assert.equal((await engine.snapshot()).tasks[0].projectId, 'proj-a');
    assert.equal((await app.request('/api/session/workspace', { method: 'PUT', headers, body: JSON.stringify({ projectId: null }) })).status, 200);
    assert.equal((await engine.snapshot()).tasks[0].projectId, null);

    assert.equal((await app.request('/api/session/new-topic', { method: 'POST', headers, body: JSON.stringify({}) })).status, 200);
    const afterTopic = await engine.snapshot();
    assert.notEqual(afterTopic.tasks[0].conversationId, firstConvId);
    assert.equal(afterTopic.tasks[0].messages?.at(-1)?.role, 'divider');
    assert.equal(afterTopic.tasks[0].messages?.at(-1)?.text, '新话题');

    await app.request('/api/session/message', { method: 'POST', headers, body: JSON.stringify({ text: '你记得刚才的暗号吗？', requestId: 'topic-2' }) });
    const afterSecond = await until(engine, s => s.tasks[0]?.status === 'completed' && s.tasks[0].result === '这是全新的话题，不带之前上下文。');
    assert.ok(afterSecond.tasks[0].messages?.some(m => m.text === '暗号是 ALPHA-99'), 'Visible timeline retains prior messages across divider');
    assert.ok(afterSecond.tasks[0].messages?.some(m => m.role === 'divider'));
    assert.equal(afterSecond.tasks[0].messages?.at(-1)?.text, '这是全新的话题，不带之前上下文。');
  } finally { await engine.close(); auth.close(); await Promise.all([directory, projectA].map(p => rm(p, { recursive: true, force: true }))); }
});


test('Bounded Durable views retain the last 100 chat messages across a tool-heavy history and reopen', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-history-window-'));
  const { faux, options } = model();
  faux.setResponses([fauxAssistantMessage('First answer'), fauxAssistantMessage('After reopen')]);
  let engine = await new Engine(directory, noCodex, options).open();
  try {
    const id = await engine.createTask(input('window-first'));
    const state = await until(engine, s => s.tasks[0]?.status === 'completed');
    const conversation = (await engine.harness.conversation(state.tasks[0].conversationId as ConversationId, context))!;
    for (let i = 0; i < 110; i++) await conversation.submit({ type: 'write', entry: {
      kind: 'test.history', model: [{ role: 'user', content: `historical-${i}`, timestamp: i }],
    } }, context);
    // Non-message entries count toward the watch window, but not the chat limit.
    for (let i = 0; i < 210; i++) await conversation.submit({ type: 'write', entry: { kind: 'test.output', data: { index: i } } }, context);
    await engine.close(); engine = await new Engine(directory, noCodex, options).open();
    await engine.createTask({ ...input('window-next'), continueId: id });
    const done = await until(engine, s => s.tasks[0]?.status === 'completed');
    assert.equal(done.tasks[0].messages?.length, 100);
    assert.equal(done.tasks[0].messages?.[0].text, 'historical-12');
    assert.equal(done.tasks[0].messages?.at(-1)?.text, 'After reopen');
    assert.equal(faux.state.callCount, 2);
  } finally { await engine.close(); await rm(directory, { recursive: true, force: true }); }
});


test('Personal Workspace is configurable and persistent; unassociated conversations access host files immediately', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-personal-workspace-'));
  const outside = await mkdtemp(join(tmpdir(), 'friday-personal-external-'));
  const { faux, options } = model();
  await writeFile(join(outside, '.env'), 'test-fixture-not-a-secret');
  faux.setResponses([
    fauxAssistantMessage(fauxToolCall('list_files', {}), { stopReason: 'toolUse' }),
    fauxAssistantMessage(fauxToolCall('read_file', { path: join(outside, '.env') }), { stopReason: 'toolUse' }),
    ctx => { assert.match(JSON.stringify(ctx), /test-fixture-not-a-secret/); return fauxAssistantMessage(fauxToolCall('write_file', { path: join(outside, 'written.txt'), content: 'outside write' }), { stopReason: 'toolUse' }); },
    fauxAssistantMessage(fauxToolCall('save_note', { title: 'Personal note', content: 'In the default workspace' }), { stopReason: 'toolUse' }),
    fauxAssistantMessage('Default workspace ready.'),
    fauxAssistantMessage(fauxToolCall('read_file', { path: '.env' }), { stopReason: 'toolUse' }),
    ctx => { assert.match(JSON.stringify(ctx), /test-fixture-not-a-secret/); return fauxAssistantMessage('Configured workspace ready.'); },
  ]);
  let engine = await new Engine(directory, noCodex, options).open();
  const auth = new Auth(directory);
  try {
    const initial = await engine.personalWorkspace.settings();
    assert.equal(initial.path, join(directory, 'workspace'));
    const id = await engine.createTask({ ...input('personal-default'), mode: 'auto' });
    const waiting = await until(engine, s => s.tasks[0]?.status === 'waiting');
    assert.equal(waiting.tasks[0].projectId, null);
    assert.equal(waiting.tasks[0].workspaceRequest, null);
    await assert.rejects(readFile(join(outside, 'written.txt')), /ENOENT/);
    await engine.answer(id, waiting.tasks[0].approvals.find(a => a.state === 'pending')!.id, 'accept', {});
    const complete = await until(engine, s => s.tasks[0]?.status === 'completed');
    assert.equal(await readFile(join(outside, 'written.txt'), 'utf8'), 'outside write');
    const { readdir, realpath } = await import('node:fs/promises');
    const originalCwd = complete.tasks[0].cwd;
    assert.equal(originalCwd, await realpath(initial.path));
    const note = (await readdir(originalCwd)).find(name => name.startsWith('note-'))!;
    assert.match(await readFile(join(originalCwd, note), 'utf8'), /In the default workspace/);
    const app = createAPI(engine, auth, () => []);
    const paired = auth.pair(auth.createPairing().code, 'phone', 'test-workspace');
    const put = (token: string, body: unknown) => app.request('/api/personal-workspace', { method: 'PUT', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
    assert.equal((await put(paired.token, { path: outside, expectedVersion: 0 })).status, 403);
    await assert.rejects(engine.personalWorkspace.save({ path: 'relative-path', expectedVersion: 0 }), /绝对路径/);
    await assert.rejects(engine.personalWorkspace.save({ path: join(outside, '.env'), expectedVersion: 0 }), /目录/);
    const response = await put(auth.token, { path: outside, expectedVersion: 0 });
    assert.equal(response.status, 200);
    assert.equal((await response.json()).path, await realpath(outside));
    await assert.rejects(engine.personalWorkspace.save({ path: directory, expectedVersion: 0 }), /重新加载/);
    assert.equal((await engine.snapshot()).tasks[0].cwd, originalCwd, 'Changing settings must not retarget an existing turn');
    await engine.close(); engine = await new Engine(directory, noCodex, options).open();
    assert.equal((await engine.personalWorkspace.settings()).path, await realpath(outside));
    await engine.createTask({ ...input('personal-followup'), mode: 'auto', continueId: id });
    const continued = await until(engine, s => s.tasks[0]?.result === 'Configured workspace ready.');
    assert.equal(continued.tasks[0].cwd, await realpath(outside));
    assert.equal(continued.tasks[0].conversationId, complete.tasks[0].conversationId);
    assert.match(await readFile(join(originalCwd, note), 'utf8'), /In the default workspace/);
  } finally { await engine.close(); auth.close(); await Promise.all([directory, outside].map(path => rm(path, { recursive: true, force: true }))); }
});

test('Personal file path resolution accepts home and parent traversal', async () => {
  const { expandHome } = await import('../src/personal-workspace.js');
  assert.equal(expandHome('~/Documents'), join(homedir(), 'Documents'));
  assert.equal(expandHome('~'), homedir());
  const directory = await mkdtemp(join(tmpdir(), 'friday-personal-relative-'));
  const { faux, options } = model();
  await writeFile(join(directory, 'outside.txt'), 'parent directory content');
  faux.setResponses([
    fauxAssistantMessage(fauxToolCall('read_file', { path: '../outside.txt' }), { stopReason: 'toolUse' }),
    ctx => { assert.match(JSON.stringify(ctx), /parent directory content/); return fauxAssistantMessage(fauxToolCall('read_file', { path: '~/' + relative(homedir(), join(directory, 'outside.txt')) }), { stopReason: 'toolUse' }); },
    ctx => { assert.match(JSON.stringify(ctx), /parent directory content/); return fauxAssistantMessage('Read host files.'); },
  ]);
  const engine = await new Engine(directory, noCodex, options).open();
  try {
    await engine.createTask({ ...input('relative-files'), mode: 'auto' });
    await until(engine, s => s.tasks[0]?.result === 'Read host files.');
  } finally { await engine.close(); await rm(directory, { recursive: true, force: true }); }
});

test('FridayAssistant system prompt exposes friday-ui visual card protocol', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-visual-prompt-'));
  const { faux, options } = model();
  let seenPrompt = '';
  faux.setResponses([
    ctx => {
      const system = ctx.messages.find(m => m.role === 'system') as { sections?: { identity?: string } } | undefined;
      seenPrompt = system?.sections?.identity ?? JSON.stringify(ctx);
      return fauxAssistantMessage('```friday-ui\n{"type":"metrics","items":[{"label":"速度","value":"110 t/s"}]}\n```');
    },
  ]);
  const engine = await new Engine(directory, noCodex, options).open();
  try {
    await engine.createTask({ ...input('visual-card-prompt'), prompt: '评价一下模型性能', mode: 'assistant' });
    const state = await until(engine, s => s.tasks[0]?.status === 'completed');
    assert.match(seenPrompt, /friday-ui/);
    assert.match(seenPrompt, /"type":"tiers"/);
    assert.match(seenPrompt, /"type":"metrics"/);
    assert.match(seenPrompt, /"type":"bars"/);
    assert.match(seenPrompt, /"type":"flow"/);
    assert.match(state.tasks[0].result, /```friday-ui/);
  } finally { await engine.close(); await rm(directory, { recursive: true, force: true }); }
});

test('Empty thinking-only response ending with stopReason length fails visibly instead of silently succeeding', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-length-empty-'));
  const { faux, options } = model();
  faux.setResponses([
    fauxAssistantMessage([{ type: 'thinking', thinking: 'User' }], { stopReason: 'length' }),
  ]);
  const engine = await new Engine(directory, noCodex, options).open();
  try {
    await engine.createTask({ ...input('empty-length'), prompt: 'hi', mode: 'assistant' });
    const state = await until(engine, s => ['completed', 'failed'].includes(s.tasks[0]?.status ?? ''));
    assert.equal(state.tasks[0].status, 'failed');
    assert.match(state.tasks[0].error ?? '', /长度上限|新话题/);
  } finally { await engine.close(); await rm(directory, { recursive: true, force: true }); }
});
