import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { createHash, X509Certificate } from 'node:crypto';
import { releaseVersion, compareVersions, androidBuildNumber, releaseAssets, officialRepository } from './xon/release-version.mjs';
import { signingEnvironment, verifyAndroidMetadata } from './build-android-release.mjs';
import { prepareRelease, createReleaseDraft, validateReleaseAssets } from './release.mjs';

// Public fixture certificate only; no private key is stored in the repository.
const signingCertificate = `-----BEGIN CERTIFICATE-----
MIIC8jCCAdqgAwIBAgIJAOIiUhrhNbdtMA0GCSqGSIb3DQEBCwUAMCcxJTAjBgNV
BAMTHFhvbiBpc29sYXRlZCByZWxlYXNlIGZpeHR1cmUwHhcNMjYxMTI4MTIwNzU3
WhcNMjYxMTMwMTIwNzU3WjAnMSUwIwYDVQQDExxYb24gaXNvbGF0ZWQgcmVsZWFz
ZSBmaXh0dXJlMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEArcI9bohM
ZYwb5hKHY9Ea0wSvO+IlBXqnokE4Mw+2WcYEqCv9mWSjqIarcwm2XkGRmq5Vb/dR
BATFMb7nefIKVQgLfaNScXccbys3vv0KJGejwdtARsjj1dgLKPk601f5PLUnSXcS
JB2degPGt/yi/9uKqYhnvgzdV7jAwLUGarx9XUBMGgYORGCiNVoZVHOp3lsNneDj
sFoNZhlATSLkh6xQtLUvUpaV5kFCYNwEAan/Tsy1mDxxPZqh2FqUHL9Hxn6w5XG1
xfp0QIBC4wpHIr6Kp4pg9PhOpZMtaDaJf1oCb2S5etNuFYjo3+TQ54WgYhV0Na3+
ofYlCaZlXjxbMwIDAQABoyEwHzAdBgNVHQ4EFgQUOSDo6by5yjabK0SG3XrPnzcj
EHUwDQYJKoZIhvcNAQELBQADggEBACQFxJaUbXtknhoeeVlgzn/5UgnyNWegcyVm
h3MIsbH1/3AGNf78fHXDgVsvYfgbzxnYS7UBx2+tGIRNHbc299STkY+83h/KEpmx
Y3omCRpqwSGdZJ4mIWiMhJWZls6w3FbHoJROPTZYFfp7O7Svx/E7G/p5B6VMWgjA
1q9LTNrQRVzDRBfh3gfnAE3EdUZY6qzA3OII8VGu7Kmz3Bjtp+1yYHPQC8ikZDVc
RZW/b37Us/nR4mfdqIIEc0p6+SmgSYRCMj0bi89nNNfT533m1oGYdmDa02Ie6JSq
6qWbf0vDllFLUZzrC2/xOJNw/0JtCvosVcXyVd8XlJJkl1iA3uE=
-----END CERTIFICATE-----`;
const signingFingerprint = new X509Certificate(signingCertificate).fingerprint256.replaceAll(':', '');

const sha = '1'.repeat(40);
function apiFixture(repository = 'example/xon') {
  const state = { calls: [], tag: null, release: null, uploadNames: [], refs: [] };
  const options = {
    repository, token: 'fixture-token',
    async request(url, { method, body }) {
      const path = new URL(url).pathname.replace(`/repos/${repository}`, '');
      const input = body && !Buffer.isBuffer(body) ? JSON.parse(body) : body;
      state.calls.push({ method, path, input });
      const json = value => new Response(JSON.stringify(value));
      if (method === 'GET' && path === '/releases') return json(state.release ? [{ tag_name: plan.tag, ...state.release }] : []);
      if (method === 'GET' && path.startsWith('/git/ref/tags/')) return state.tag ? json(state.tag) : new Response('', { status: 404 });
      if (method === 'POST' && path === '/git/refs') { state.refs.push(input); return json({}); }
      if (method === 'POST' && path === '/releases') {
        state.release = { id: 5, html_url: `https://github.com/${repository}/releases/tag/v0.0.1-alpha.1`, assets: [], ...input };
        return json(state.release);
      }
      if (path === '/releases/5') {
        if (method === 'PATCH') Object.assign(state.release, input);
        return json(state.release);
      }
      if (path === '/releases/5/assets') {
        assert.equal(new URL(url).hostname, 'uploads.github.com');
        assert.ok(Buffer.isBuffer(body));
        const name = new URL(url).searchParams.get('name'); state.uploadNames.push(name);
        state.release.assets.push({ id: state.uploadNames.length, name, state: 'uploaded', digest: `sha256:${createHash('sha256').update(body).digest('hex')}` });
        return json({});
      }
      throw new Error(`Unexpected request: ${method} ${path}`);
    },
  };
  return { state, options };
}

