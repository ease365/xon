import { componentKeys, componentAsset } from './component-catalog.mjs';

const identifier = '(?:0|[1-9][0-9]*)';
const versionPattern = new RegExp(`^(${identifier})\\.(${identifier})\\.(${identifier})(?:-([0-9A-Za-z-]+(?:\\.[0-9A-Za-z-]+)*))?$`);

export function releaseVersion(value) {
  const version = typeof value === 'string' ? value.replace(/^v/, '') : '';
  const match = versionPattern.exec(version);
  if (!match || match[4]?.split('.').some(part => /^0[0-9]+$/.test(part))) {
    throw new Error('版本号无效，请使用 v0.0.1、v0.0.1-alpha.1 或不带 v 的同类格式。');
  }
  return { version, tag: `v${version}`, prerelease: Boolean(match[4]), parts: match.slice(1, 4), identifiers: match[4]?.split('.') ?? [] };
}

function compareNumber(a, b) {
  return a.length - b.length || (a > b ? 1 : a < b ? -1 : 0);
}

export function compareVersions(a, b) {
  const left = releaseVersion(a), right = releaseVersion(b);
  for (let index = 0; index < 3; index++) {
    const difference = compareNumber(left.parts[index], right.parts[index]);
    if (difference) return difference;
  }
  if (left.prerelease !== right.prerelease) return left.prerelease ? -1 : 1;
  for (let index = 0; index < Math.max(left.identifiers.length, right.identifiers.length); index++) {
    const x = left.identifiers[index], y = right.identifiers[index];
    if (x === undefined || y === undefined) return x === y ? 0 : x === undefined ? -1 : 1;
    if (x === y) continue;
    const numericX = /^[0-9]+$/.test(x), numericY = /^[0-9]+$/.test(y);
    if (numericX && numericY) return compareNumber(x, y);
    if (numericX !== numericY) return numericX ? -1 : 1;
    return x > y ? 1 : -1;
  }
  return 0;
}

export function androidBuildNumber(pubspec, runNumber) {
  const base = Number(/^version:\s*[^\s+]+\+([0-9]+)\s*$/m.exec(pubspec)?.[1]);
  const run = Number(runNumber), result = base + run;
  if (!Number.isSafeInteger(base) || base < 1 || !Number.isSafeInteger(run) || run < 1 || result > 2100000000) {
    throw new Error('Android 构建号无效，需要 pubspec 中的正整数构建号及有效工作流运行编号。');
  }
  return result;
}

export const legacyReleaseAssets = [
  'xon-server-linux-x64.tar.gz', 'xon-server-linux-x64.tar.gz.sha256', 'install.sh',
  'xon-android-arm64.apk', 'xon-android-arm64.apk.sha256', 'xon-android-arm64.json',
  'xon-node-linux-x64.tar.gz', 'xon-node-linux-x64.tar.gz.sha256',
  'xon-voice-linux-x64.tar.gz', 'xon-voice-linux-x64.tar.gz.sha256',
];
export const releaseAssets = [
  ...legacyReleaseAssets.slice(0, 8),
  ...componentKeys.flatMap(key => [componentAsset(key), componentAsset(key) + '.sha256']),
  'xon-release.json', 'xon-release.json.sha256',
];
