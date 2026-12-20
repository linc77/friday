import { execFileSync } from 'node:child_process';
import { closeSync, mkdirSync, mkdtempSync, openSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

function readPlist(path) {
  return JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', path]));
}

function writePlist(path, value) {
  execFileSync('plutil', ['-convert', 'xml1', '-o', path, '-'], { input: JSON.stringify(value) });
}

function xcode(root, output, step, args) {
  const log = join(output, step + '.log');
  const fd = openSync(log, 'wx', 0o600);
  try {
    execFileSync('xcodebuild', args, { cwd: root, stdio: ['ignore', fd, fd] });
  } catch {
    const hint = step === 'upload' ? ' Check Build Uploads in App Store Connect before retrying.' : '';
    throw new Error(`Xcode ${step} did not complete. See ${log}.${hint}`);
  } finally {
    closeSync(fd);
  }
}

export function runTestFlight(root, { version, build, upload, dryRun }) {
  const ios = join(root, 'apps', 'ios');
  const info = readPlist(join(ios, 'Friday', 'Info-personal.plist'));
  console.log(`FridayPersonal ${version} (${build}) · Release · ${upload ? 'TestFlight Internal Only' : 'archive only'}`);
  if (dryRun) {
    console.log('[dry-run] No signing, archive, upload or device installation.');
    return;
  }

  const config = readFileSync(join(ios, 'FridayPersonal.local.xcconfig'), 'utf8');
  const teamID = config.match(/^\s*DEVELOPMENT_TEAM\s*=\s*([A-Z0-9]+)\s*(?:\/\/.*)?$/m)?.[1];
  const prefix = config.match(/^\s*FRIDAY_BUNDLE_PREFIX\s*=\s*([\w.-]+)\s*(?:\/\/.*)?$/m)?.[1];
  if (!teamID || !prefix) throw new Error('Check DEVELOPMENT_TEAM and FRIDAY_BUNDLE_PREFIX in the local xcconfig.');

  const dist = join(root, 'dist');
  mkdirSync(dist, { recursive: true });
  const output = mkdtempSync(join(dist, `testflight-${version}-${build}-`));
  const archive = join(output, 'FridayPersonal.xcarchive');
  const input = join(output, 'Info-personal.plist');
  // Keep release metadata separate from the local Debug installation.
  info.CFBundleShortVersionString = '$(MARKETING_VERSION)';
  info.CFBundleVersion = '$(CURRENT_PROJECT_VERSION)';
  info['UISupportedInterfaceOrientations~ipad'] ??= [...new Set([
    ...info.UISupportedInterfaceOrientations, 'UIInterfaceOrientationPortraitUpsideDown',
  ])];
  info.NSHealthUpdateUsageDescription ??= 'Friday 仅读取你授权的健康数据，用于生成每日健康摘要。本版本不会向“健康”写入或修改数据。';
  info.ITSAppUsesNonExemptEncryption ??= false;
  writePlist(input, info);

  console.log('Archiving in', output);
  xcode(root, output, 'archive', [
    '-project', join(ios, 'Friday.xcodeproj'), '-scheme', 'FridayPersonal',
    '-configuration', 'Release', '-destination', 'generic/platform=iOS',
    '-derivedDataPath', join(dist, 'ios-derived'), '-archivePath', archive,
    '-skipPackageUpdates', '-disableAutomaticPackageResolution', '-allowProvisioningUpdates',
    `INFOPLIST_FILE=${input}`, 'DEBUG_INFORMATION_FORMAT=dwarf-with-dsym',
    `MARKETING_VERSION=${version}`, `CURRENT_PROJECT_VERSION=${build}`, 'archive',
  ]);
  const app = join(archive, 'Products', 'Applications', 'FridayPersonal.app');
  execFileSync('codesign', ['--verify', '--deep', '--strict', app]);
  const built = readPlist(join(app, 'Info.plist'));
  const signedTeam = execFileSync('plutil', [
    '-extract', 'ApplicationProperties.Team', 'raw', '-o', '-', join(archive, 'Info.plist'),
  ], { encoding: 'utf8' }).trim();
  if (built.CFBundleIdentifier !== prefix + '.standalone' || signedTeam !== teamID ||
      built.CFBundleShortVersionString !== version || built.CFBundleVersion !== build ||
      !built.NSHealthShareUsageDescription || !built.NSHealthUpdateUsageDescription) {
    throw new Error('Unexpected archive identity, version or HealthKit usage descriptions. Upload stopped.');
  }
  console.log('Verified', archive);
  if (!upload) return;

  const options = join(output, 'ExportOptions.plist');
  writePlist(options, {
    method: 'app-store-connect', destination: 'upload', teamID, signingStyle: 'automatic',
    testFlightInternalTestingOnly: true, manageAppVersionAndBuildNumber: false, uploadSymbols: true,
  });
  console.log('Uploading for internal testing…');
  xcode(root, output, 'upload', [
    '-exportArchive', '-archivePath', archive, '-exportOptionsPlist', options,
    '-exportPath', join(output, 'upload'), '-allowProvisioningUpdates',
  ]);
  console.log(`Uploaded ${version} (${build}). Verify processing and Friday Internal distribution in App Store Connect.`);
}