const plan = { tag: 'v0.0.1-alpha.1', version: '0.0.1-alpha.1', sha, buildNumber: 77 };
async function artifacts(t, repository = 'example/xon') {
  const root = await mkdtemp(join(tmpdir(), 'xon unified release '));
  t.after(() => rm(root, { recursive: true, force: true }));
  await mkdir(join(root, 'xon'));
  const locked = name => ({ path: 'node_modules/' + name, name, version: '1.0.0',
    url: `https://registry.npmjs.org/${name}/-/${name.split('/').at(-1)}-1.0.0.tgz`,
    integrity: 'sha512-' + Buffer.alloc(64).toString('base64') });
  const helper = Buffer.from('isolated installer helper');
  const installer = { asset: 'xon-installer.tar.gz', sha256: createHash('sha256').update(helper).digest('hex') };
  await writeFile(join(root, installer.asset), helper);
  await writeFile(join(root, installer.asset + '.sha256'), `${installer.sha256}  ${installer.asset}\n`);
  const manifest = { format: 4, dependencies: { base: [locked('fastify')], voice: [locked('onnxruntime-node')] },
    installer, version: plan.version, sourceCommit: sha, repository, platform: 'linux-x64' };
  await writeFile(join(root, 'xon/release.json'), JSON.stringify(manifest));
  assert.equal(spawnSync('tar', ['-czf', join(root, releaseAssets[0]), '-C', root, 'xon']).status, 0);
  await writeFile(join(root, 'xon-android-arm64.apk'), 'fixture apk');
  for (const name of ['xon-server-linux-x64.tar.gz', 'xon-android-arm64.apk']) {
    const digest = createHash('sha256').update(await readFile(join(root, name))).digest('hex');
    await writeFile(join(root, `${name}.sha256`), `${digest}  ${name}\n`);
  }
  const sidecar=JSON.stringify({format:manifest.format,version:manifest.version,repository:manifest.repository,platform:manifest.platform,dependencies:manifest.dependencies,installer,server:{asset:'xon-server-linux-x64.tar.gz',sha256:createHash('sha256').update(await readFile(join(root,'xon-server-linux-x64.tar.gz'))).digest('hex')}});
  await writeFile(join(root,'xon-install.json'),sidecar);
  await writeFile(join(root,'xon-install.json.sha256'),`${createHash('sha256').update(sidecar).digest('hex')}  xon-install.json\n`);
  await writeFile(join(root, 'install.sh'), '#!/bin/sh\nrepo=${XON_REPO:-' + repository + '}\n');
  await writeFile(join(root, 'xon-android-arm64.json'), JSON.stringify({ version: plan.version, sourceCommit: sha, buildNumber: 77, applicationId: 'dev.xon.xon', certificateSha256: 'A'.repeat(64) }));
  return root;
}

test('unified versions follow SemVer prerelease ordering and Android build codes never reset with the public version', () => {
  assert.equal(releaseVersion('v0.0.1-alpha.1').version, '0.0.1-alpha.1');
  for (const invalid of ['server-v0.1.0', 'v01.0.0', '0.0.1-alpha.01', 'v1.2', '1.0.0+meta', '1.0.0-']) assert.throws(() => releaseVersion(invalid));
  const order = ['v0.0.1-alpha.1', 'v0.0.1-alpha.2', 'v0.0.1-alpha.10', 'v0.0.1-beta.1', 'v0.0.1-rc.1', 'v0.0.1', 'v0.1.0', 'v1.0.0'];
  assert.deepEqual([...order].reverse().sort(compareVersions), order);
  assert.equal(androidBuildNumber('version: 0.4.23+76\n', 1), 77);
  assert.equal(androidBuildNumber('version: 0.4.23+76\n', 2), 78);
  assert.throws(() => androidBuildNumber('version: 0.4.23+76', 0));
});

test('manual release locks main to a SHA, creates a v tag, and recognizes the Alpha label', async () => {
  const { state, options } = apiFixture();
  const result = await prepareRelease({ ...options, event: 'workflow_dispatch', ref: 'refs/heads/main', sha,
    version: plan.tag, signingReady: true, pubspec: 'version: 0.4.23+76\n', runNumber: 1 });
  assert.deepEqual(result, { ...plan, prerelease: true });
  assert.deepEqual(state.refs, [{ ref: 'refs/tags/v0.0.1-alpha.1', sha }]);
});

test('missing signing, other branches, published versions and moved tags cannot create or overwrite tags', async () => {
  const cases = [
    { changes: { signingReady: false } },
    { changes: { ref: 'refs/heads/feature' } },
    { changes: {}, release: { draft: false } },
    { changes: {}, tag: { object: { type: 'commit', sha: '2'.repeat(40) } } },
  ];
  for (const item of cases) {
    const { state, options } = apiFixture(); state.release = item.release; state.tag = item.tag;
    await assert.rejects(prepareRelease({ ...options, event: 'workflow_dispatch', ref: 'refs/heads/main', sha,
      version: plan.tag, signingReady: true, pubspec: 'version: 0.4.23+76', runNumber: 1, ...item.changes }));
    assert.equal(state.refs.length, 0);
  }
});

