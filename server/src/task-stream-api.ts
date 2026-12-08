import { createHash } from 'node:crypto';
import type { Hono } from 'hono';
import { streamSSE } from 'hono/streaming';
import { stringifySSEJson } from './sse-json.js';
import type { Engine } from './engine.js';
import type { Auth } from './auth.js';
import { TaskGitContexts, gitRefreshInterval } from './git-context.js';
import { compactTaskEvent } from './task-output.js';
import { contentVersion, overviewChange, taskOverview } from './task-stream.js';
import type { AgentInfo, Workspace } from './types.js';
import { ProjectRepositoryIdentities } from './project-repository-identities.js';

const overviewEtag = (payload: Record<string, unknown>) => {
  const { taskStreamSerial: _, ...stable } = payload;
  return 'W/"' + createHash('sha256').update(JSON.stringify(stable)).digest('base64url').slice(0, 24) + '"';
};
const sameEtag = (candidate: string | undefined, expected: string) => {
  if (!candidate) return false;
  const normalize = (value: string) => value.trim().replace(/^W\//, '');
  const target = normalize(expected);
  return candidate.split(',').some(part => normalize(part) === target);
};

export function installTaskStreamAPI(app: Hono<{ Variables: { device: string } }>, engine: Engine, auth: Auth, agents: () => AgentInfo[], projectIdentities = new ProjectRepositoryIdentities()) {
  const git = new Map<string, TaskGitContexts>();
  const overviewGit = new TaskGitContexts(); let serial = 0;
  const overviewWatchers = new Set<() => void>();
  const notifyOverviewMetadata = () => { for (const notify of overviewWatchers) notify(); };
  const overview = async (options: { compactConversations?: boolean } = {}) => {
    const order = ++serial;
    const raw = await engine.snapshot();
    const withGit = await overviewGit.snapshot(raw, { blocking: false, onUpdate: notifyOverviewMetadata });
    const state = await projectIdentities.snapshot(withGit, { blocking: false, onUpdate: notifyOverviewMetadata });
    for (const id of git.keys()) if (!state.tasks.some(task => task.id === id)) git.delete(id);
    return { ...taskOverview(state, engine.streamSession, options), taskStreamSerial: order, agents: agents(), devices: auth.devices(), serviceId: auth.serviceId, notesVersion: 1 };
  };
  app.get('/api/overview', async c => {
    const compactConversations = c.req.query('compactConversations') === '1';
    const payload = { ...await overview({ compactConversations }), deviceId: c.get('device') };
    const etag = overviewEtag(payload);
    c.header('ETag', etag);
    if (sameEtag(c.req.header('If-None-Match'), etag)) return c.body(null, 304);
    return c.json(payload);
  });
  app.get('/api/overview/events', c => {
    const compactConversations = c.req.query('compactConversations') === '1';
    const requestedSession = c.req.query('session');
    const requestedEtag = c.req.query('etag');
    const deviceId = c.get('device');
    const token = c.req.header('Authorization')?.replace(/^Bearer /, '');
    return streamSSE(c, async stream => {
      let ended = false; let dirty = true; let nextGit = 0; let lastPing = Date.now(); let wake: (() => void) | undefined;
      let previous: Workspace | undefined;
      let initialChecked = false;
      const changed = () => { dirty = true; wake?.(); };
      const close = () => { ended = true; wake?.(); stream.abort(); };
      engine.on('change', changed); engine.once('closing', close); overviewWatchers.add(changed); stream.onAbort(() => { ended = true; wake?.(); });
      const heartbeat = setInterval(() => { if (!auth.identify(token)) close(); else wake?.(); }, 1000);
      try {
        while (!ended && auth.identify(token)) {
          if (dirty || Date.now() >= nextGit) {
            dirty = false; const state = { ...await overview({ compactConversations }), deviceId }; nextGit = Date.now() + gitRefreshInterval;
            if (ended || !auth.identify(token)) break;
            if (!initialChecked) {
              initialChecked = true;
              if (requestedSession === engine.streamSession && sameEtag(requestedEtag, overviewEtag(state))) {
                previous = state;
                await stream.writeSSE({ event: 'heartbeat', data: '{}' });
                lastPing = Date.now();
                await stream.sleep(150);
                continue;
              }
            }
            const change = previous ? overviewChange(previous, state) : { snapshot: true as const };
            if (change.snapshot) await stream.writeSSE({ event: 'snapshot', id: String(state.revision), data: stringifySSEJson(state) });
            else if (change.patch) await stream.writeSSE({ event: 'taskSummaries', id: String(state.revision), data: stringifySSEJson({ ...change.patch, serial: state.taskStreamSerial }) });
            previous = state;
            await stream.sleep(150);
          } else {
            if (Date.now() - lastPing >= 10_000) { await stream.writeSSE({ event: 'heartbeat', data: '{}' }); lastPing = Date.now(); }
            await new Promise<void>(resolve => { wake = resolve; }); wake = undefined;
          }
        }
      } finally { clearInterval(heartbeat); overviewWatchers.delete(changed); engine.off('change', changed); engine.off('closing', close); }
    });
  });
  let detailSerial = 0;
  const snapshot = async (id: string, itemHistory: boolean) => {
    const serial = ++detailSerial;
    const state = await engine.snapshot(); const task = state.tasks.find(task => task.id === id);
    if (!task) { git.delete(id); return { taskId: id, sessionId: engine.streamSession, sequence: state.revision, serial, removed: true as const }; }
    if (task.agent === 'friday') {
      const version = contentVersion(task);
      return { taskId: id, sessionId: engine.streamSession, sequence: state.revision, serial, version,
        task: { ...task, contentVersion: version, contentSequence: state.revision } };
    }
    void engine.subagentHistory.ensure(id).catch(() => {});
    // Only this task's Git and archived turn window are read for a detail viewer.
    if (!git.has(id)) git.set(id, new TaskGitContexts());
    const own = (await git.get(id)!.snapshot({ ...state, tasks: [task] })).tasks[0];
    const version = contentVersion(own);
    const projected = await engine.conversationHistory.project(own, state.revision, true, itemHistory);
    return { taskId: id, sessionId: engine.streamSession, sequence: state.revision, serial, version,
      task: { ...projected, events: projected.events.map(compactTaskEvent), contentVersion: version, contentSequence: state.revision } };
  };
  app.get('/api/tasks/:id/snapshot', async c => {
    const value = await snapshot(c.req.param('id'), c.req.query('itemHistory') === '1');
    return 'removed' in value ? c.json({ ...value, error: '本地任务不存在' }, 404) : c.json(value);
  });
  app.post('/api/tasks/:id/native-history/refresh', async c => {
    const state = await engine.snapshot(); const task = state.tasks.find(task => task.id === c.req.param('id'));
    if (!task) return c.json({ error: '本地任务不存在' }, 404);
    if (!engine.subagentHistory.available(state, task.id)) return c.json({ error: '此对话当前无法补读原生子会话历史' }, 400);
    void engine.subagentHistory.ensure(task.id, true).catch(() => {}); return c.json({ ok: true }, 202);
  });
  app.get('/api/tasks/:id/events', async c => {
    const id = c.req.param('id'); const itemHistory = c.req.query('itemHistory') === '1'; const current = await snapshot(id, itemHistory);
    if ('removed' in current) return c.json({ error: '本地任务不存在' }, 404);
    const requestedVersion = c.req.query('version');
    if (requestedVersion !== undefined && !/^[a-f0-9]{64}$/.test(requestedVersion)) throw new Error('任务订阅版本无效');
    const bearer = c.req.header('Authorization')?.replace(/^Bearer /, '');
    return streamSSE(c, async stream => {
      let ended = false; let dirty = true; let nextGit = 0; let lastPing = Date.now(); let wake: (() => void) | undefined;
      let previous = c.req.query('session') === engine.streamSession ? requestedVersion : undefined;
      const changed = () => { dirty = true; wake?.(); };
      const close = () => { ended = true; wake?.(); stream.abort(); };
      engine.on('change', changed); engine.once('closing', close); stream.onAbort(() => { ended = true; wake?.(); });
      const heartbeat = setInterval(() => { if (!auth.identify(bearer)) close(); else wake?.(); }, 1000);
      try {
        while (!ended && auth.identify(bearer)) {
          if (dirty || Date.now() >= nextGit) {
            dirty = false; const frame = await snapshot(id, itemHistory); nextGit = Date.now() + gitRefreshInterval;
            if (ended || !auth.identify(bearer)) break;
            if ('removed' in frame) { await stream.writeSSE({ event: 'taskRemoved', data: stringifySSEJson(frame) }); break; }
            if (frame.version !== previous) { await stream.writeSSE({ event: 'taskSnapshot', id: String(frame.sequence), data: stringifySSEJson(frame) }); previous = frame.version; }
            else await stream.writeSSE({ event: 'heartbeat', data: '{}' });
            await stream.sleep(150);
          } else {
            if (Date.now() - lastPing >= 10_000) { await stream.writeSSE({ event: 'heartbeat', data: '{}' }); lastPing = Date.now(); }
            await new Promise<void>(resolve => { wake = resolve; }); wake = undefined;
          }
        }
      } finally { clearInterval(heartbeat); engine.off('change', changed); engine.off('closing', close); }
    });
  });
}
