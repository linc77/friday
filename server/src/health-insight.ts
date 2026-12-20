import { createHash } from 'node:crypto';
import { Type } from 'typebox';
import { Value } from 'typebox/value';
import type { Engine } from './engine.js';

const count = Type.Integer({ minimum: 0, maximum: 50000 });
const ms = Type.Number({ minimum: 0, maximum: 5000 });
const bpm = Type.Integer({ minimum: 1, maximum: 500 });
const choices = (...values: string[]) => Type.Union(values.map(value => Type.Literal(value)));
const strict = { additionalProperties: false };
const request = Type.Object({
  consent: Type.Literal(true), generation: count, provider: Type.String({ maxLength: 100 }), model: Type.String({ maxLength: 512 }),
  destination: Type.String({ pattern: '^[a-f0-9]{64}$' }), language: choices('zh-Hans', 'en'),
  summary: Type.Object({
    kind: choices('now', 'sustained', 'morning', 'evening', 'weekly'), metric: Type.Literal('RMSSD'),
    ageMinutes: count, latestMS: ms, median15MS: Type.Optional(ms), usualLowMS: Type.Optional(ms), usualHighMS: Type.Optional(ms),
    referenceDays: Type.Integer({ minimum: 0, maximum: 28 }), band: Type.Optional(choices('lower', 'typical', 'higher')),
    sustained: Type.Boolean(), recentBPM: Type.Optional(bpm), activity: Type.Optional(choices('exercise', 'sleep')),
    feeling: Type.Optional(choices('relaxed', 'normal', 'someStress', 'stressed', 'exercise')),
    context: Type.Optional(choices('work', 'caffeine', 'tired', 'resting')),
    comparison: Type.Object({ matched: count, feltStress: count, evaluated: count, baselineHits: count, personalHits: count }, strict),
    days: Type.Array(Type.Object({
      date: Type.String({ pattern: '^\\d{4}-\\d{2}-\\d{2}$' }), sleepMinutes: Type.Optional(count), exerciseMinutes: Type.Optional(count),
      restingBPM: Type.Optional(bpm), medianHRV: Type.Optional(ms), samples: count, checkIns: count, feltStress: count,
    }, strict), { minItems: 1, maxItems: 7 }),
  }, strict),
}, strict);

async function insightConnection(engine: Engine, device: string) {
  const status = await engine.proactive.status(device);
  if (device === 'owner' || status.settings.sourceDeviceId !== device || !status.settings.modelConsent ||
      !status.sources.some(s => s.enabled && s.deviceId === device)) {
    throw new Error('请先在「健康与主动分享」中开启本机健康同步并允许模型分析。');
  }
  if (!engine.agentOptions) await engine.modelConnection.ready();
  const connection = engine.agentOptions ?? engine.modelConnection;
  const provider = engine.agentOptions ? connection.model.provider : (await engine.modelConnection.status()).provider;
  const model = connection.models.getModel(connection.model.provider, connection.model.modelId);
  if (!model) throw new Error('请先在主机上配置 Friday 模型。');
  // A custom provider can change endpoints without changing its display name or model ID.
  const destination = createHash('sha256').update(JSON.stringify([model.provider, model.baseUrl, model.id])).digest('hex');
  return { connection, model, settings: { provider, model: model.id, generation: status.settings.generation, destination } };
}

export async function healthInsightSettings(engine: Engine, device: string) {
  return (await insightConnection(engine, device)).settings;
}

// A single, stateless interpretation. Keep the phone's private feedback out of the daily
// share, main conversation, durable prompts, agent tools and workspace snapshots.
export async function interpretHealth(engine: Engine, device: string, body: unknown, signal: AbortSignal) {
  if (!Value.Check(request, body)) throw new Error('健康解读摘要或授权无效');
  const authorizedConnection = async () => {
    const current = await insightConnection(engine, device);
    const { provider, model, generation, destination } = current.settings;
    if (body.generation !== generation || body.provider !== provider || body.model !== model || body.destination !== destination) {
      throw new Error('主机、模型或授权已变化，请重新选择解读方式。');
    }
    return current;
  };
  const { connection, model } = await authorizedConnection();
  const guidance = {
    now: '解读最近的测量和本人的感受，给一个可选的小建议。',
    sustained: '说明近期持续的 HRV 变化，温和地邀请用户记录感受。',
    morning: '结合昨夜睡眠和近期静息心率，回顾晨间恢复情况。',
    evening: '简洁回顾今天的自评、活动和 HRV，与之前几天比较。',
    weekly: '结合今天的情况回顾本周趋势，指出一项值得继续观察的关系及其样本局限。',
  }[body.summary.kind];
  const instructions = `你是 Friday 的健康助手。${guidance} 用${body.language === 'en' ? '英文' : '简体中文'}写两三句纯文本。只用所附摘要。ageMinutes 是距最近测量的分钟数，超过 15 分钟或 band 缺失时不推测当前压力。band 是 HRV 相对个人范围推测的身体压力，不能据此判定心理压力。感受以本人反馈为准，运动和睡眠可能影响测量。comparison 是相似状态的自评计数与历史预测命中次数，不能证明模型准确率。缺失数据保持未知。区分事实与推测，不作诊断、因果断言、打分或用药建议。`;
  let text: string;
  try {
    signal.throwIfAborted();
    const response = await connection.models.completeSimple(model, {
      systemPrompt: instructions,
      messages: [{ role: 'user', content: JSON.stringify(body.summary), timestamp: Date.now() }],
    }, { signal: AbortSignal.any([signal, AbortSignal.timeout(35_000)]), maxTokens: 1200, maxRetries: 0 });
    text = response.content.flatMap(part => part.type === 'text' ? [part.text] : []).join('').trim();
    if (response.stopReason !== 'stop' || !text) throw new Error();
  } catch { throw new Error('模型暂时无法完成健康解读'); }
  await authorizedConnection();
  return { text };
}
