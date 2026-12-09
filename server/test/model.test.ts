import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createModels, fauxProvider, fauxAssistantMessage } from '@earendil-works/pi-ai';
import { Engine } from '../src/engine.js';
import type { Executor, Workspace } from '../src/types.js';

async function until(engine: Engine, predicate: (state: Workspace) => boolean) {
  for (let i = 0; i < 500; i++) {
    const state = await engine.snapshot();
    if (predicate(state)) return state;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  throw new Error('Task did not settle');
}

test('Default main conversation stays Friday and preserves conversation across restart', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-provider-boundary-'));
  const faux = fauxProvider({ tokensPerSecond: 100000 });
  faux.setResponses([fauxAssistantMessage('Friday 的回复'), fauxAssistantMessage('Friday 继续回复')]);
  let piCalls = 0;
  const executor: Executor = {
    run: async () => { piCalls++; throw new Error('Main chat must not invoke Pi'); },
    answer: async () => {},
    cancel: async () => {},
  };
  const open = async () => {
    const engine = new Engine(directory, executor);
    engine.modelConnection.models.setProvider(faux.provider);
    Object.assign(engine.modelConnection.model, { provider: faux.getModel().provider, modelId: faux.getModel().id });
    engine.modelConnection.ready = async () => {};
    return engine.open();
  };
  let engine = await open();
  try {
    const id = await engine.createTask({ prompt: '你好', projectId: null, mode: 'auto', requestId: 'main' });
    let state = await until(engine, s => s.tasks[0].status === 'completed');
    const conversationId = state.tasks[0].conversationId;
    assert.equal(state.tasks[0].agent, 'friday');
    assert.ok(conversationId);
    assert.equal(state.tasks[0].threadId, null);

    await engine.close();
    engine = await open();
    await engine.createTask({ prompt: '继续', projectId: null, mode: 'auto', requestId: 'next', continueId: id });
    state = await until(engine, s => s.tasks[0].status === 'completed');
    assert.equal(state.tasks[0].agent, 'friday');
    assert.equal(state.tasks[0].conversationId, conversationId);
    assert.equal(state.tasks[0].messages?.filter(m => m.role === 'user').length, 2);
    assert.equal(piCalls, 0);
  } finally {
    await engine.close();
    await rm(directory, { recursive: true, force: true });
  }
});

test('A running Pi execution does not block Friday main conversation', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-separate-lanes-'));
  const faux = fauxProvider({ tokensPerSecond: 100000 });
  const models = createModels();
  models.setProvider(faux.provider);
  faux.setResponses([fauxAssistantMessage('Friday 仍然可以回复')]);
  const executor: Executor = {
    run: async ({ signal, update }) => {
      await update({ kind: 'session', threadId: 'independent-pi-thread' });
      await new Promise<void>((_resolve, reject) => signal.addEventListener('abort', () => reject(new Error('cancelled')), { once: true }));
      return '';
    },
    answer: async () => {},
    cancel: async () => {},
  };
  const engine = await new Engine(directory, executor, {
    models,
    model: { provider: faux.getModel().provider, modelId: faux.getModel().id },
  }).open();
  try {
    const local = await engine.createTask({ prompt: 'Inspect', projectId: null, mode: 'code', agent: 'pi', requestId: 'local' });
    await until(engine, s => s.tasks.find(t => t.id === local)?.threadId === 'independent-pi-thread');
    const main = await engine.createTask({ prompt: '你好 Friday', projectId: null, mode: 'auto', requestId: 'main' });
    const state = await until(engine, s => s.tasks.find(t => t.id === main)?.status === 'completed');
    assert.equal(state.tasks.find(t => t.id === local)?.status, 'running');
    assert.equal(state.tasks.find(t => t.id === main)?.agent, 'friday');
    await engine.cancel(local);
  } finally {
    await engine.close();
    await rm(directory, { recursive: true, force: true });
  }
});
