import { Hono } from 'hono';
import { bodyLimit } from 'hono/body-limit';
import { streamSSE } from 'hono/streaming';
import { createHash, randomUUID } from 'node:crypto';
import { gzipSync } from 'node:zlib';
import { realpath, stat } from 'node:fs/promises';
import { basename, isAbsolute } from 'node:path';
import type { Engine, TaskMetadataPatch } from './engine.js';
import { Auth } from './auth.js';
import { discoverAgents } from './agents.js';
import { activeStatuses, isApprovalDecision, type Idea, type Workspace } from './types.js';
import { ideaContent, maxImageBytes } from './ideas.js';
import { projectChanges } from './projects.js';
import { ServiceMaintenance } from './maintenance.js';
import { healthInsightSettings, interpretHealth } from './health-insight.js';
import { ApnsSender } from './notifications.js';
import { stringifySSEJson } from './sse-json.js';

function text(value: unknown, name: string, max = 12_000): string {
  if (typeof value !== 'string' || !value.trim() || value.length > max) throw new Error(`${name}不能为空，且长度不能超过 ${max}`);
  return value.trim();
}

function promptText(value: unknown, images: unknown): string {
  if (typeof value === 'string' && value.length <= 120_000 && !value.trim() && Array.isArray(images) && images.length) return '';
  return text(value, '消息内容', 120_000);
}

