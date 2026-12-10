#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { chmodSync, copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

function parseArgs(argv) {
  const opts = {
    device: 'iPhone Duo',
    deviceExplicit: false,
    scheme: 'FridayPersonal',
    configuration: 'Debug',
    listOnly: false,
    dryRun: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--list') opts.listOnly = true;
    else if (arg === '--dry-run') opts.dryRun = true;
    else if (arg === '--device' && argv[i + 1]) { opts.device = argv[++i]; opts.deviceExplicit = true; }
    else if (arg === '--scheme' && argv[i + 1]) opts.scheme = argv[++i];
    else if (arg === '--configuration' && argv[i + 1]) opts.configuration = argv[++i];
    else if (arg === '-h' || arg === '--help') {
      console.log('Usage: install-ios.mjs [--list] [--dry-run] [--device <name-or-udid>] [--scheme FridayPersonal] [--configuration Debug|Release]');
      process.exit(0);
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  return opts;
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
  const exactName = devices.find(d => d.name.toLowerCase() === needle);
  if (exactName) return exactName;
  const matches = devices.filter(d => d.name.toLowerCase().includes(needle));
  if (matches.length === 1) return matches[0];
  if (matches.length > 1) {
    throw new Error(`Multiple devices matched "${query}": ${matches.map(m => m.name).join(', ')}`);
  }
  return null;
}

const opts = parseArgs(process.argv.slice(2));
const repoRoot = git(['rev-parse', '--show-toplevel'], process.cwd());
const devices = listPhysicalDevices();

if (opts.listOnly) {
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

if (opts.scheme === 'FridayPersonal') {
  const configState = ensureLocalSigningConfig(repoRoot);
  if (configState === 'missing') {
    console.error('Missing apps/ios/FridayPersonal.local.xcconfig in this worktree and all sibling worktrees.');
    console.error('Configure DEVELOPMENT_TEAM and FRIDAY_BUNDLE_PREFIX per README.md, then retry.');
    process.exit(1);
  }
  if (configState === 'copied') {
    console.log('Synced local signing config (apps/ios/FridayPersonal.local.xcconfig, mode 0600) from sibling worktree.');
  }
}

const derivedPath = join(repoRoot, 'dist', 'ios-derived');
const projectPath = join(repoRoot, 'apps', 'ios', 'Friday.xcodeproj');
const appPath = join(derivedPath, 'Build', 'Products', `${opts.configuration}-iphoneos`, `${opts.scheme}.app`);

console.log(`Target: ${targetDevice.name} (${targetDevice.model}) | Scheme: ${opts.scheme} | Config: ${opts.configuration}`);

if (opts.dryRun) {
  console.log('[dry-run] Would run xcodebuild and devicectl install.');
  process.exit(0);
}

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
