import { accessSync, constants } from 'node:fs';
import { delimiter, join } from 'node:path';
import { homedir } from 'node:os';
import type { AgentInfo } from './types.js';

export function findExecutable(command: string): string | null {
  const paths = [...new Set((process.env.PATH ?? '').split(delimiter).concat('/opt/homebrew/bin', '/usr/local/bin', join(homedir(), '.local/bin')))];
  for (const directory of paths.filter(Boolean)) {
    const path = join(directory, command);
    try { accessSync(path, constants.X_OK); return path; } catch { /* Try the next PATH entry. */ }
  }
  return null;
}

const agentsCacheTTL = 30_000;
let cachedAgents: { path: string; expires: number; value: AgentInfo[] } | undefined;

export function discoverAgents(): AgentInfo[] {
  const pathKey = process.env.PATH ?? '';
  const now = Date.now();
  if (cachedAgents && cachedAgents.path === pathKey && cachedAgents.expires > now) return cachedAgents.value;
  const executable = findExecutable('pi');
  const value: AgentInfo[] = [{
    id: 'pi',
    name: 'Pi',
    description: '本地编码与任务执行引擎；通过原生 RPC 运行，配置见「Providers → Pi」',
    installed: executable !== null,
    executable,
    executableSupported: true,
  }];
  cachedAgents = { path: pathKey, expires: now + agentsCacheTTL, value };
  return value;
}
