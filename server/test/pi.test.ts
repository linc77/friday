import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm, stat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { piFramer } from '../src/pi-rpc.js';
import { defaultPiSettings, parseLaunchArgs, piModelInventory, PiConnection, validatePiSettings } from '../src/pi-provider.js';

test('piFramer splits LF lines cleanly including Unicode line separators', () => {
  const frame = piFramer();
  assert.deepEqual(frame('{"a":"hello\u2028world"}\n{"b":'), ['{"a":"hello\u2028world"}']);
  assert.deepEqual(frame('2}\r\n'), ['{"b":2}']);
});

test('Pi settings validation rejects reserved flags and protects PI_CODING_AGENT_DIR', () => {
  assert.deepEqual(parseLaunchArgs('--flag "two words" --other'), ['--flag', 'two words', '--other']);
  assert.throws(() => parseLaunchArgs('"unclosed'), /未闭合/);
  assert.throws(() => validatePiSettings({ ...defaultPiSettings, launchArgs: '--mode rpc' }), /--mode/);
  assert.throws(
    () => validatePiSettings({ ...defaultPiSettings, environment: [{ name: 'PI_CODING_AGENT_DIR', value: '/tmp' }] }),
    /PI_CODING_AGENT_DIR/,
  );
  assert.throws(() => validatePiSettings({ ...defaultPiSettings, reasoningEffort: 'invalid' }), /推理强度/);
});

test('piModelInventory builds default plus deduplicated provider/model entries', () => {
  const models = piModelInventory(
    {
      models: [
        { provider: 'openai', id: 'gpt-5', name: 'GPT-5', reasoning: true, thinkingLevelMap: { low: {}, high: {} } },
        { provider: 'openai', id: 'gpt-5', name: 'Duplicate' },
      ],
    },
    { model: { provider: 'openai', id: 'gpt-5' }, thinkingLevel: 'high' },
  );
  assert.equal(models.length, 2);
  assert.equal(models[0].id, 'default');
  assert.equal(models[1].id, 'openai/gpt-5');
  assert.equal(models[1].defaultReasoningEffort, 'high');
});

test('PiConnection persists 0600 settings and reports unavailable binary cleanly', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'friday-pi-'));
  const connection = new PiConnection(directory);
  try {
    const saved = await connection.save({ ...defaultPiSettings, enabled: true, binaryPath: '/nonexistent/pi-bin' });
    assert.equal(saved.installed, false);
    assert.equal(saved.connected, false);
    assert.equal((await stat(join(directory, 'pi-provider.json'))).mode & 0o777, 0o600);
    assert.equal((await connection.status(false)).settings, null);
    await assert.rejects(connection.runtime(), /找不到 Pi/);
  } finally {
    await connection.close();
    await rm(directory, { recursive: true, force: true });
  }
});
