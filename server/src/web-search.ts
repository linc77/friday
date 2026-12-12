import { randomUUID } from 'node:crypto';
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

export type WebSearchTopic = 'general' | 'news' | 'finance';
export type WebSearchDepth = 'basic' | 'advanced';
export type WebSearchTimeRange = 'day' | 'week' | 'month' | 'year';

export type WebSearchSettings = {
  provider: 'tavily';
  enabled: boolean;
  apiKey: string;
};

export type WebSearchStatus = {
  provider: 'tavily';
  enabled: boolean;
  configured: boolean;
  connected: boolean;
};

export type WebSearchParams = {
  query: string;
  topic?: WebSearchTopic;
  searchDepth?: WebSearchDepth;
  maxResults?: number;
  timeRange?: WebSearchTimeRange;
  includeImages?: boolean;
  includeAnswer?: boolean;
  includeDomains?: string[];
  excludeDomains?: string[];
};

export type WebSearchResultItem = {
  title: string;
  url: string;
  content: string;
  favicon?: string;
  publishedDate?: string;
  score?: number;
};

export type WebSearchImage = {
  url: string;
  description?: string;
};

export type WebSearchResponse = {
  query: string;
  answer?: string;
  results: WebSearchResultItem[];
  images?: WebSearchImage[];
};

export type WebExtractResult = {
  results: { url: string; content: string; publishedDate?: string }[];
  failed: { url: string; error: string }[];
};

const tavilySearchEndpoint = 'https://api.tavily.com/search';
const tavilyExtractEndpoint = 'https://api.tavily.com/extract';
const defaultSettings: WebSearchSettings = { provider: 'tavily', enabled: false, apiKey: '' };

// Keep upstream error bodies private so credentials or headers are never echoed back.
function tavilyError(status?: number): string {
  if (status === 401 || status === 403) return 'Tavily API Key 无效或没有访问权限，请检查后重试。';
  if (status === 429 || status === 432 || status === 433) return 'Tavily 请求过于频繁或额度不足，请检查配额后重试。';
  if (status === 400 || status === 422) return 'Tavily 搜索请求参数无效，请调整查询后重试。';
  if (status && status >= 500) return 'Tavily 服务暂时不可用，请稍后重试。';
  return '无法连接 Tavily 搜索服务，请检查主机网络或代理后重试。';
}

function validateApiKey(value: string): string {
  const key = value.trim();
  if (!key || key.length > 512 || /[^\x21-\x7e]/.test(key)) {
    throw new Error('请输入有效的 Tavily API Key。');
  }
  return key;
}

function normalizeHttpUrl(raw: string): string | null {
  let url: URL;
  try {
    url = new URL(raw.trim());
  } catch {
    return null;
  }
  if (!['http:', 'https:'].includes(url.protocol) || !url.hostname || url.username || url.password) {
    return null;
  }
  return url.toString();
}

function truncateText(value: unknown, maxLength: number): string {
  if (typeof value !== 'string') return '';
  const trimmed = value.trim();
  return trimmed.length > maxLength ? `${trimmed.slice(0, maxLength)}…` : trimmed;
}

function normalizeDomain(raw: unknown): string | null {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim().toLowerCase();
  if (!trimmed || trimmed.length > 253 || /\s/.test(trimmed)) return null;
  let host: string;
  try {
    const parsed = new URL(trimmed.includes('://') ? trimmed : `https://${trimmed}`);
    if (!['http:', 'https:'].includes(parsed.protocol) || parsed.username || parsed.password) return null;
    host = parsed.hostname.toLowerCase();
  } catch {
    return null;
  }
  host = host.replace(/^www\./, '').replace(/\.$/, '');
  if (!host || host.length > 253 || !host.includes('.') || !/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/.test(host)) {
    return null;
  }
  return host;
}

function normalizeDomains(raw?: string[]): string[] {
  if (!Array.isArray(raw)) return [];
  const seen = new Set<string>();
  const domains: string[] = [];
  for (const item of raw) {
    const normalized = normalizeDomain(item);
    if (!normalized || seen.has(normalized)) continue;
    seen.add(normalized);
    domains.push(normalized);
    if (domains.length >= 20) break;
  }
  return domains;
}

function parseSavedSettings(raw: unknown): WebSearchSettings {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error('Invalid web-search.json');
  }
  const value = raw as Record<string, unknown>;
  const apiKey = typeof value.apiKey === 'string' ? value.apiKey.trim() : '';
  if (apiKey && (apiKey.length > 512 || /[^\x21-\x7e]/.test(apiKey))) {
    throw new Error('Invalid apiKey in web-search.json');
  }
  const enabled = typeof value.enabled === 'boolean' ? value.enabled && !!apiKey : false;
  return { provider: 'tavily', enabled, apiKey };
}

export class WebSearchConnection {
  private readonly file: string;
  private settings: WebSearchSettings = { ...defaultSettings };
  private loading?: Promise<void>;
  private pending?: Promise<unknown>;
  private controller?: AbortController;