export function createAPI(engine: Engine, auth: Auth, agents = discoverAgents) {
  const app = new Hono<{ Variables: { device: string } }>();
  const images = engine.images;
  const maintenance = new ServiceMaintenance(() => engine.snapshot());

  const normalLimit = bodyLimit({ maxSize: 256 * 1024 });
  const noteLimit = bodyLimit({ maxSize: 1024 * 1024 });
  const imageLimit = bodyLimit({ maxSize: Math.ceil(maxImageBytes / 3) * 4 + 4096 });
  app.use('*', (c, next) =>
    c.req.path === '/api/idea-images'
      ? imageLimit(c, next)
      : c.req.path.startsWith('/api/ideas') || c.req.path.startsWith('/api/tasks') || c.req.path.startsWith('/api/session')
        ? noteLimit(c, next)
        : normalLimit(c, next),
  );

  app.use('*', async (c, next) => {
    c.header('Cache-Control', 'no-store');
    c.header('X-Content-Type-Options', 'nosniff');
    const origin = c.req.header('Origin');
    if (origin && origin !== new URL(c.req.url).origin) return c.json({ error: '不允许跨站访问' }, 403);
    if (['POST', 'PUT', 'PATCH'].includes(c.req.method) && !c.req.header('Content-Type')?.startsWith('application/json')) {
      return c.json({ error: '请求需要使用 JSON' }, 415);
    }
    await next();
  });

  app.onError((error, c) => c.json({ error: error.message || '请求失败' }, 400));

  app.use('*', async (c, next) => {
    if (['GET', 'HEAD', 'OPTIONS'].includes(c.req.method) || c.req.path === '/api/service/update') return next();
    let leave: () => void;
    try { leave = maintenance.enterWrite(); }
    catch (error) { return c.json({ error: (error as Error).message }, 503); }
    try { await next(); } finally { leave(); }
  });

  app.get('/health', c => c.json({ name: 'Friday', version: process.env.FRIDAY_APP_VERSION ?? '0.1.0', build: process.env.FRIDAY_SERVICE_BUILD ?? null, status: 'ok' }));

  app.post('/pair', async c => {
    const body = await c.req.json();
    const address = (c.env as any)?.incoming?.socket?.remoteAddress ?? 'local';
    return c.json(auth.pair(text(body.code, '配对码', 6), text(body.name, '设备名称', 80), address));
  });

  app.use('/api/*', async (c, next) => {
    const device = auth.identify(c.req.header('Authorization')?.replace(/^Bearer /, ''));
    if (!device) return c.json({ error: '请先连接或配对设备' }, 401);
    c.set('device', device);
    await next();
  });

  const cleanWorkspace = (state: Workspace) => ({
    revision: state.revision,
    ...(state.personalWorkspace ? { personalWorkspace: state.personalWorkspace } : {}),
    ideas: state.ideas,
    projects: state.projects,
    memories: state.memories,
    tasks: state.tasks,
  });

  app.get('/api/state', async c => {
    const state = cleanWorkspace(await engine.snapshot());
    const device = c.get('device');
    const agentList = agents();
    const deviceList = auth.devices();
    const tagHash = createHash('sha1')
      .update(JSON.stringify([auth.serviceId, state.revision, device, deviceList, agentList]))
      .digest('hex')
      .slice(0, 16);
    const etag = `"friday-${tagHash}"`;
    c.header('ETag', etag);
    c.header('Vary', 'Accept-Encoding');
    if (c.req.header('If-None-Match') === etag) {
      return c.body(null, 304);
    }
    const payload = JSON.stringify({ ...state, agents: agentList, devices: deviceList, deviceId: device, serviceId: auth.serviceId, notesVersion: 1 });
    const acceptsGzip = (c.req.header('Accept-Encoding') ?? '').includes('gzip');
    if (acceptsGzip && payload.length >= 1024) {
      c.header('Content-Encoding', 'gzip');
      c.header('Content-Type', 'application/json; charset=utf-8');
      return c.body(new Uint8Array(gzipSync(Buffer.from(payload))), 200);
    }
    c.header('Content-Type', 'application/json; charset=utf-8');
    return c.body(payload, 200);
  });

  app.get('/api/events', c => {
    const incremental = c.req.query('incremental') === '1';
    const sinceParam = c.req.query('since');
    const sinceRevision = sinceParam !== undefined && /^\d+$/.test(sinceParam) ? Number(sinceParam) : null;

    return streamSSE(c, async stream => {
      let dirty = true;
      let ended = false;
      let lastHeartbeat = Date.now();
      let initialized = false;
      let lastRevision = -1;
      let lastTasks = new Map<string, string>();
      let lastIdeas = '';
      let lastProjects = '';
      let lastMemories = '';

      const recordBaseline = (state: ReturnType<typeof cleanWorkspace>) => {
        lastRevision = state.revision;
        lastTasks = new Map(state.tasks.map(t => [t.id, JSON.stringify(t)]));
        lastIdeas = JSON.stringify(state.ideas);
        lastProjects = JSON.stringify(state.projects);
        lastMemories = JSON.stringify(state.memories);
        initialized = true;
      };

      const changed = () => { dirty = true; };
      engine.on('change', changed);
      stream.onAbort(() => { ended = true; engine.off('change', changed); });
      try {
        while (!ended) {
          if (!auth.identify(c.req.header('Authorization')?.replace(/^Bearer /, ''))) break;
          if (dirty) {
            dirty = false;
            const state = cleanWorkspace(await engine.snapshot());
            if (!incremental) {
              await stream.writeSSE({ event: 'snapshot', id: String(state.revision), data: stringifySSEJson({ ...state, serviceId: auth.serviceId }) });
              lastHeartbeat = Date.now();
            } else if (!initialized) {
              recordBaseline(state);
              if (sinceRevision === null || sinceRevision !== state.revision) {
                await stream.writeSSE({ event: 'snapshot', id: String(state.revision), data: stringifySSEJson({ ...state, serviceId: auth.serviceId }) });
                lastHeartbeat = Date.now();
              }
            } else if (state.revision !== lastRevision) {
              const currentIds = new Set(state.tasks.map(t => t.id));
              const upsertTasks = state.tasks.filter(t => lastTasks.get(t.id) !== JSON.stringify(t));
              const removedTaskIds = [...lastTasks.keys()].filter(id => !currentIds.has(id));
              const ideasJson = JSON.stringify(state.ideas);
              const projectsJson = JSON.stringify(state.projects);
              const memoriesJson = JSON.stringify(state.memories);
              const patch: Record<string, unknown> = { revision: state.revision, serviceId: auth.serviceId };
              if (upsertTasks.length) patch.upsertTasks = upsertTasks;
              if (removedTaskIds.length) patch.removedTaskIds = removedTaskIds;
              if (ideasJson !== lastIdeas) patch.ideas = state.ideas;
              if (projectsJson !== lastProjects) patch.projects = state.projects;
              if (memoriesJson !== lastMemories) patch.memories = state.memories;
              recordBaseline(state);
              await stream.writeSSE({ event: 'patch', id: String(state.revision), data: stringifySSEJson(patch) });
              lastHeartbeat = Date.now();
            }
          } else if (Date.now() - lastHeartbeat >= 15_000) {
            await stream.writeSSE({ event: 'heartbeat', data: '{}' });
            lastHeartbeat = Date.now();
          }
          await stream.sleep(200);
        }
      } finally {
        engine.off('change', changed);
      }
    });
  });

  app.post('/api/service/update', async c => {
    if (c.get('device') !== 'owner') return c.json({ error: '只有主机可以安装更新' }, 403);
    try { await maintenance.prepare(); return c.json({ ready: true }); }
    catch (error) { return c.json({ error: (error as Error).message }, 409); }
  });
  app.delete('/api/service/update', c => {
    if (c.get('device') !== 'owner') return c.json({ error: '只有主机可以取消更新' }, 403);
    maintenance.cancel();
    return c.json({ ok: true });
  });

  // Personal workspace
  app.get('/api/personal-workspace', async c => c.json(await engine.personalWorkspace.settings()));
  app.put('/api/personal-workspace', async c => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机上设置 Friday Workspace' }, 403);
    return c.json(await engine.personalWorkspace.save(await c.req.json()));
  });

  // Friday API model
  app.get('/api/model', async c => c.json(await engine.modelConnection.status(c.get('device') === 'owner')));
  app.use('/api/model/*', async (c, next) => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机的 Providers 中配置 Friday' }, 403);
    if ((await engine.snapshot()).tasks.some(t => t.agent === 'friday' && activeStatuses.includes(t.status))) {
      return c.json({ error: '请先停止 Friday 正在处理的会话再修改模型连接' }, 409);
    }
    await next();
  });
  app.put('/api/model/key', async c => c.json(await engine.modelConnection.saveKey(text((await c.req.json()).apiKey, 'API Key', 512))));
  app.delete('/api/model/key', async c => { await engine.modelConnection.clearKey(); return c.json({ ok: true }); });
  app.post('/api/model/models', async c => c.json(await engine.modelConnection.discover(await c.req.json())));
  app.put('/api/model/settings', async c => c.json(await engine.modelConnection.save(await c.req.json())));

  // Friday web search (Tavily)
  app.get('/api/web-search', async c => c.json(await engine.webSearch.status()));
  app.put('/api/web-search', async c => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机的 Providers 中配置网页搜索' }, 403);
    return c.json(await engine.webSearch.save(await c.req.json()));
  });
  app.delete('/api/web-search/key', async c => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机的 Providers 中移除网页搜索密钥' }, 403);
    return c.json(await engine.webSearch.clearKey());
  });

  // Pi local agent
  app.get('/api/agents/pi', async c => c.json(await engine.piConnection.status(c.get('device') === 'owner')));
  app.put('/api/agents/pi/settings', async c => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机的 Providers 中配置 Pi' }, 403);
    if ((await engine.snapshot()).tasks.some(t => t.agent === 'pi' && activeStatuses.includes(t.status))) {
      return c.json({ error: '请先停止正在执行的 Pi 任务再修改配置' }, 409);
    }
    return c.json(await engine.piConnection.save(await c.req.json()));
  });
  app.post('/api/agents/pi/check', async c => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机的 Providers 中检查 Pi' }, 403);
    return c.json(await engine.piConnection.status(true, true));
  });

  // Devices & pairing
  app.post('/api/pairing', c => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机上生成配对码' }, 403);
    return c.json(auth.createPairing());
  });
  app.delete('/api/devices/:id', async c => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机上管理设备' }, 403);
    auth.revoke(c.req.param('id'));
    await engine.proactive.revokeDevice(c.req.param('id'));
    return c.json({ ok: true });
  });

  // Health & proactive notifications
  app.get('/api/health', async c => c.json(await engine.proactive.status(c.get('device'))));
  app.get('/api/health/insight', async c => c.json(await healthInsightSettings(engine, c.get('device'))));
  app.post('/api/health/insight', async c => c.json(await interpretHealth(engine, c.get('device'), await c.req.json(), c.req.raw.signal)));
  app.put('/api/health/connection', async c => { await engine.proactive.connection(c.get('device'), (await c.req.json()).enabled); return c.json({ ok: true }); });
  app.post('/api/health/snapshot', async c => c.json(await engine.proactive.ingest(c.get('device'), await c.req.json())));
  app.put('/api/health/settings', async c => { await engine.proactive.saveSettings(c.get('device'), await c.req.json()); return c.json(await engine.proactive.status(c.get('device'))); });
  app.post('/api/health/share', async c => c.json(await engine.proactive.shareNow(c.get('device'), text((await c.req.json()).requestId, '请求 ID', 80))));
  app.put('/api/notifications/device', async c => { await engine.proactive.registerPush(c.get('device'), await c.req.json()); return c.json({ ok: true }); });
  app.get('/api/notifications/provider', c => c.json(engine.proactive.push instanceof ApnsSender
    ? engine.proactive.push.status(c.get('device') === 'owner') : { configured: engine.proactive.push.configured }));
  app.put('/api/notifications/provider', async c => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机上配置 APNs' }, 403);
    if (!(engine.proactive.push instanceof ApnsSender)) throw new Error('当前推送服务不支持配置');
    return c.json(await engine.proactive.push.save(await c.req.json()));
  });
  app.delete('/api/notifications/provider', async c => {
    if (c.get('device') !== 'owner') return c.json({ error: '请在主机上移除 APNs 配置' }, 403);
    if (!(engine.proactive.push instanceof ApnsSender)) throw new Error('当前推送服务不支持配置');
    return c.json(await engine.proactive.push.clear());
  });

  // Ideas / Notes
  app.post('/api/ideas', async c => {
    const body = await c.req.json();
    const id = text(body.id ?? randomUUID(), 'ID', 80);
    const existing = (await engine.snapshot()).ideas.find(i => i.id === id);
    if (existing) return c.json(existing);
    const content = ideaContent(body);
    const attached = await images.validate(body.images);
    const createdAt = typeof body.createdAt === 'string' && Number.isFinite(Date.parse(body.createdAt)) ? new Date(body.createdAt).toISOString() : new Date().toISOString();
    let idea: Idea = { id, ...content, images: attached, createdAt, updatedAt: createdAt, taskId: null };
    await engine.mutate(s => {
      const previous = s.ideas.find(i => i.id === id);
      if (previous) idea = JSON.parse(JSON.stringify(previous));
      else s.ideas.unshift(idea);
    });
    return c.json(idea, 201);
  });
  app.put('/api/ideas/:id', async c => {
    const body = await c.req.json();
    const content = ideaContent(body);
    const attached = await images.validate(body.images);
    const editId = text(body.editId, '修改 ID', 80);
    let idea: Idea | undefined;
    let conflict = false;
    await engine.mutate(s => {
      const stored = s.ideas.find(i => i.id === c.req.param('id'));
      if (!stored) return;
      if (stored.lastEditId !== editId) {
        if (body.expectedUpdatedAt !== (stored.updatedAt ?? stored.createdAt)) conflict = true;
        else {
          const updatedAt = new Date(Math.max(Date.now(), (Date.parse(stored.updatedAt ?? stored.createdAt) || 0) + 1)).toISOString();
          Object.assign(stored, content, { images: attached, updatedAt, lastEditId: editId });
        }
      }
      idea = JSON.parse(JSON.stringify(stored));
    });
    if (!idea) return c.json({ error: '这篇笔记已被删除，请另存为新笔记' }, 404);
    if (conflict) return c.json({ error: '这篇笔记已在另一台设备修改。你的草稿已保留，请重新打开后核对。' }, 409);
    return c.json(idea);
  });
  app.post('/api/idea-images', async c => c.json(await images.save(await c.req.json()), 201));
  app.get('/api/idea-images/:id', async c => {
    const image = await images.read(c.req.param('id'));
    c.header('Content-Type', image.mediaType);
    return c.body(image.data);
  });
  app.delete('/api/ideas/:id', async c => { await engine.mutate(s => { s.ideas = s.ideas.filter(i => i.id !== c.req.param('id')); }); return c.json({ ok: true }); });

  // Workspaces (minimal: register/edit/delete path + context)
  app.post('/api/projects', async c => {
    const body = await c.req.json();
    const changes = projectChanges(body);
    const path = text(body.path, '项目目录', 4096);
    if (!isAbsolute(path) || !(await stat(path)).isDirectory()) throw new Error('请选择主机上存在的绝对目录');
    const createdAt = new Date().toISOString();
    const project = { id: randomUUID(), path: await realpath(path), context: '', ...changes, createdAt, updatedAt: createdAt };
    await engine.mutate(s => {
      if (s.projects.some(p => p.path === project.path)) throw new Error('这个目录已经添加');
      s.projects.push(project);
    });
    return c.json(project, 201);
  });
  app.put('/api/projects/:id', async c => {
    const changes = projectChanges(await c.req.json());
    await engine.mutate(s => {
      const p = s.projects.find(item => item.id === c.req.param('id'));
      if (!p) throw new Error('Workspace 不存在');
      Object.assign(p, changes, { updatedAt: new Date().toISOString() });
    });
    return c.json({ ok: true });
  });
  app.delete('/api/projects/:id', async c => {
    const id = c.req.param('id');
    await engine.mutate(s => { s.projects = s.projects.filter(p => p.id !== id); });
    return c.json({ ok: true });
  });

  // Memories
  app.post('/api/memories', async c => {
    const body = await c.req.json();
    const memory = { id: typeof body.id === 'string' ? body.id : randomUUID(), text: text(body.text, '记忆', 4000), updatedAt: new Date().toISOString() };
    await engine.mutate(s => {
      const index = s.memories.findIndex(m => m.id === memory.id);
      if (index >= 0) s.memories[index] = memory;
      else if (s.memories.length < 100) s.memories.push(memory);
      else throw new Error('最多支持 100 条显式记忆');
    });
    return c.json(memory);
  });
  app.delete('/api/memories/:id', async c => { await engine.mutate(s => { s.memories = s.memories.filter(m => m.id !== c.req.param('id')); }); return c.json({ ok: true }); });

  // Single main session endpoints
  app.post('/api/session/message', async c => {
    const body = await c.req.json();
    const attached = await images.validate(body.images);
    const prompt = promptText(body.text ?? body.prompt, attached);
    const requestId = text(body.requestId, '请求 ID', 100);
    const projectId = body.projectId ? text(body.projectId, '项目 ID', 80) : null;
    const ideaId = typeof body.ideaId === 'string' ? body.ideaId : undefined;
    const id = await engine.createTask({ prompt, images: attached, projectId, mode: 'auto', agent: 'friday', requestId, ideaId });
    return c.json({ id });
  });

  app.post('/api/session/new-topic', async c => {
    const body = await c.req.json().catch(() => ({}));
    const label = typeof body.label === 'string' && body.label.trim() ? body.label.trim().slice(0, 60) : '新话题';
    return c.json(await engine.startNewTopic(label));
  });

  app.put('/api/session/workspace', async c => {
    const body = await c.req.json();
    const projectId = body.projectId === null || body.projectId === undefined || body.projectId === ''
      ? null
      : text(body.projectId, '项目 ID', 80);
    await engine.setMainWorkspace(projectId);
    return c.json({ ok: true });
  });

  // Conversations & Pi delegations
  app.post('/api/tasks', async c => {
    const body = await c.req.json();
    const agent = body.agent ?? 'friday';
    if (!['friday', 'pi'].includes(agent)) throw new Error('仅支持 Friday 对话或 Pi 执行');
    const mode = body.mode ?? 'auto';
    if (!['auto', 'assistant', 'research', 'code'].includes(mode)) throw new Error('模式无效');
    const attached = await images.validate(body.images);
    const id = await engine.createTask({
      prompt: promptText(body.prompt, attached),
      images: attached,
      projectId: body.projectId ? text(body.projectId, '项目 ID', 80) : null,
      mode,
      agent,
      requestId: text(body.requestId, '请求 ID', 100),
      ideaId: typeof body.ideaId === 'string' ? body.ideaId : undefined,
    });
    return c.json({ id }, 201);
  });

  app.post('/api/tasks/:id/message', async c => {
    const body = await c.req.json();
    const attached = await images.validate(body.images);
    const prompt = promptText(body.text, attached);
    const requestId = text(body.requestId, '请求 ID', 100);
    const task = (await engine.snapshot()).tasks.find(t => t.id === c.req.param('id'));
    if (!task) throw new Error('对话不存在');
    await engine.createTask({ prompt, images: attached, requestId, projectId: task.projectId, mode: task.mode, agent: task.agent, continueId: task.id });
    return c.json({ id: task.id });
  });

  app.post('/api/tasks/:id/workspace', async c => {
    const body = await c.req.json();
    const requestId = text(body.requestId, '请求 ID', 100);
    const state = await engine.snapshot();
    const id = c.req.param('id');
    if (Object.hasOwn(state.requests, requestId)) {
      if (state.requests[requestId] !== id) throw new Error('请求 ID 已被其他对话使用');
      return c.json({ id });
    }
    if (state.tasks.find(t => t.id === id)?.status !== 'needs_project') throw new Error('当前对话没有等待选择工作目录');
    let projectId: string;
    if (body.projectId) {
      projectId = text(body.projectId, '项目 ID', 80);
    } else {
      const path = text(body.path, '工作目录', 4096);
      if (!isAbsolute(path) || !(await stat(path)).isDirectory()) throw new Error('请选择主机上存在的目录');
      const resolved = await realpath(path);
      let selectedId = '';
      await engine.mutate(s => {
        let project = s.projects.find(p => p.path === resolved);
        if (!project) {
          const createdAt = new Date().toISOString();
          project = { id: randomUUID(), name: basename(resolved) || resolved, path: resolved, context: '', createdAt, updatedAt: createdAt };
          s.projects.push(project);
        }
        selectedId = project.id;
      });
      projectId = selectedId;
    }
    await engine.createTask({ continueId: id, prompt: '就在我选择的这个工作目录里，继续刚才的请求。', projectId, mode: 'auto', requestId });
    return c.json({ id });
  });

  app.post('/api/tasks/:id/approvals/:approvalId', async c => {
    const body = await c.req.json();
    if (!isApprovalDecision(body.decision)) throw new Error('无效的授权决定');
    const answers = body.answers ?? {};
    if (typeof answers !== 'object' || Array.isArray(answers) || !Object.values(answers).every(a => Array.isArray(a) && a.every(v => typeof v === 'string' && v.length < 12_000))) {
      throw new Error('回答格式无效');
    }
    await engine.answer(c.req.param('id'), c.req.param('approvalId'), body.decision, answers);
    return c.json({ ok: true });
  });

  app.post('/api/tasks/:id/cancel', async c => {
    await engine.cancel(c.req.param('id'));
    return c.json({ ok: true });
  });

  app.patch('/api/tasks/:id', async c => {
    const body = await c.req.json();
    const patch: TaskMetadataPatch = {};
    if (typeof body.title === 'string' && body.title.trim()) patch.title = body.title.trim().slice(0, 120);
    if (typeof body.pinned === 'boolean') patch.pinned = body.pinned;
    if (typeof body.archived === 'boolean') patch.archived = body.archived;
    if (typeof body.read === 'boolean') patch.read = body.read;
    await engine.updateTaskMetadata(c.req.param('id'), patch);
    return c.json({ ok: true });
  });

  app.delete('/api/tasks/:id', async c => {
    await engine.deleteTask(c.req.param('id'));
    return c.json({ ok: true });
  });

  app.get('/api/tasks/:id/artifact', async c => {
    c.header('Content-Type', 'text/markdown; charset=utf-8');
    return c.body(await engine.artifact(c.req.param('id')));
  });

  return app;
}
