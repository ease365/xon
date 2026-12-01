import { readFile, appendFile } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import { githubReleaseApi, findRelease } from './github-release-api.mjs';
import { releaseVersion, androidBuildNumber, releaseAssets } from './xon/release-version.mjs';
import { componentKeys, componentAsset, componentPlan, requiredComponents, voiceComponents } from './xon/component-catalog.mjs';

export async function prepareRelease(options) {
  const { event, ref, sha, signingReady, pubspec, runNumber } = options;
  if (!/^[0-9a-f]{40}$/.test(sha ?? '')) throw new Error('发布提交无效。');
  if (!signingReady) throw new Error('请先配置 Android 签名 Secrets：ANDROID_KEYSTORE_BASE64、ANDROID_STORE_PASSWORD、ANDROID_KEY_ALIAS、ANDROID_KEY_PASSWORD。');
  if (event === 'workflow_dispatch' ? ref !== 'refs/heads/main' : event !== 'push' || !ref?.startsWith('refs/tags/v')) {
    throw new Error('手动发布请选择 main；标签发布需使用 vX.Y.Z 或 vX.Y.Z-alpha.1。');
  }
  const version = releaseVersion(event === 'workflow_dispatch' ? options.version : ref.slice('refs/tags/'.length));
  const buildNumber = androidBuildNumber(pubspec, runNumber);
  const api = githubReleaseApi(options);
  const release = await findRelease(api, version.tag);
  if (release && !release.draft) throw new Error('该版本已经发布，请使用新的版本号。');
  const existing = await api(`/git/ref/tags/${version.tag}`, { optional: true });
  if (existing) {
    let object = existing.object;
    for (let depth = 0; object.type === 'tag' && depth < 8; depth++) object = (await api(`/git/tags/${object.sha}`)).object;
    if (object.type !== 'commit' || object.sha !== sha) throw new Error('同名标签已指向其他提交，拒绝移动标签。');
  } else {
    if (event !== 'workflow_dispatch') throw new Error('远端版本标签不存在。');
    await api('/git/refs', { method: 'POST', body: { ref: `refs/tags/${version.tag}`, sha } });
  }
  return { version: version.version, tag: version.tag, prerelease: version.prerelease, sha, buildNumber };
}

export async function validateReleaseAssets(directory, plan, repository) {
  const contents = new Map();
  for (const name of releaseAssets) contents.set(name, await readFile(join(directory, name)));
  for (const name of releaseAssets.filter(name => name.endsWith('.sha256')).map(name => name.slice(0, -7))) {
    const actual = createHash('sha256').update(contents.get(name)).digest('hex');
    if (contents.get(`${name}.sha256`).toString().trim() !== `${actual}  ${name}`) throw new Error(`安装包校验失败：${name}`);
  }
  const android = JSON.parse(contents.get('xon-android-arm64.json'));
  if (android.version !== plan.version || android.sourceCommit !== plan.sha || android.buildNumber !== plan.buildNumber ||
      android.applicationId !== 'dev.xon.xon' || !/^[0-9A-F]{64}$/.test(android.certificateSha256 ?? '')) {
    throw new Error('Android 版本、签名声明或构建提交不一致。');
  }
  const archive = spawnSync('tar', ['-xOf', join(directory, 'xon-server-linux-x64.tar.gz'), 'xon/release.json'], { encoding: 'utf8' });
  if (archive.status !== 0) throw new Error('服务端安装包缺少发布声明。');
  const server = JSON.parse(archive.stdout);
  if (server.version !== plan.version || server.sourceCommit !== plan.sha || server.repository !== repository || server.platform !== 'linux-x64') {
    throw new Error('服务端版本、仓库或构建提交不一致。');
  }
  if (server.format !== 3 || !isDeepStrictEqual(server.requiredComponents, requiredComponents) || !isDeepStrictEqual(server.voiceComponents, voiceComponents)) throw new Error('服务端安装包必须包含完整的逐项组件声明。');
  componentPlan(server, [...requiredComponents, ...voiceComponents]);
  for (const [key, asset] of ['node', ...componentKeys].map(key => [key, componentAsset(key)])) {
    if (server.components?.[key]?.asset !== asset || server.components[key].sha256 !== createHash('sha256').update(contents.get(asset)).digest('hex')) throw new Error('组件与服务端发布声明不一致。');
  }
  const { server: sidecarServer, ...sidecar } = JSON.parse(contents.get('xon-release.json'));
  if (!isDeepStrictEqual(sidecar, server) || sidecarServer?.asset !== 'xon-server-linux-x64.tar.gz' || sidecarServer.sha256 !== createHash('sha256').update(contents.get(sidecarServer.asset)).digest('hex')) throw new Error('发布清单与核心安装包不一致。');
  const installer = contents.get('install.sh').toString();
  if (installer.includes('__XON_REPOSITORY__') || !installer.split('\n').includes('repo=${XON_REPO:-' + repository + '}')) {
    throw new Error('安装脚本仓库不一致。');
  }
  return contents;
}

