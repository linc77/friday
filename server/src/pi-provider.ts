import { execFile } from 'node:child_process';
import { access, mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { constants } from 'node:fs';
import { homedir } from 'node:os';
import { isAbsolute, join, resolve } from 'node:path';
import { randomUUID } from 'node:crypto';
import { findExecutable } from './agents.js';
import { expandHome } from './personal-workspace.js';
import { PiRpc, piRecord } from './pi-rpc.js';

export const piThinkingLevels = ['off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'] as const;

export type PiEnvEntry = { name: string; value: string };
export type PiSettings = {
  enabled: boolean;
  binaryPath: string;
  homePath: string;
  model: string;
  reasoningEffort: string;
  launchArgs: string;
  environment: PiEnvEntry[];
};

export type PiModel = {
  id: string;
  name: string;
  description: string;
  isDefault: boolean;
  reasoningEfforts: string[];
  defaultReasoningEffort: string;
};

export type PiStatus = {
  provider: 'pi';
  displayName: string;
  enabled: boolean;
  model: string;
  installed: boolean;
  connected: boolean;
  version: string | null;
  error: string | null;
  checkedAt: string;
  models: PiModel[];
  settings: (Omit<PiSettings, 'environment'> & { environment: { name: string; value: string | null; hasValue: boolean }[] }) | null;
};

export const defaultPiSettings: PiSettings = {
  enabled: false,
  binaryPath: 'pi',
  homePath: '',
  model: 'default',
  reasoningEffort: '',
  launchArgs: '',
  environment: [],
};

const reservedArgs = new Set(['--help', '-h', '--list-models', '--mode', '--no-session', '--print', '-p', '--resume', '-r', '--session', '--session-id', '--fork', '--version', '-v']);
const envNamePattern = /^[A-Za-z_][A-Za-z0-9_]*$/;

export function parseLaunchArgs(value: string): string[] {
  const args: string[] = [];
  let current = '';
  let quote: '"' | "'" | null = null;
  let escape = false;
  let token = false;
  for (const ch of value) {
    if (escape) { current += ch; escape = false; token = true; continue; }
    if (quote === "'") { if (ch === "'") quote = null; else current += ch; token = true; continue; }
    if (quote === '"') { if (ch === '\\') escape = true; else if (ch === '"') quote = null; else current += ch; token = true; continue; }
    if (ch === '\\') { escape = true; token = true; continue; }
    if (ch === '"' || ch === "'") { quote = ch; token = true; continue; }
    if (/\s/.test(ch)) { if (token) { args.push(current); current = ''; token = false; } continue; }
    current += ch; token = true;
  }
  if (escape || quote) throw new Error('启动参数引号未闭合');
  if (token) args.push(current);
  return args;
}

export function validatePiLaunchArgs(value: string): string[] {
  const args = parseLaunchArgs(value);
  for (const arg of args) {
    const flag = arg.split('=')[0]!;
    if (reservedArgs.has(flag)) throw new Error(`Pi ${flag} 参数由 Friday 管理`);
    if (arg === '--' || arg.startsWith('@')) throw new Error('Pi 启动参数不能包含提示词');
  }
  return args;
}

export function validatePiSettings(input: unknown, previous = defaultPiSettings): PiSettings {
  if (!input || typeof input !== 'object' || Array.isArray(input)) throw new Error('Pi 配置格式无效');
  const body = input as Record<string, unknown>;
  const enabled = typeof body.enabled === 'boolean' ? body.enabled : previous.enabled;
  const binaryPath = typeof body.binaryPath === 'string' && body.binaryPath.trim() ? body.binaryPath.trim() : previous.binaryPath;
  const homePath = typeof body.homePath === 'string' ? body.homePath.trim() : previous.homePath;
  const model = typeof body.model === 'string' && body.model.trim() ? body.model.trim() : 'default';
  const reasoningEffort = typeof body.reasoningEffort === 'string' ? body.reasoningEffort.trim() : '';
  const launchArgs = typeof body.launchArgs === 'string' ? body.launchArgs.trim() : previous.launchArgs;
  if (binaryPath.length > 512 || homePath.length > 512 || model.length > 200 || launchArgs.length > 2000) throw new Error('Pi 配置字段过长');
  if (reasoningEffort && !(piThinkingLevels as readonly string[]).includes(reasoningEffort)) throw new Error('Pi 推理强度无效');
  validatePiLaunchArgs(launchArgs);

  const prevEnv = new Map(previous.environment.map(item => [item.name, item.value]));
  const environment: PiEnvEntry[] = [];
  const rawEnv = Array.isArray(body.environment) ? body.environment : previous.environment;
  const seen = new Set<string>();
  for (const item of rawEnv) {
    if (!item || typeof item !== 'object' || Array.isArray(item)) throw new Error('环境变量格式无效');
    const entry = item as Record<string, unknown>;
    const name = typeof entry.name === 'string' ? entry.name.trim() : '';
    if (!name || !envNamePattern.test(name) || seen.has(name)) throw new Error(`环境变量名称无效：${name}`);
    if (name === 'PI_CODING_AGENT_DIR') throw new Error('请通过配置目录设置 PI_CODING_AGENT_DIR');
    seen.add(name);
    const value = typeof entry.value === 'string' ? entry.value : prevEnv.get(name) ?? '';
    environment.push({ name, value });
  }
  return { enabled, binaryPath, homePath, model, reasoningEffort, launchArgs, environment };
}

export async function loadPiSettings(directory: string): Promise<PiSettings> {
  try {
    return validatePiSettings(JSON.parse(await readFile(join(directory, 'pi-provider.json'), 'utf8')));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return structuredClone(defaultPiSettings);
    return structuredClone(defaultPiSettings);
  }
}

export function piAccountEnvironment(settings: PiSettings) {
  const home = resolve(expandHome(settings.homePath || process.env.PI_CODING_AGENT_DIR || join(homedir(), '.pi/agent')));
  return {
    home,
    env: {
      ...Object.fromEntries(settings.environment.map(entry => [entry.name, entry.value])),
      PI_CODING_AGENT_DIR: home,
    } as NodeJS.ProcessEnv,
  };
}

export function piModelInventory(data: unknown, state: unknown): PiModel[] {
  const rawModels = piRecord(data)?.models;
  if (!Array.isArray(rawModels)) throw new Error('Pi 未返回有效模型列表');
  const active = piRecord(piRecord(state)?.model);
  const seen = new Set<string>();
  const models: PiModel[] = [{ id: 'default', name: 'Pi default', description: '', isDefault: true, reasoningEfforts: [], defaultReasoningEffort: '' }];
  for (const input of rawModels) {
    const model = piRecord(input);
    if (typeof model?.provider !== 'string' || !model.provider.trim() || typeof model.id !== 'string' || !model.id.trim()) continue;
    const id = `${model.provider}/${model.id}`;
    if (seen.has(id)) continue;
    seen.add(id);
    const map = piRecord(model.thinkingLevelMap);
    const reasoningEfforts = model.reasoning === true
      ? piThinkingLevels.filter(level => map?.[level] !== null && (!['xhigh', 'max'].includes(level) || map?.[level] !== undefined))
      : [];
    const current = active?.provider === model.provider && active?.id === model.id ? piRecord(state)?.thinkingLevel : undefined;
    const defaultReasoningEffort = typeof current === 'string' && reasoningEfforts.includes(current as any) ? current : '';
    models.push({
      id,
      name: typeof model.name === 'string' ? model.name : id,
      description: model.provider,
      isDefault: false,
      reasoningEfforts: [...reasoningEfforts],
      defaultReasoningEffort,
    });
  }
  return models;
}

export class PiConnection {
  private cached?: { key: string; at: number; value: PiStatus };
  private clients = new Set<PiRpc>();
  private saving = false;

  constructor(readonly directory: string) {}

  private async configured(settings: PiSettings) {
    const binary = expandHome(settings.binaryPath);
    const command = isAbsolute(binary) ? binary : findExecutable(binary);
    if (!command) throw new Error('找不到 Pi，请检查可执行文件路径');
    try { await access(command, constants.X_OK); } catch { throw new Error('找不到 Pi，请检查可执行文件路径'); }
    const account = piAccountEnvironment(settings);
    return { command, home: account.home, env: { ...process.env, ...account.env }, args: validatePiLaunchArgs(settings.launchArgs) };
  }

  async status(owner = false, reload = false): Promise<PiStatus> {
    const settings = await loadPiSettings(this.directory);
    const key = JSON.stringify(settings);
    let value: PiStatus;
    if (!reload && this.cached && this.cached.key === key && Date.now() - this.cached.at < 60_000) {
      value = this.cached.value;
    } else {
      value = {
        provider: 'pi',
        displayName: 'Pi',
        enabled: settings.enabled,
        model: settings.model || 'default',
        installed: false,
        connected: false,
        version: null,
        error: null,
        checkedAt: new Date().toISOString(),
        models: [],
        settings: null,
      };
      let rpc: PiRpc | undefined;
      try {
        const configured = await this.configured(settings);
        value.installed = true;
        if (settings.enabled) {
          value.version = await new Promise<string | null>(resolveVersion =>
            execFile(configured.command, ['--version'], { env: configured.env, timeout: 4000, maxBuffer: 4096 }, (_err, stdout) =>
              resolveVersion(stdout.match(/\d+\.\d+\.\d+/)?.[0] ?? null),
            ),
          );
          rpc = this.client(configured, undefined, true);
          rpc.onEvent = event => {
            if (event.type === 'extension_ui_request' && ['confirm', 'select', 'input', 'editor'].includes(event.method)) {
              void rpc!.send({ type: 'extension_ui_response', id: event.id, cancelled: true }).catch(() => {});
            }
          };
          const state = await rpc.request({ type: 'get_state' }, 15_000);
          value.models = piModelInventory(await rpc.request({ type: 'get_available_models' }, 15_000), state);
          value.connected = value.models.length > 1;
          if (!value.connected) value.error = 'Pi 没有可用的已认证模型，请在主机运行 pi /login 或配置模型凭据';
        }
      } catch (error) {
        value.error = (error as Error).message;
      } finally {
        if (rpc) await this.release(rpc);
      }
      this.cached = { key, at: Date.now(), value };
    }
    return {
      ...value,
      settings: owner
        ? { ...settings, environment: settings.environment.map(entry => ({ name: entry.name, value: null, hasValue: true })) }
        : null,
    };
  }

  async save(input: unknown): Promise<PiStatus> {
    if (this.saving) throw new Error('正在保存 Pi 配置');
    this.saving = true;
    try {
      const previous = await loadPiSettings(this.directory);
      const next = validatePiSettings(input, previous);
      await mkdir(this.directory, { recursive: true, mode: 0o700 });
      const target = join(this.directory, 'pi-provider.json');
      const temp = `${target}.${randomUUID()}.tmp`;
      await writeFile(temp, JSON.stringify(next, null, 2) + '\n', { mode: 0o600 });
      try { await rename(temp, target); } catch (error) { await rm(temp, { force: true }).catch(() => {}); throw error; }
      this.cached = undefined;
      return this.status(true, true);
    } finally {
      this.saving = false;
    }
  }

  async runtime(selection?: { model?: string; reasoningEffort?: string }) {
    if (this.saving) throw new Error('正在保存 Pi 配置');
    const state = await this.status();
    const settings = await loadPiSettings(this.directory);
    if (!state.enabled || !state.connected) {
      throw new Error(state.enabled ? state.error ?? 'Pi 尚未就绪' : '请先在「设置 → Providers → Pi」中启用 Pi');
    }
    const model = selection?.model || settings.model || 'default';
    const effort = selection?.reasoningEffort ?? settings.reasoningEffort;
    return { ...(await this.configured(settings)), model, effort };
  }

  client(configured: { command: string; args: string[]; env: NodeJS.ProcessEnv }, cwd?: string, ephemeral = false, sessionPath?: string) {
    const args = ['--mode', 'rpc', ...(ephemeral ? ['--no-session'] : sessionPath ? ['--session', sessionPath] : []), ...configured.args];
    const rpc = new PiRpc(configured.command, args, cwd, configured.env);
    this.clients.add(rpc);
    return rpc;
  }

  async release(rpc: PiRpc) {
    this.clients.delete(rpc);
    await rpc.close();
  }

  async close() {
    await Promise.all([...this.clients].map(rpc => this.release(rpc)));
  }
}
