import type { Message } from '@earendil-works/pi-ai';
import type { EntryRecord, LiveState } from '@earendil-works/pi-durable';
import type { AssistantActivity, AssistantTool, ChatMessage, ChatSource, WorkItem } from './types.js';

export function finishAssistantTranscript(task: WorkItem) {
  delete task.assistantActivity;
  for (const message of task.messages ?? []) {
    delete message.streaming;
    for (const tool of message.tools ?? []) {
      if (['preparing', 'pending', 'running'].includes(tool.status)) tool.status = 'interrupted';
    }
  }
}

export function assistantMessageText(message: Message): string {
  if (typeof message.content === 'string') return message.content;
  return message.content.filter(part => part.type === 'text').map(part => part.text).join('\n');
}

function normalizeHttpUrl(raw: unknown): URL | null {
  if (typeof raw !== 'string' || !raw.trim()) return null;
  try {
    const parsed = new URL(raw.trim());
    if (!['http:', 'https:'].includes(parsed.protocol) || !parsed.hostname || parsed.username || parsed.password) return null;
    return parsed;
  } catch {
    return null;
  }
}

function extractWebSearchSources(output: string): ChatSource[] {
  let parsed: any;
  try { parsed = JSON.parse(output); } catch { return []; }
  if (!parsed || !Array.isArray(parsed.results)) return [];
  const sources: ChatSource[] = [];
  for (const item of parsed.results) {
    const url = normalizeHttpUrl(item?.url);
    if (!url) continue;
    const host = url.hostname.replace(/^www\./i, '');
    const title = typeof item?.title === 'string' && item.title.trim() ? item.title.trim().slice(0, 140) : host;
    const faviconUrl = normalizeHttpUrl(item?.favicon);
    sources.push({
      title,
      url: url.toString(),
      host,
      favicon: faviconUrl ? faviconUrl.toString() : `${url.origin}/favicon.ico`,
    });
  }
  return sources;
}

function mergeSources(existing: ChatSource[], incoming: ChatSource[]): ChatSource[] {
  const seenUrls = new Set(existing.map(item => item.url));
  const merged = [...existing];
  for (const item of incoming) {
    if (seenUrls.has(item.url)) continue;
    seenUrls.add(item.url);
    merged.push(item);
    if (merged.length >= 8) break;
  }
  return merged;
}

/** Project only provider-visible text, thinking and tool results, never signatures
 * or private provider metadata. Generation IDs survive the partial/final handoff. */
export function assistantTranscript(entries: readonly EntryRecord[], live?: LiveState) {
  const messages: ChatMessage[] = [];
  const calls = new Map<string, AssistantTool>();
  let turnSources: ChatSource[] = [];
  const append = (message: Message, id: string, streaming = false) => {
    if (message.role === 'toolResult') {
      const tool = calls.get(message.toolCallId);
      const rawOutput = assistantMessageText(message);
      if (tool) {
        tool.status = message.isError ? 'failed' : 'completed';
        tool.output = rawOutput.slice(-8000);
        if (!message.isError && tool.name === 'web_search') {
          turnSources = mergeSources(turnSources, extractWebSearchSources(rawOutput));
        }
      }
      return;
    }
    if (message.role !== 'user' && message.role !== 'assistant') return;
    if (message.role === 'user') turnSources = [];
    const text = assistantMessageText(message).slice(-80_000);
    const thinking = message.role === 'assistant'
      ? message.content.filter(part => part.type === 'thinking').map(part => part.thinking).join('\n').slice(-80_000) : '';
    const tools: AssistantTool[] = message.role === 'assistant'
      ? message.content.filter(part => part.type === 'toolCall').map(part => ({ id: part.id, name: part.name, status: streaming ? 'preparing' : 'pending' })) : [];
    for (const tool of tools) calls.set(tool.id, tool);
    const at = typeof message.timestamp === 'number' && Number.isFinite(message.timestamp) && message.timestamp > 0
      ? new Date(message.timestamp).toISOString()
      : undefined;
    const sources = message.role === 'assistant' && text.trim() && turnSources.length > 0 ? [...turnSources] : undefined;
    if (sources && !streaming) turnSources = [];
    if (text || thinking || tools.length) messages.push({ id, role: message.role, text,
      ...(at ? { at } : {}),
      ...(thinking ? { thinking } : {}), ...(tools.length ? { tools } : {}), ...(sources ? { sources } : {}), ...(streaming ? { streaming: true } : {}) });
  };
  for (const entry of entries) {
    if (entry.kind === 'friday.health-share' && typeof entry.data === 'object' && entry.data && 'text' in entry.data && typeof entry.data.text === 'string') {
      turnSources = [];
      const at = 'at' in entry.data && typeof entry.data.at === 'string' ? entry.data.at : undefined;
      messages.push({ id: String(entry.id), role: 'assistant', text: entry.data.text.slice(-80_000), ...(at ? { at } : {}) });
    }
    if (entry.kind === 'friday.proactive' || entry.kind === 'pi.compaction' || entry.kind === 'pi.reset') continue;
    (entry.model ?? []).forEach((message, index) => {
      const id = message.role === 'assistant' && entry.byTaskId !== undefined
        ? `friday-response:${entry.byTaskId}:${message.timestamp}:${index}` : index === 0 ? String(entry.id) : `${entry.id}:${index}`;
      append(message, id);
    });
  }
  if (live?.generation?.message && live.run) {
    const id = `friday-response:${live.run.taskId}:${live.generation.message.timestamp}:0`;
    if (!messages.some(message => message.id === id)) append(live.generation.message as Message, id, true);
  }
  for (const slot of live?.tools ?? []) {
    const tool = calls.get(slot.callId);
    if (!tool || tool.status === 'completed' || tool.status === 'failed') continue;
    tool.status = slot.status === 'done' ? 'completed' : slot.status;
    if (slot.output) tool.output = slot.output.slice(-8000);
  }
  // A stopped run cannot leave its last tool permanently marked as running.
  if (live && !live.run) for (const tool of calls.values()) {
    if (['preparing', 'pending', 'running'].includes(tool.status)) tool.status = 'interrupted';
  }
  let activity: AssistantActivity | undefined;
  if (live?.compactions?.length) {
    // Durable may compact in parallel with generation or between two runs.
    activity = { phase: 'compacting', round: (live.run?.turns ?? 0) + 1 };
  } else if (live?.run) {
    const content = live.generation?.message?.content;
    const last = content?.at(-1);
    const tool = live.tools?.find(tool => tool.status !== 'done');
    const phase = live.generation?.retry ? 'retrying' : tool ? 'tools'
      : last?.type === 'thinking' ? 'thinking' : last?.type === 'text' ? 'responding'
      : last?.type === 'toolCall' ? 'preparingTool' : 'preparing';
    activity = { phase, round: live.run.turns + 1, ...(tool ? { tool: tool.name } : {}) };
  }
  return { messages, activity };
}
