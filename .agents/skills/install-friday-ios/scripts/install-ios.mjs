#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { chmodSync, copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { runTestFlight } from './testflight.mjs';

const usage = `Usage: install-ios.mjs --build N [--version X.Y.Z] [--dry-run | --upload]
       install-ios.mjs --local [--device name-or-udid] [--scheme FridayPersonal] [--configuration Debug|Release] [--dry-run]
       install-ios.mjs --list
Default: archive for internal TestFlight testing only. Pass --upload to send the archive to Apple.
--local replaces the installed app, including a TestFlight copy with the same bundle ID.`;

function options() {
  const { values } = parseArgs({ options: {
    help: { type: 'boolean', short: 'h' },
    list: { type: 'boolean' },
    local: { type: 'boolean' },
    'dry-run': { type: 'boolean' },
    upload: { type: 'boolean' },
    build: { type: 'string' },
    version: { type: 'string' },
    device: { type: 'string' },
    scheme: { type: 'string' },
    configuration: { type: 'string' },
  } });
  if (values.help || !Object.keys(values).length) {
    console.log(usage);
    process.exit(0);
  }
  if (values.list && Object.keys(values).length !== 1) throw new Error('--list takes no other options.');
  if (!values.local && ['device', 'scheme', 'configuration'].some(key => key in values)) {
    throw new Error('Use --local explicitly for direct device installation.');
  }
  if (values.local && (values.upload || 'version' in values || 'build' in values)) {
    throw new Error('Do not mix local installation and TestFlight options.');
  }
  if ('device' in values && !values.device.trim()) throw new Error('Specify a device name or UDID.');
  if (values.upload && values['dry-run']) throw new Error('Choose --dry-run or --upload.');
  const version = values.version ?? '0.1.1';
  if (!values.local && !values.list && (!/^\d+\.\d+\.\d+$/.test(version) || !/^[1-9]\d*$/.test(values.build ?? ''))) {
    throw new Error('Specify --build N (a new positive integer) and optionally --version X.Y.Z.');
  }
  return {
    ...values,
    version,
    device: values.device ?? 'iPhone Duo',
    scheme: values.scheme ?? 'FridayPersonal',
    configuration: values.configuration ?? 'Debug',
    dryRun: values['dry-run'] ?? false,
  };
}

function git(args, cwd) {
  return execFileSync('git', args, { cwd, encoding: 'utf8' }).trim();
}

function listPhysicalDevices() {
  const dir = mkdtempSync(join(tmpdir(), 'friday-devicectl-'));
  const jsonPath = join(dir, 'devices.json');
  try {
    execFileSync('xcrun', ['devicectl', 'list', 'devices', '--json-output', jsonPath], { stdio: 'ignore' });
    const parsed = JSON.parse(readFileSync(jsonPath, 'utf8'));
    const devices = parsed?.result?.devices ?? [];
    return devices
      .filter(d =>
        d?.hardwareProperties?.platform === 'iOS' &&
        d?.hardwareProperties?.reality === 'physical' &&
        d?.connectionProperties?.pairingState === 'paired' &&
        d?.connectionProperties?.tunnelState !== 'unavailable' &&
        d?.hardwareProperties?.udid
      )
      .map(d => ({
        name: d.deviceProperties?.name ?? 'Unknown iPhone',
        udid: d.hardwareProperties.udid,
        model: d.hardwareProperties?.productType ?? '',
        tunnelState: d.connectionProperties?.tunnelState ?? '',
      }));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function ensureLocalSigningConfig(repoRoot) {
  const relPath = join('apps', 'ios', 'FridayPersonal.local.xcconfig');
  const target = join(repoRoot, relPath);
  if (existsSync(target)) return 'existing';

  const worktreeOut = git(['worktree', 'list', '--porcelain'], repoRoot);
  const worktrees = worktreeOut
    .split('\n')
    .filter(line => line.startsWith('worktree '))
    .map(line => line.slice('worktree '.length).trim());

  for (const wt of worktrees) {
    const candidate = join(wt, relPath);
    if (candidate !== target && existsSync(candidate)) {
      copyFileSync(candidate, target);
      chmodSync(target, 0o600);
      return 'copied';
    }
  }
  return 'missing';
}

function selectDevice(devices, query) {
  const needle = query.trim().toLowerCase();
  const exactUdid = devices.find(d => d.udid.toLowerCase() === needle);
  if (exactUdid) return exactUdid;
  const exactNames = devices.filter(d => d.name.toLowerCase() === needle);
  const matches = exactNames.length ? exactNames : devices.filter(d => d.name.toLowerCase().includes(needle));
  if (matches.length === 1) return matches[0];
  if (matches.length > 1) {
    throw new Error(`Multiple devices matched "${query}": ${matches.map(m => m.name).join(', ')}`);
  }
  return null;
}

function requireSigning(repoRoot) {
  if (ensureLocalSigningConfig(repoRoot) === 'missing') {
    throw new Error('Missing apps/ios/FridayPersonal.local.xcconfig. See README.md for signing setup.');
  }
}

try {
  const opts = options();
  const repoRoot = git(['rev-parse', '--show-toplevel'], process.cwd());
  if (opts.local || opts.list) {
    runLocal(repoRoot, opts);
  } else {
    if (!opts.dryRun) requireSigning(repoRoot);
    runTestFlight(repoRoot, opts);
  }
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}

function runLocal(repoRoot, opts) {
  const devices = listPhysicalDevices();
  if (opts.list) {
    if (devices.length === 0) {
      console.log('No available paired physical iPhones found.');
      process.exit(1);
    }
    for (const d of devices) {
      console.log(`- ${d.name} (${d.model})`);
    }
    process.exit(0);
  }

  if (devices.length === 0) {
    console.error('No available paired physical iPhones found. Unlock your iPhone and connect it via cable or local network.');
    process.exit(1);
  }

  const targetDevice = selectDevice(devices, opts.device);
  if (!targetDevice) {
    console.error(`Target device "${opts.device}" is not currently available.`);
    console.error('Available physical iPhones:');
    for (const d of devices) console.error(`  - ${d.name} (${d.model})`);
    process.exit(2);
  }

  const derivedPath = join(repoRoot, 'dist', 'ios-derived');
  const projectPath = join(repoRoot, 'apps', 'ios', 'Friday.xcodeproj');
  const appPath = join(derivedPath, 'Build', 'Products', `${opts.configuration}-iphoneos`, `${opts.scheme}.app`);

  console.log(`Target: ${targetDevice.name} (${targetDevice.model}) | Scheme: ${opts.scheme} | Config: ${opts.configuration}`);

  if (opts.dryRun) {
    console.log('[dry-run] Would run xcodebuild and devicectl install.');
    process.exit(0);
  }

  if (opts.scheme === 'FridayPersonal') requireSigning(repoRoot);

  execFileSync(
    'xcodebuild',
    [
      '-project', projectPath,
      '-scheme', opts.scheme,
      '-configuration', opts.configuration,
      '-destination', `id=${targetDevice.udid}`,
      '-derivedDataPath', derivedPath,
      '-allowProvisioningUpdates',
      'build',
    ],
    { cwd: repoRoot, stdio: 'inherit' },
  );

  execFileSync(
    'xcrun',
    ['devicectl', 'device', 'install', 'app', '--device', targetDevice.udid, appPath],
    { cwd: repoRoot, stdio: 'inherit' },
  );

  console.log(`Installed ${opts.scheme} (${opts.configuration}) to ${targetDevice.name}.`);
}