export async function createReleaseDraft(options) {
  const version = releaseVersion(options.tag);
  const plan = { ...options, ...version };
  const contents = await validateReleaseAssets(options.directory, plan, options.repository);
  const api = githubReleaseApi(options);
  let release = await findRelease(api, version.tag);
  if (release && !release.draft) throw new Error('该版本已公开发布，拒绝修改附件。');
  if (!release) {
    const install = `XON_REPO=${options.repository} ${version.prerelease ? `XON_VERSION=${version.version} ` : ''}sh`;
    release = await api('/releases', {
      method: 'POST', body: {
        tag_name: version.tag, target_commitish: options.sha, name: `Xon ${version.tag}`, draft: true,
        prerelease: version.prerelease,
        body: `Android 与 Linux x64 服务端统一发布。\n\n版本：${version.tag}\n提交：${options.sha}\n\n下载 xon-android-arm64.apk 安装手机 App。服务端安装命令（本草稿发布后可用）：\n\n\`\`\`sh\ncurl -fsSL https://raw.githubusercontent.com/${options.repository}/main/install.sh | ${install}\n\`\`\`\n\n首次交互安装后自动进入配置向导；升级保留配置且不重启服务。安装器按需准备 Node.js，连续语音运行库在 setup 中启用时下载。无交互终端时，安装后运行 xon setup。\n\n检查附件和安装验证结果后再发布。`,
      },
    });
  } else {
    release = await api(`/releases/${release.id}`, { method: 'PATCH', body: { prerelease: version.prerelease, target_commitish: options.sha } });
  }
  for (const [name, content] of contents) {
    // A user may publish a draft during a retry; never intentionally replace published assets.
    const current = await api(`/releases/${release.id}`);
    if (!current.draft) throw new Error('草稿已被发布，停止上传附件。');
    const existing = current.assets.find(asset => asset.name === name);
    const digest = `sha256:${createHash('sha256').update(content).digest('hex')}`;
    if (existing?.digest === digest && existing.state === 'uploaded') continue;
    if (existing) await api(`/releases/assets/${existing.id}`, { method: 'DELETE' });
    await api(`/releases/${release.id}/assets?name=${encodeURIComponent(name)}`, { method: 'POST', body: content, upload: true });
  }
  return { tag: version.tag, url: release.html_url };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const options = { repository: process.env.GITHUB_REPOSITORY, token: process.env.GH_TOKEN };
    if (process.argv[2] === 'prepare') {
      const commit = spawnSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' });
      const sha = commit.stdout.trim();
      if (commit.status !== 0 || sha !== process.env.GITHUB_SHA ||
          spawnSync('git', ['merge-base', '--is-ancestor', sha, 'origin/main']).status !== 0) {
        throw new Error('发布源码必须固定为本次事件中已合入 main 的提交。');
      }
      const plan = await prepareRelease({ ...options,
        event: process.env.GITHUB_EVENT_NAME, ref: process.env.GITHUB_REF, sha,
        version: process.env.INPUT_VERSION, signingReady: process.env.ANDROID_SIGNING_READY === 'true',
        pubspec: await readFile('mobile/pubspec.yaml', 'utf8'), runNumber: process.env.GITHUB_RUN_NUMBER,
      });
      await appendFile(process.env.GITHUB_OUTPUT, Object.entries(plan).map(([key, value]) => `${key}=${value}\n`).join(''));
      console.log(`已准备 ${plan.tag}，Android 构建号 ${plan.buildNumber}。`);
    } else if (process.argv[2] === 'draft') {
      const result = await createReleaseDraft({ ...options, tag: process.env.RELEASE_TAG, sha: process.env.RELEASE_SHA,
        buildNumber: Number(process.env.ANDROID_BUILD_NUMBER), directory: process.argv[3] ?? 'artifacts/release' });
      console.log(`Release 草稿已准备：${result.url}`);
    } else throw new Error('用法：node scripts/release.mjs prepare|draft [产物目录]');
  } catch (error) { console.error(error.message); process.exitCode = 1; }
}
