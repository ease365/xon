import { mkdir, readFile, writeFile, lstat, readlink, readdir, cp, rename, symlink, rm, chmod } from 'node:fs/promises';
import { join, dirname, resolve, relative, isAbsolute } from 'node:path';
import { homedir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import { openSync, closeSync } from 'node:fs';
import { ReadStream } from 'node:tty';
import { optionalJson, configFile, hasVoiceConfiguration } from './xon/environment.mjs';
import { runningDataDirectory } from './xon/service-instance.mjs';
import { requireIdle, requireDatabaseVersion } from './xon/service-state.mjs';
import { configureShellPath, shellQuote } from './xon/shell-path.mjs';
import { installerPlan, releaseVersion } from './xon/release-version.mjs';
import { ensureVoiceComponent, ensureReleaseComponents } from './xon/components.mjs';
import { sameTree } from './xon/same-tree.mjs';
import { ensureUpstreamDependencies } from './xon/upstream-dependencies.mjs';
import { installMessage, installRule } from './xon/install-output.mjs';
import { SetupCancelled, terminalUI } from './xon/terminal-ui.mjs';

async function offerUpgradeRestart(current, destination, launcher) {
  const later = () => installMessage('✓ 升级完成，保留现有配置；服务未重启。任务结束后可运行 xon restart 启用新版。');
  if (!process.stdout.isTTY) return later();

  let input;
  let ui;
  try {
    const path = configFile();
    const config = await optionalJson(path);
    if (!config) return later();
    const runningDirectory = await runningDataDirectory(path);
    if (!runningDirectory) return later();
    await requireIdle(config, runningDirectory);

    input = new ReadStream(openSync('/dev/tty', 'r+'));
    ui = terminalUI({ input });
    ui.line('重启会中断正在执行的任务。有活动任务或待确认操作时，Xon 会拒绝重启。');
    const action = await ui.select('现在重启电脑端服务以启用新版？', [
      { value: 'later', label: '稍后重启' },
      { value: 'restart', label: '现在重启' },
    ]);
    if (action !== 'restart') return later();
    if (await readlink(current) !== destination || await runningDataDirectory(path) !== runningDirectory) {
      installMessage('! 已安装版本或服务状态发生变化，已取消本次重启。');
      return later();
    }

    const result = spawnSync(launcher, ['restart'], { stdio: 'inherit' });
    if (result.status === 0) installMessage('✓ 服务已重启，新版已启用。');
    else installMessage('! 新版已安装，重启未完成。请运行 xon status 查看服务状态。');
  } catch (error) {
    if (!(error instanceof SetupCancelled)) installMessage(`! ${error.message}`);
    later();
  } finally {
    ui?.close();
    input?.destroy();
  }
}

async function main() {
  const [candidate, repository, tag, digest, archiveDirectory, preparedPlan, preparedDigest] = process.argv.slice(2);
  if (!candidate || !/^[a-f0-9]{64}$/i.test(digest ?? '')) throw new Error('安装参数无效。');
  const manifest = await optionalJson(join(candidate, 'release.json'));
  if (!manifest || ![1, 2, 3, 4].includes(manifest.format) || !Number.isSafeInteger(manifest.databaseSchema) || manifest.platform !== 'linux-x64' || releaseVersion(manifest.version).tag !== tag || manifest.repository !== repository) throw new Error('安装包版本、仓库或平台不匹配。');
  if (process.platform !== 'linux' || process.arch !== 'x64') throw new Error('安装包仅支持 Linux x64。');
  if (preparedPlan) {
    const plan = await optionalJson(preparedPlan);
    const matches = preparedDigest
      ? isDeepStrictEqual(plan, installerPlan(manifest)) &&
        manifest.installer?.asset === 'xon-installer.tar.gz' && manifest.installer.sha256 === preparedDigest
      : plan && plan.format === manifest.format && plan.version === manifest.version &&
        plan.repository === repository && plan.platform === manifest.platform &&
        plan.server?.asset === 'xon-server-linux-x64.tar.gz' && plan.server.sha256 === digest &&
        isDeepStrictEqual(plan.installer, manifest.installer) && isDeepStrictEqual(plan.dependencies, manifest.dependencies);
    if (manifest.format !== 4 || !matches) {
      throw new Error('依赖下载清单与安装包不一致，保留原安装。');
    }
  }
  const checkDatabase = async () => {
    const path = configFile();
    const config = await optionalJson(path);
    if (!config) return;
    await requireDatabaseVersion(config, manifest.databaseSchema, true);
    await requireIdle(config, await runningDataDirectory(path));
  };
  await checkDatabase();
  const root = resolve(process.env.XON_INSTALL_DIR ?? join(homedir(), '.local/share/xon'));
  const bin = resolve(process.env.XON_BIN_DIR ?? join(homedir(), '.local/bin'));
  installMessage(`· 安装位置：${root}`);
  for (const path of [root, bin]) await mkdir(path, { recursive: true, mode: 0o700 });
  const marker = join(root, 'installation.json'), current = join(root, 'current'), launcher = join(bin, 'xon');
  const lock = join(root, 'install.lock');
  let firstInstall = false;
  let destination;
  try { await mkdir(lock, { mode: 0o700 }); }
  catch (error) {
    if (error.code !== 'EEXIST') throw error;
    const owner = await optionalJson(join(lock, 'owner.json'));
    if (!owner || owner.kind !== 'xon-install') throw new Error('安装锁仍在使用；请稍后重试。');
    let alive = true; try { process.kill(owner.pid, 0); } catch (e) { if (e.code === 'ESRCH') alive = false; }
    if (alive) throw new Error('另一个安装任务仍在运行。');
    await rm(lock, { recursive: true }); await mkdir(lock, { mode: 0o700 });
  }
  await writeFile(join(lock, 'owner.json'), JSON.stringify({ kind: 'xon-install', pid: process.pid }), { mode: 0o600 });
  let stage, moved = false, previous, oldMarker, metadataWritten = false, createdLauncher = false;
  try {
    const installed = await optionalJson(marker);
    firstInstall = !installed && !await optionalJson(configFile());
    oldMarker = installed ? await readFile(marker) : null;
    const exists = async path => { try { return await lstat(path); } catch (e) { if (e.code === 'ENOENT') return null; throw e; } };
    const link = await exists(current), executable = await exists(launcher);
    if (link && (!installed || !link.isSymbolicLink())) throw new Error('current 不是 Xon 管理的安装链接，拒绝覆盖。');
    if (installed && (installed.format !== 1 || installed.root !== root || installed.bin !== bin)) throw new Error('安装目录记录不匹配。');
    if (executable && (!installed || !executable.isSymbolicLink() || resolve(dirname(launcher), await readlink(launcher)) !== join(current, 'bin/xon'))) throw new Error('命令位置已有其他文件，拒绝覆盖。');
    const releases = join(root, 'releases'); await mkdir(releases, { recursive: true, mode: 0o700 });
    const releasePath = join(releases, `${tag}-${digest.slice(0, 16)}`);
    previous = link ? await readlink(current) : undefined;
    const previousPath = previous ? resolve(root, previous) : null;
    stage = join(releases, `.install-${randomUUID()}`);
    await cp(candidate, stage, { recursive: true, verbatimSymlinks: true, dereference: false });
    await chmod(join(stage, 'bin/xon'), 0o700);
    // npm workspace links are relative; no release link may escape the bundle.
    async function check(path) {
      for (const e of await readdir(path, { withFileTypes: true })) {
        const child = join(path, e.name);
        if (e.isSymbolicLink()) {
          const target = await readlink(child), resolved = resolve(dirname(child), target), rel = relative(stage, resolved);
          if (isAbsolute(target) || rel === '..' || rel.startsWith('../')) throw new Error('安装包链接越界。');
        } else if (e.isDirectory()) await check(child);
        else if (!e.isFile()) throw new Error('安装包包含不支持的文件类型。');
      }
    }
    await check(stage);
    if (manifest.format === 3) await ensureReleaseComponents(stage, manifest.requiredComponents, { archiveDirectory, announce() {} });
    const dependencyOptions = { cacheOnly: Boolean(preparedPlan), announce: preparedPlan ? () => {} : installMessage };
    if (manifest.format === 4) await ensureUpstreamDependencies(stage, manifest.dependencies, 'base', dependencyOptions);
    const withVoice = await hasVoiceConfiguration();
    if (manifest.format >= 2 && withVoice) await ensureVoiceComponent(stage, dependencyOptions);
    destination = releasePath;
    if (installed?.digest === digest && previousPath?.startsWith(releasePath + '-') &&
        dirname(previousPath) === releases && await sameTree(stage, previousPath)) {
      destination = previousPath;
    } else if (!await sameTree(stage, releasePath)) {
      // Preserve the old directory even if a running process still uses it.
      if (await exists(releasePath)) destination = releasePath + '-' + randomUUID();
      await rename(stage, destination);
      stage = undefined;
    }
    const probe = spawnSync(join(destination, 'bin/xon'), ['_check-release', ...(manifest.format === 3 ? ['--required'] : []), ...(withVoice ? ['--voice'] : [])], { stdio: 'ignore', timeout: 60000 });
    if (probe.status !== 0) throw new Error('安装包无法在本机运行；原安装未改动。');
    installMessage('✓ 服务端生产依赖、SQLite 和 Agent 历史读取模块检查通过。');
    await checkDatabase();
    // Record ownership first. If interrupted between these atomic renames, the
    // next installer can finish safely instead of mistaking our link for an
    // unrelated installation. Running processes stay bound to their old files.
    const temporary = `${marker}.${randomUUID()}.tmp`;
    await writeFile(temporary, JSON.stringify({ format: 1, root, bin, repository, tag, digest, previous: previous ?? null }, null, 2) + '\n', { mode: 0o600 });
    await rename(temporary, marker); metadataWritten = true;
    const next = `${current}.${randomUUID()}.tmp`;
    await symlink(destination, next); await rename(next, current); moved = true;
    if (!executable) { await symlink(join(current, 'bin/xon'), launcher); createdLauncher = true; }
    if (process.env.XON_NO_MODIFY_PATH !== '1') {
      try { await configureShellPath(bin); }
      catch { installMessage('未能自动配置命令路径，请手动将命令目录加入 PATH。'); }
    }
    installMessage(`Xon ${manifest.version} 已安装。配置、配对和聊天数据未修改；服务未重启。`);
    if (!process.env.PATH?.split(':').includes(bin)) {
      installMessage(`当前终端请执行：export PATH=${shellQuote(bin)}:"$PATH"`);
      installMessage(`或直接运行 ${launcher}。新终端会加载已保存的路径。`);
    }
  } catch (error) {
    if (moved) {
      if (previous) { const rollback = `${current}.${randomUUID()}.tmp`; await symlink(previous, rollback); await rename(rollback, current); }
      else await rm(current, { force: true });
    }
    if (createdLauncher) await rm(launcher, { force: true });
    if (metadataWritten) {
      if (oldMarker) { const restored = `${marker}.${randomUUID()}.tmp`; await writeFile(restored, oldMarker, { mode: 0o600 }); await rename(restored, marker); }
      else await rm(marker, { force: true });
    }
    throw error;
  } finally { if (stage) await rm(stage, { recursive: true, force: true }); await rm(lock, { recursive: true, force: true }); }
  installRule();
  if (!firstInstall) return offerUpgradeRestart(current, destination, launcher);
  if (process.stdout.isTTY && process.env.XON_NO_SETUP !== '1') {
    let terminal;
    try {
      terminal = openSync('/dev/tty', 'r+');
      console.log('\n✓ 安装完成，正在进入 Xon 配置向导…');
      const result = spawnSync(process.execPath, [join(root, 'current/scripts/xon.mjs'), 'setup'], { stdio: [terminal, 'inherit', 'inherit'] });
      if (result.status !== 0) console.log('Xon 已安装；配置尚未完成，随时运行 xon setup 继续。');
    } catch { console.log(`没有可用交互终端，稍后运行 ${launcher} setup。`); }
    finally { if (terminal !== undefined) closeSync(terminal); }
  } else console.log(`接下来运行：${launcher} setup → xon start → xon pair`);
}
try { await main(); }
catch (error) { console.error(error.message); process.exitCode = 1; }
