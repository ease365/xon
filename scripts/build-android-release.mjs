import { mkdir, readdir, readFile, writeFile, cp, stat } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';
import { createHash, X509Certificate } from 'node:crypto';
import { releaseVersion } from './xon/release-version.mjs';

const source = fileURLToPath(new URL('../', import.meta.url));
export function signingEnvironment(env) {
  const names = ['XON_RELEASE_KEYSTORE', 'XON_RELEASE_STORE_PASSWORD', 'XON_RELEASE_KEY_ALIAS', 'XON_RELEASE_KEY_PASSWORD'];
  const missing = names.filter(name => !env[name]);
  if (missing.length) throw new Error(`缺少 Android 签名配置：${missing.join('、')}`);
}

export function verifyAndroidMetadata(badging, certificates, { version, buildNumber, certificateSha256 }) {
  const app = /^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'/m.exec(badging);
  if (!app || app[1] !== 'dev.xon.xon' || app[2] !== String(buildNumber) || app[3] !== version) {
    throw new Error('APK 包名或版本不符合发布计划。');
  }
  // Human-readable signer labels differ between Build Tools 36 and 37.
  // Hash the actual public certificates instead of parsing those labels.
  const blocks = [...certificates.matchAll(/-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/g)];
  if (!blocks.length) throw new Error('验签工具未输出 PEM 证书，无法核对 APK 签名。');
  let fingerprints;
  try {
    fingerprints = new Set(blocks.map(block => new X509Certificate(block[0]).fingerprint256.replaceAll(':', '')));
  } catch {
    throw new Error('验签工具输出的 APK 证书无法解析。');
  }
  if (fingerprints.size !== 1 || !fingerprints.has(certificateSha256)) throw new Error('APK 签名与指定密钥不一致。');
  if (!/^native-code: 'arm64-v8a'\s*$/m.test(badging)) throw new Error('APK 未包含预期的 ARM64 架构。');
  if (/^application-debuggable\s*$/m.test(badging)) throw new Error('发布 APK 不应启用调试。');
}

export async function buildAndroidRelease({ version: input, buildNumber, output = join(source, 'artifacts/release'), env = process.env }) {
  const { version } = releaseVersion(input);
  if (!Number.isSafeInteger(buildNumber) || buildNumber < 1 || buildNumber > 2100000000) throw new Error('Android 构建号无效。');
  signingEnvironment(env);
  if (!(await stat(env.XON_RELEASE_KEYSTORE)).isFile()) throw new Error('Android 签名文件无效。');
  const run = (binary, args, capture = false) => {
    const result = spawnSync(binary, args, { cwd: source, env, ...(capture ? { encoding: 'utf8' } : { stdio: 'inherit' }), maxBuffer: 8 * 1024 * 1024 });
    if (result.status !== 0) throw new Error(`Android 发布步骤失败：${binary.split('/').at(-1)}`);
    return result.stdout;
  };
  const commit = run('git', ['rev-parse', 'HEAD'], true).trim();
  const flutter = env.XON_FLUTTER_BIN ?? 'flutter';
  const toolsRoot = join(env.ANDROID_SDK_ROOT ?? env.ANDROID_HOME ?? '', 'build-tools');
  const versions = (await readdir(toolsRoot)).filter(name => /^[0-9]+\.[0-9]+\.[0-9]+$/.test(name))
    .sort((a, b) => a.localeCompare(b, 'en', { numeric: true }));
  if (!versions.length) throw new Error('未找到 Android SDK Build Tools。');
  const tools = join(toolsRoot, versions.at(-1));
  const keytool = env.JAVA_HOME ? join(env.JAVA_HOME, 'bin/keytool') : 'keytool';
  const certificate = spawnSync(keytool, ['-exportcert', '-alias', env.XON_RELEASE_KEY_ALIAS,
    '-keystore', env.XON_RELEASE_KEYSTORE, '-storepass:env', 'XON_RELEASE_STORE_PASSWORD'], { env });
  if (certificate.status !== 0) throw new Error('无法读取指定的 Android 签名证书。');
  const certificateSha256 = new X509Certificate(certificate.stdout).fingerprint256.replaceAll(':', '');
  const lock = await readFile(join(source, 'mobile/pubspec.lock'));
  // Flutter 3.47 regenerates the release plugin registrant only when pub is enabled.
  // Keep the previously enforced lockfile unchanged while excluding integration_test from Release.
  const build = spawnSync(flutter, ['build', 'apk', '--release', '--target-platform', 'android-arm64', '--split-per-abi',
    '--android-project-arg=force-version-code-ignoring-abi=true',
    '--target', 'lib/main.dart', '--build-name', version, '--build-number', String(buildNumber)],
  { cwd: join(source, 'mobile'), env, stdio: 'inherit' });
  if (build.status !== 0) throw new Error('Flutter Release APK 构建失败。');
  if (!lock.equals(await readFile(join(source, 'mobile/pubspec.lock')))) throw new Error('发布构建改变了 Flutter 锁文件，拒绝发布。');
  const apk = join(source, 'mobile/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk');
  const badging = run(join(tools, 'aapt'), ['dump', 'badging', apk], true);
  const certificates = run(join(tools, 'apksigner'), ['verify', '--verbose', '--print-certs-pem', apk], true);
  verifyAndroidMetadata(badging, certificates, { version, buildNumber, certificateSha256 });
  await mkdir(output, { recursive: true });
  const name = 'xon-android-arm64.apk';
  await cp(apk, join(output, name));
  const digest = createHash('sha256').update(await readFile(apk)).digest('hex');
  await writeFile(join(output, `${name}.sha256`), `${digest}  ${name}\n`);
  await writeFile(join(output, 'xon-android-arm64.json'), JSON.stringify({
    format: 1, version, buildNumber, sourceCommit: commit, applicationId: 'dev.xon.xon', certificateSha256,
  }, null, 2) + '\n');
  console.log(`Android APK 已构建并核对版本、ARM64 架构及签名：${version} (${buildNumber})。`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const values = {};
    for (let index = 2; index < process.argv.length; index += 2) {
      if (!['--version', '--build-number', '--output'].includes(process.argv[index]) || !process.argv[index + 1]) throw new Error('用法：node scripts/build-android-release.mjs --version VERSION --build-number NUMBER [--output DIR]');
      values[process.argv[index]] = process.argv[index + 1];
    }
    await buildAndroidRelease({ version: values['--version'], buildNumber: Number(values['--build-number']),
      ...(values['--output'] ? { output: resolve(values['--output']) } : {}) });
  } catch (error) { console.error(error.message); process.exitCode = 1; }
}