  constructor(private readonly directory: string, private readonly request: typeof fetch = fetch) {
    this.file = join(directory, 'web-search.json');
  }

  open(): Promise<void> {
    return this.loading ??= (async () => {
      let contents: string;
      try {
        contents = await readFile(this.file, 'utf8');
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code === 'ENOENT') return;
        throw error;
      }
      try {
        this.settings = parseSavedSettings(JSON.parse(contents));
      } catch {
        throw new Error('Friday 无法读取已保存的网页搜索配置，请检查主机上的 web-search.json。');
      }
    })();
  }

  async status(): Promise<WebSearchStatus> {
    await this.open();
    const configured = !!this.settings.apiKey;
    const enabled = this.settings.enabled && configured;
    return { provider: 'tavily', enabled, configured, connected: enabled };
  }

  private async postJson(endpoint: string, apiKey: string, payload: Record<string, unknown>, signal: AbortSignal): Promise<any> {
    let status: number | undefined;
    try {
      const response = await this.request(endpoint, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${apiKey}`,
          'Content-Type': 'application/json',
          Accept: 'application/json',
        },
        body: JSON.stringify(payload),
        signal,
        redirect: 'error',
      });
      status = response.status;
      if (!response.ok) throw new Error();
      return await response.json();
    } catch (error) {
      if (signal.aborted && status === undefined) throw error;
      throw new Error(tavilyError(status));
    }
  }

  private async persist(next: WebSearchSettings): Promise<void> {
    await mkdir(this.directory, { recursive: true, mode: 0o700 });
    const temporary = `${this.file}.${randomUUID()}.tmp`;
    try {
      await writeFile(temporary, JSON.stringify(next, null, 2) + '\n', { mode: 0o600, flag: 'wx' });
      await rename(temporary, this.file);
    } catch {
      throw new Error('Friday 无法保存网页搜索配置，请检查主机数据目录的权限和可用空间。');
    } finally {
      await rm(temporary, { force: true }).catch(() => {});
    }
    this.settings = next;
  }

  private async operation<T>(run: (signal: AbortSignal) => Promise<T>): Promise<T> {
    if (this.pending) throw new Error('正在验证网页搜索配置，请稍候。');
    const controller = this.controller = new AbortController();
    const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]);
    this.pending = run(signal);
    try {
      return await this.pending as T;
    } finally {
      this.pending = undefined;
      this.controller = undefined;
    }
  }

  async save(input: unknown): Promise<WebSearchStatus> {
    return this.operation(async signal => {
      await this.open();
      if (!input || typeof input !== 'object' || Array.isArray(input)) {
        throw new Error('请输入网页搜索配置。');
      }
      const value = input as Record<string, unknown>;
      const rawKey = typeof value.apiKey === 'string' ? value.apiKey.trim() : '';
      const enabled = typeof value.enabled === 'boolean' ? value.enabled : this.settings.enabled;
      const hasNewKey = rawKey.length > 0;
      const nextKey = hasNewKey ? validateApiKey(rawKey) : this.settings.apiKey;

      if (enabled && !nextKey) {
        throw new Error('启用网页搜索前，请先输入 Tavily API Key。');
      }

      if (hasNewKey || (enabled && !this.settings.enabled && nextKey)) {
        const probe = await this.postJson(
          tavilySearchEndpoint,
          nextKey,
          { query: 'Tavily API connectivity check', search_depth: 'basic', max_results: 1, include_answer: false, include_images: false },
          signal,
        );
        if (!probe || !Array.isArray(probe.results)) {
          throw new Error('Tavily 返回了异常响应，请稍后重试。');
        }
        signal.throwIfAborted();
      }

      await this.persist({ provider: 'tavily', enabled: enabled && !!nextKey, apiKey: nextKey });
      return this.status();
    });
  }

  async clearKey(): Promise<WebSearchStatus> {
    return this.operation(async () => {
      await this.open();
      await this.persist({ provider: 'tavily', enabled: false, apiKey: '' });
      return this.status();
    });
  }

  private async activeKey(): Promise<string> {
    await this.open();
    if (!this.settings.enabled || !this.settings.apiKey) {
      throw new Error('网页搜索未启用，请先在「设置 → Providers → Friday」中配置并启用 Tavily 网页搜索。');
    }
    return this.settings.apiKey;
  }

  async search(params: WebSearchParams, abortSignal?: AbortSignal): Promise<WebSearchResponse> {
    const apiKey = await this.activeKey();
    const query = params.query.trim();
    if (!query || query.length > 500) {
      throw new Error('搜索关键词不能为空，且不能超过 500 个字符。');
    }
    const maxResults = Math.min(10, Math.max(1, Math.trunc(params.maxResults ?? 5)));
    const topic: WebSearchTopic = params.topic ?? 'general';
    const searchDepth: WebSearchDepth = params.searchDepth ?? 'basic';
    const includeImages = params.includeImages ?? false;
    const includeAnswer = params.includeAnswer ?? true;
    const includeDomains = normalizeDomains(params.includeDomains);
    const includeSet = new Set(includeDomains);
    const excludeDomains = normalizeDomains(params.excludeDomains).filter(domain => !includeSet.has(domain));

    const payload: Record<string, unknown> = {
      query,
      topic,
      search_depth: searchDepth,
      max_results: maxResults,
      include_answer: includeAnswer,
      include_images: includeImages,
      include_favicon: true,
      ...(includeImages ? { include_image_descriptions: true } : {}),
      ...(params.timeRange ? { time_range: params.timeRange } : {}),
      ...(includeDomains.length ? { include_domains: includeDomains } : {}),
      ...(excludeDomains.length ? { exclude_domains: excludeDomains } : {}),
    };

    const signal = abortSignal
      ? AbortSignal.any([abortSignal, AbortSignal.timeout(25_000)])
      : AbortSignal.timeout(25_000);
    const body = await this.postJson(tavilySearchEndpoint, apiKey, payload, signal);

    const results: WebSearchResultItem[] = Array.isArray(body?.results)
      ? body.results
          .map((item: any): WebSearchResultItem | null => {
            const url = typeof item?.url === 'string' ? normalizeHttpUrl(item.url) : null;
            if (!url) return null;
            const title = truncateText(item.title, 200) || url;
            const content = truncateText(item.content, 900);
            const favicon = typeof item.favicon === 'string' ? normalizeHttpUrl(item.favicon) ?? undefined : undefined;
            const publishedDate = typeof item.published_date === 'string' && item.published_date.trim()
              ? item.published_date.trim().slice(0, 64)
              : undefined;
            const score = typeof item.score === 'number' && Number.isFinite(item.score)
              ? Number(item.score.toFixed(3))
              : undefined;
            return {
              title,
              url,
              content,
              ...(favicon ? { favicon } : {}),
              ...(publishedDate ? { publishedDate } : {}),
              ...(score !== undefined ? { score } : {}),
            };
          })
          .filter((item: WebSearchResultItem | null): item is WebSearchResultItem => item !== null)
          .slice(0, maxResults)
      : [];

    const images: WebSearchImage[] = includeImages && Array.isArray(body?.images)
      ? body.images
          .map((item: any): WebSearchImage | null => {
            const rawUrl = typeof item === 'string' ? item : typeof item?.url === 'string' ? item.url : '';
            const url = normalizeHttpUrl(rawUrl);
            if (!url) return null;
            const description = typeof item === 'object' && item ? truncateText(item.description, 200) : '';
            return { url, ...(description ? { description } : {}) };
          })
          .filter((item: WebSearchImage | null): item is WebSearchImage => item !== null)
          .slice(0, 4)
      : [];

    const answer = truncateText(body?.answer, 1200);
    return {
      query,
      ...(answer ? { answer } : {}),
      results,
      ...(images.length ? { images } : {}),
    };
  }

  async extract(rawUrls: string[], abortSignal?: AbortSignal): Promise<WebExtractResult> {
    const apiKey = await this.activeKey();
    const urls = [...new Set(rawUrls.map(normalizeHttpUrl).filter((url): url is string => url !== null))].slice(0, 3);
    if (!urls.length) {
      throw new Error('请提供至少一个有效的 HTTP 或 HTTPS 网页地址。');
    }

    const signal = abortSignal
      ? AbortSignal.any([abortSignal, AbortSignal.timeout(30_000)])
      : AbortSignal.timeout(30_000);
    const body = await this.postJson(
      tavilyExtractEndpoint,
      apiKey,
      { urls, extract_depth: 'basic', format: 'markdown', include_images: false },
      signal,
    );

    const results = Array.isArray(body?.results)
      ? body.results
          .map((item: any) => {
            const url = typeof item?.url === 'string' ? normalizeHttpUrl(item.url) : null;
            if (!url) return null;
            const content = truncateText(item.raw_content ?? item.content, 6000);
            const publishedDate = typeof item.published_date === 'string' && item.published_date.trim()
              ? item.published_date.trim().slice(0, 64)
              : undefined;
            return { url, content, ...(publishedDate ? { publishedDate } : {}) };
          })
          .filter((item: any): item is { url: string; content: string; publishedDate?: string } => item !== null)
      : [];

    const failed = Array.isArray(body?.failed_results)
      ? body.failed_results
          .map((item: any) => {
            const url = typeof item?.url === 'string' ? item.url.trim() : '';
            if (!url) return null;
            return { url, error: truncateText(item.error, 300) || '无法读取网页内容' };
          })
          .filter((item: any): item is { url: string; error: string } => item !== null)
      : [];

    return { results, failed };
  }

  async close(): Promise<void> {
    this.controller?.abort();
    await this.pending?.catch(() => {});
  }
}
