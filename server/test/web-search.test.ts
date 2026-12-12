import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, stat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createModels, fauxAssistantMessage, fauxProvider, fauxToolCall } from '@earendil-works/pi-ai';
import { WebSearchConnection } from '../src/web-search.js';
import { assistantTranscript } from '../src/assistant-transcript.js';
import { Engine } from '../src/engine.js';
import { Auth } from '../src/auth.js';
import { createAPI } from '../src/api.js';
import type { Executor, Workspace } from '../src/types.js';

const noExecutor: Executor = {
  run: async () => { throw new Error('Pi must not run'); },
  answer: async () => {},
  cancel: async () => {},
};

const tempDir = () => mkdtemp(join(tmpdir(), 'friday-web-search-'));

async function until(engine: Engine, predicate: (state: Workspace) => boolean) {
  const deadline = Date.now() + 8000;
  while (Date.now() < deadline) {
    const state = await engine.snapshot();
    if (predicate(state)) return state;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  throw new Error('Timed out waiting for engine state');
}

test('WebSearchConnection validates, persists with 0600 mode, reuses key, toggles and clears safely', async () => {
  const root = await tempDir();
  const requests: { url: string; auth: string | null; body: Record<string, any> }[] = [];
  const mockFetch: typeof fetch = async (input, init) => {
    const url = String(input);
    const auth = new Headers(init?.headers).get('Authorization');
    assert.equal(init?.redirect, 'error');
    const body = JSON.parse(String(init?.body ?? '{}'));
    requests.push({ url, auth, body });
    if (url.endsWith('/search')) {
      return Response.json({
        answer: '深圳近期有一场聚焦 Personal Agent 的活动。',
        results: [
          {
            title: 'AI创业秘聊局08期',
            url: 'https://events.example/personal-agent',
            content: '12月4日在南山区举办 Personal Agent 分享活动。',
            favicon: 'https://events.example/favicon.ico',
            published_date: '2026-12-01',
            score: 0.9876,
          },
          {
            title: '无效链接应被过滤',
            url: 'javascript:alert(1)',
            content: 'bad',
          },
        ],
        images: [
          { url: 'https://cdn.example/poster.jpg', description: '活动海报' },
          'ftp://ignored.example/file.png',
        ],
      });
    }
    if (url.endsWith('/extract')) {
      return Response.json({
        results: [{ url: 'https://events.example/personal-agent', raw_content: '# 活动详情\n地点：深圳南山区' }],
        failed_results: [],
      });
    }
    return new Response('not found', { status: 404 });
  };

  let search = new WebSearchConnection(root, mockFetch);
  try {
    assert.deepEqual(await search.status(), { provider: 'tavily', enabled: false, configured: false, connected: false });
    await assert.rejects(search.save({ enabled: true }), /API Key/);

    const saved = await search.save({ enabled: true, apiKey: 'tvly-test-secret-key' });
    assert.deepEqual(saved, { provider: 'tavily', enabled: true, configured: true, connected: true });
    assert.ok(!JSON.stringify(saved).includes('tvly-test-secret-key'));
    assert.equal((await stat(join(root, 'web-search.json'))).mode & 0o777, 0o600);
    assert.equal(requests.length, 1);
    assert.equal(requests[0]!.auth, 'Bearer tvly-test-secret-key');

    // Restart and verify restoration.
    await search.close();
    search = new WebSearchConnection(root, mockFetch);
    await search.open();
    assert.equal((await search.status()).connected, true);

    // Search with images and extract.
    const found = await search.search({ query: '深圳 Personal Agent 活动', topic: 'news', timeRange: 'month', maxResults: 5, includeImages: true });
    assert.equal(requests.at(-1)?.body.include_favicon, true);
    assert.equal(found.results.length, 1);
    assert.equal(found.results[0]!.title, 'AI创业秘聊局08期');
    assert.equal(found.results[0]!.favicon, 'https://events.example/favicon.ico');
    assert.equal(found.results[0]!.score, 0.988);
    assert.equal(found.images?.length, 1);
    assert.equal(found.images?.[0]!.url, 'https://cdn.example/poster.jpg');

    const extracted = await search.extract(['https://events.example/personal-agent', 'file:///etc/passwd']);
    assert.equal(extracted.results.length, 1);
    assert.match(extracted.results[0]!.content, /深圳南山区/);

    // Disable without losing saved key, then re-enable with blank apiKey.
    const disabled = await search.save({ enabled: false });
    assert.deepEqual(disabled, { provider: 'tavily', enabled: false, configured: true, connected: false });
    await assert.rejects(search.search({ query: 'test' }), /未启用/);

    const reenabled = await search.save({ enabled: true, apiKey: '' });
    assert.deepEqual(reenabled, { provider: 'tavily', enabled: true, configured: true, connected: true });

    // Clear removes key from disk.
    const cleared = await search.clearKey();
    assert.deepEqual(cleared, { provider: 'tavily', enabled: false, configured: false, connected: false });
    assert.ok(!(await readFile(join(root, 'web-search.json'), 'utf8')).includes('tvly-test-secret-key'));
  } finally {
    await search.close();
    await rm(root, { recursive: true, force: true });
  }
});

test('WebSearchConnection preserves existing config on probe failure and redacts upstream errors', async () => {
  const root = await tempDir();
  let fail = false;
  const search = new WebSearchConnection(root, async () => {
    if (fail) return new Response('invalid tvly-new-secret-key echoed', { status: 401 });
    return Response.json({ results: [] });
  });
  try {
    await search.save({ enabled: true, apiKey: 'tvly-original-key' });
    const before = await readFile(join(root, 'web-search.json'), 'utf8');
    fail = true;
    await assert.rejects(
      search.save({ enabled: true, apiKey: 'tvly-new-secret-key' }),
      error => /无效/.test(String(error)) && !String(error).includes('tvly-new-secret-key'),
    );
    assert.equal(await readFile(join(root, 'web-search.json'), 'utf8'), before);
    assert.equal((await search.status()).connected, true);
  } finally {
    await search.close();
    await rm(root, { recursive: true, force: true });
  }
});

test('API enforces owner-only writes and FridayAssistant runs web_search and web_extract tools', async () => {
  const root = await tempDir();
  const faux = fauxProvider({ tokensPerSecond: 100000 });
  const models = createModels();
  models.setProvider(faux.provider);

  const mockFetch: typeof fetch = async (input) => {
    const url = String(input);
    if (url.endsWith('/search')) {
      return Response.json({
        answer: '找到 12 月 4 日深圳南山活动。',
        results: [{ title: 'AI创业秘聊局08期', url: 'https://www.events.example/08', content: '深圳南山 Personal Agent 活动', favicon: 'https://www.events.example/icon.png' }],
      });
    }
    return Response.json({
      results: [{ url: 'https://www.events.example/08', raw_content: '活动地点：深圳南山区，主题：Personal Agent 产品边界' }],
      failed_results: [],
    });
  };

  faux.setResponses([
    ctx => {
      const prompt = JSON.stringify(ctx);
      assert.ok(prompt.includes('【实时联网搜索：已开启】'));
      assert.ok(!prompt.includes('【实时联网搜索：未开启】'));
      return fauxAssistantMessage(fauxToolCall('web_search', { query: '深圳 Personal Agent 活动', includeImages: false }), { stopReason: 'toolUse' });
    },
    ctx => {
      assert.ok(JSON.stringify(ctx).includes('https://www.events.example/08'));
      return fauxAssistantMessage(fauxToolCall('web_extract', { urls: ['https://www.events.example/08'] }), { stopReason: 'toolUse' });
    },
    ctx => {
      assert.ok(JSON.stringify(ctx).includes('Personal Agent 产品边界'));
      return fauxAssistantMessage('深圳近期有「AI创业秘聊局08期」，地点在南山区。');
    },
  ]);

  const engine = await new Engine(
    root,
    noExecutor,
    { models, model: { provider: faux.getModel().provider, modelId: faux.getModel().id } },
    { webSearchFetch: mockFetch },
  ).open();
  const auth = new Auth(root);

  try {
    const app = createAPI(engine, auth, () => []);
    const pairing = auth.createPairing();
    const guest = auth.pair(pairing.code, 'iPhone', '127.0.0.1');

    // Paired device can read status, cannot modify or clear key.
    const guestGet = await app.request('/api/web-search', { headers: { Authorization: `Bearer ${guest.token}` } });
    assert.equal(guestGet.status, 200);
    assert.deepEqual(await guestGet.json(), { provider: 'tavily', enabled: false, configured: false, connected: false });

    const guestPut = await app.request('/api/web-search', {
      method: 'PUT',
      headers: { Authorization: `Bearer ${guest.token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ enabled: true, apiKey: 'tvly-guest' }),
    });
    assert.equal(guestPut.status, 403);

    const guestDel = await app.request('/api/web-search/key', {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${guest.token}` },
    });
    assert.equal(guestDel.status, 403);

    // Owner configures Tavily web search.
    const ownerPut = await app.request('/api/web-search', {
      method: 'PUT',
      headers: { Authorization: `Bearer ${auth.token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ enabled: true, apiKey: 'tvly-owner-secret' }),
    });
    assert.equal(ownerPut.status, 200);
    const putBody = await ownerPut.json();
    assert.deepEqual(putBody, { provider: 'tavily', enabled: true, configured: true, connected: true });
    assert.ok(!JSON.stringify(putBody).includes('tvly-owner-secret'));

    // FridayAssistant executes web_search and web_extract.
    const createRes = await app.request('/api/tasks', {
      method: 'POST',
      headers: { Authorization: `Bearer ${auth.token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ prompt: '帮我看看深圳最近举办的 Personal Agent 活动', mode: 'assistant', projectId: null, requestId: 'web-search-req' }),
    });
    assert.equal(createRes.status, 201);

    const state = await until(engine, s => s.tasks[0]?.status === 'completed');
    assert.match(state.tasks[0]!.result, /AI创业秘聊局08期/);
    const finalMessage = state.tasks[0]!.messages?.findLast(m => m.role === 'assistant' && m.text);
    assert.deepEqual(finalMessage?.sources, [{
      title: 'AI创业秘聊局08期',
      url: 'https://www.events.example/08',
      host: 'events.example',
      favicon: 'https://www.events.example/icon.png',
    }]);
  } finally {
    await engine.close();
    auth.close();
    await rm(root, { recursive: true, force: true });
  }
});

test('assistantTranscript preserves web_search sources across pi.compaction entries and hides compaction summary', () => {
  const projected = assistantTranscript([
    { id: 1, kind: 'pi.user', model: [{ role: 'user', content: '评价一下 Gemini neon', timestamp: 1000 }] } as any,
    {
      id: 2,
      kind: 'pi.assistant',
      model: [{ role: 'assistant', content: [{ type: 'toolCall', id: 'c1', name: 'web_search', arguments: { query: 'Gemini neon' } }], timestamp: 1001 }],
    } as any,
    {
      id: 3,
      kind: 'pi.tool-result',
      model: [{
        role: 'toolResult',
        toolCallId: 'c1',
        toolName: 'web_search',
        isError: false,
        content: [{ type: 'text', text: JSON.stringify({ query: 'Gemini neon', results: [{ title: 'Gemini 4 Neon', url: 'https://example.com/neon', favicon: 'https://example.com/favicon.ico', content: '...' }] }) }],
        timestamp: 1002,
      }],
    } as any,
    {
      id: 4,
      kind: 'pi.compaction',
      model: [{ role: 'user', content: [{ type: 'text', text: 'The conversation history before this point was compacted...' }], timestamp: 1003 }],
    } as any,
    {
      id: 5,
      kind: 'pi.assistant',
      model: [{ role: 'assistant', content: [{ type: 'text', text: 'Gemini 4 Neon 表现很强。' }], timestamp: 1004 }],
    } as any,
  ]);
  assert.equal(projected.messages.some(m => m.text.includes('compacted')), false);
  const answer = projected.messages.findLast(m => m.role === 'assistant' && m.text);
  assert.deepEqual(answer?.sources, [{
    title: 'Gemini 4 Neon',
    url: 'https://example.com/neon',
    host: 'example.com',
    favicon: 'https://example.com/favicon.ico',
  }]);
});

test('WebSearchConnection normalizes includeDomains and excludeDomains and FridayAssistant forwards them', async () => {
  const root = await tempDir();
  const payloads: Record<string, any>[] = [];
  const mockFetch: typeof fetch = async (input, init) => {
    const url = String(input);
    const body = JSON.parse(String(init?.body ?? '{}'));
    if (url.endsWith('/search')) {
      payloads.push(body);
      return Response.json({
        results: [{
          title: 'Introducing Gemini 4 Neon',
          url: 'https://blog.google/technology/ai/gemini-4-neon',
          content: 'Official Gemini 4 Neon announcement.',
          favicon: 'https://blog.google/favicon.ico',
        }],
      });
    }
    return new Response('not found', { status: 404 });
  };

  const faux = fauxProvider({ tokensPerSecond: 100000 });
  const models = createModels();
  models.setProvider(faux.provider);

  faux.setResponses([
    ctx => {
      const system = ctx.messages.find(m => m.role === 'system') as { sections?: { identity?: string } } | undefined;
      const identity = system?.sections?.identity ?? JSON.stringify(ctx);
      assert.match(identity, /一手源优先检索策略/);
      assert.match(identity, /includeDomains/);
      assert.match(identity, /excludeDomains/);
      return fauxAssistantMessage(
        fauxToolCall('web_search', {
          query: 'Gemini 4 Neon benchmark pricing',
          searchDepth: 'advanced',
          includeDomains: ['https://WWW.blog.google/technology/ai', 'artificialanalysis.ai', 'blog.google', 'not-a-domain', 'user:pass@evil.example'],
          excludeDomains: ['sohu.com', 'https://www.163.com/news', 'blog.google', 'localhost'],
        }),
        { stopReason: 'toolUse' },
      );
    },
    () => fauxAssistantMessage('Gemini 4 Neon 已发布。'),
  ]);

  const engine = await new Engine(
    root,
    noExecutor,
    { models, model: { provider: faux.getModel().provider, modelId: faux.getModel().id } },
    { webSearchFetch: mockFetch },
  ).open();

  try {
    await engine.webSearch.save({ enabled: true, apiKey: 'tvly-domain-test-key' });

    // Invalid-only domain arrays omit empty filter fields from Tavily payload.
    await engine.webSearch.search({ query: 'plain query', includeDomains: ['invalid', ''], excludeDomains: ['bad host'] });
    const plainPayload = payloads.at(-1)!;
    assert.equal('include_domains' in plainPayload, false);
    assert.equal('exclude_domains' in plainPayload, false);

    // End-to-end tool call through FridayAssistant forwards normalized domains and search_depth.
    await engine.createTask({ prompt: '评价一下 Gemini neon', mode: 'assistant', projectId: null, requestId: 'primary-source-req' });
    const state = await until(engine, s => s.tasks[0]?.status === 'completed');
    assert.match(state.tasks[0]!.result, /Gemini 4 Neon/);

    const toolPayload = payloads.at(-1)!;
    assert.equal(toolPayload.search_depth, 'advanced');
    assert.deepEqual(toolPayload.include_domains, ['blog.google', 'artificialanalysis.ai']);
    assert.deepEqual(toolPayload.exclude_domains, ['sohu.com', '163.com']);
  } finally {
    await engine.close();
    await rm(root, { recursive: true, force: true });
  }
});