test('draft contains both packages, is marked prerelease and repeated uploads do not replace matching assets', async t => {
  const directory = await artifacts(t);
  const { state, options } = apiFixture();
  await createReleaseDraft({ ...options, ...plan, directory });
  assert.equal(state.release.draft, true); assert.equal(state.release.prerelease, true);
  assert.ok(state.release.body.includes('curl -fsSL https://raw.githubusercontent.com/example/xon/main/install.sh | XON_REPO=example/xon XON_VERSION=0.0.1-alpha.1 sh'));
  assert.deepEqual(state.uploadNames, releaseAssets);
  await createReleaseDraft({ ...options, ...plan, directory });
  assert.equal(state.uploadNames.length, releaseAssets.length);
  state.release.draft = false;
  await assert.rejects(createReleaseDraft({ ...options, ...plan, directory }), /已公开发布/);
});

test('official release commands use the default repository', async t => {
  const directory = await artifacts(t, officialRepository);
  const { state, options } = apiFixture(officialRepository);
  await createReleaseDraft({ ...options, ...plan, directory });
  assert.ok(state.release.body.includes('curl -fsSL https://raw.githubusercontent.com/ease365/xon/main/install.sh | XON_VERSION=0.0.1-alpha.1 sh'));
  assert.doesNotMatch(state.release.body, /XON_REPO=/);
});

test('mismatched package hashes and source commits cannot reach GitHub release creation', async t => {
  const directory = await artifacts(t);
  const { state, options } = apiFixture();
  const metadata = join(directory, 'xon-android-arm64.json');
  const original = await readFile(metadata, 'utf8');
  await writeFile(metadata, original.replace(sha, '2'.repeat(40)));
  await assert.rejects(createReleaseDraft({ ...options, ...plan, directory }), /构建提交不一致/);
  assert.equal(state.calls.length, 0);
  await writeFile(metadata, original);
  await writeFile(join(directory, 'xon-android-arm64.apk'), 'modified');
  await assert.rejects(validateReleaseAssets(directory, plan, options.repository), /校验失败/);
});

test('a separately checksummed download plan must still match the core release and its archive', async t => {
  const directory = await artifacts(t);
  const sidecar = JSON.parse(await readFile(join(directory, 'xon-install.json'), 'utf8'));
  for (const altered of [
    { ...sidecar, repository: 'different/repo' },
    { ...sidecar, server: { ...sidecar.server, sha256: '0'.repeat(64) } },
    { ...sidecar, dependencies: { ...sidecar.dependencies, base: [] } },
    { ...sidecar, installer: { ...sidecar.installer, sha256: '0'.repeat(64) } },
  ]) {
    const data = JSON.stringify(altered);
    await writeFile(join(directory, 'xon-install.json'), data);
    await writeFile(join(directory, 'xon-install.json.sha256'), `${createHash('sha256').update(data).digest('hex')}  xon-install.json\n`);
    await assert.rejects(validateReleaseAssets(directory, plan, 'example/xon'), /发布清单与核心安装包不一致/);
  }
});

test('APK metadata verification checks the actual identity, version, ABI and signing certificate', () => {
  const metadata = { version: plan.version, buildNumber: 77, certificateSha256: signingFingerprint };
  const badging = `package: name='dev.xon.xon' versionCode='77' versionName='${plan.version}'\nnative-code: 'arm64-v8a'\n`;
  const certificates = `Signer #1 certificate SHA-256 digest: ${signingFingerprint.toLowerCase()}\n${signingCertificate}\n`;
  verifyAndroidMetadata(badging, certificates, metadata);
  assert.throws(() => verifyAndroidMetadata(badging.replace("'77'", "'1'"), certificates, metadata));
  assert.throws(() => verifyAndroidMetadata(badging, certificates, { ...metadata, certificateSha256: '0'.repeat(64) }), /签名与指定密钥不一致/);
  assert.throws(() => verifyAndroidMetadata(badging.replace('arm64-v8a', 'x86_64'), certificates, metadata));
  assert.throws(() => verifyAndroidMetadata(badging + 'application-debuggable\n', certificates, metadata));
  assert.throws(() => signingEnvironment({}), /缺少 Android 签名配置/);
});

test('APK certificate verification accepts Build Tools 36/37 labels, CRLF and repeated certificates across schemes', () => {
  const metadata = { version: plan.version, buildNumber: 77, certificateSha256: signingFingerprint };
  const badging = `package: name='dev.xon.xon' versionCode='77' versionName='${plan.version}'\nnative-code: 'arm64-v8a'\n`;
  for (const label of ['Signer #1', 'V2 Signer:', 'V3 Signer:']) {
    const output = `${label} certificate SHA-256 digest: ${signingFingerprint.toLowerCase()}\n${signingCertificate}\n`;
    verifyAndroidMetadata(badging, output, metadata);
    verifyAndroidMetadata(badging, output.replaceAll('\n', '\r\n'), metadata);
  }
  verifyAndroidMetadata(badging, signingCertificate + '\n' + signingCertificate, metadata);
  assert.throws(() => verifyAndroidMetadata(badging, `V2 Signer: certificate SHA-256 digest: ${signingFingerprint}\n`, metadata), /未输出 PEM/);
  assert.throws(() => verifyAndroidMetadata(badging, '-----BEGIN CERTIFICATE-----\ninvalid\n-----END CERTIFICATE-----', metadata), /证书无法解析/);
});
