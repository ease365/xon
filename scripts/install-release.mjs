import { mkdir, readFile, writeFile, lstat, readlink, readdir, cp, rename, symlink, rm, chmod } from 'node:fs/promises';
import { join, dirname, resolve, relative, isAbsolute } from 'node:path';
import { homedir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { createReadStream, openSync, closeSync } from 'node:fs';
import { optionalJson, configFile } from './xon/environment.mjs';
import { runningDataDirectory } from './xon/service-instance.mjs';
import { requireIdle, requireDatabaseVersion } from './xon/service-state.mjs';
import { configureShellPath, shellQuote } from './xon/shell-path.mjs';
import { releaseVersion } from './xon/release-version.mjs';
import { ensureVoiceComponent, ensureReleaseComponents } from './xon/components.mjs';

async function fileDigest(path) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(path)) hash.update(chunk);
  return hash.digest('hex');
}

// Compare with the freshly verified bundle before executing cached files.
async function sameRelease(expected, installed) {
  try {
    const [a, b] = await Promise.all([lstat(expected), lstat(installed)]);
    if ((a.mode & 0o177777) !== (b.mode & 0o177777)) return false;
    if (a.isSymbolicLink()) return await readlink(expected) === await readlink(installed);
    if (a.isFile()) {
      if (a.size !== b.size) return false;
      const [expectedDigest, installedDigest] = await Promise.all([fileDigest(expected), fileDigest(installed)]);
      return expectedDigest === installedDigest;
    }
    if (!a.isDirectory()) return false;
    const [left, right] = await Promise.all([readdir(expected), readdir(installed)]);
    if (left.length !== right.length) return false;
    const names = new Set(right);
    for (const name of left) {
      if (!names.has(name) || !await sameRelease(join(expected, name), join(installed, name))) return false;
    }
    return true;
  } catch (error) {
    if (['ENOENT', 'ENOTDIR', 'EACCES'].includes(error.code)) return false;
    throw error;
  }
}

async function main() {
  const [candidate, repository, tag, digest, archiveDirectory] = process.argv.slice(2);
  if (!candidate || !/^[a-f0-9]{64}$/i.test(digest ?? '')) throw new Error('安装参数无效。');
  const manifest = await optionalJson(join(candidate, 'release.json'));
  if (!manifest || ![1, 2, 3].includes(manifest.format) || !Number.isSafeInteger(manifest.databaseSchema) || manifest.platform !== 'linux-x64' || releaseVersion(manifest.version).tag !== tag || manifest.repository !== repository) throw new Error('安装包版本、仓库或平台不匹配。');
  if (process.platform !== 'linux' || process.arch !== 'x64') throw new Error('安装包仅支持 Linux x64。');
  const checkDatabase = async () => {
    const path = configFile();
    const config = await optionalJson(path);
    if (!config) return;
    await requireDatabaseVersion(config, manifest.databaseSchema, true);
    requireIdle(config, await runningDataDirectory(path));
  };
  await checkDatabase();
  const root = resolve(process.env.XON_INSTALL_DIR ?? join(homedir(), '.local/share/xon'));
  const bin = resolve(process.env.XON_BIN_DIR ?? join(homedir(), '.local/bin'));
  console.log(`  · 安装位置：${root}`);
  for (const path of [root, bin]) await mkdir(path, { recursive: true, mode: 0o700 });
  const marker = join(root, 'installation.json'), current = join(root, 'current'), launcher = join(bin, 'xon');
  const lock = join(root, 'install.lock');
  let firstInstall = false;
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
    const { runtimeEnvironment } = await import('./xon/environment.mjs');
    const runtime = await runtimeEnvironment();
    let savedVoice = false;
    try { await lstat(join(dirname(configFile()), 'livekit.env')); savedVoice = true; } catch (error) { if (error.code !== 'ENOENT') throw error; }
    const withVoice = Boolean(runtime.XON_LIVEKIT_URL || process.env.XON_LIVEKIT_URL || savedVoice);
    if (manifest.format >= 2 && withVoice) await ensureVoiceComponent(stage);
    let destination = releasePath;
    if (installed?.digest === digest && previousPath?.startsWith(releasePath + '-') &&
        dirname(previousPath) === releases && await sameRelease(stage, previousPath)) {
      destination = previousPath;
    } else if (!await sameRelease(stage, releasePath)) {
      // Preserve the old directory even if a running process still uses it.
      if (await exists(releasePath)) destination = releasePath + '-' + randomUUID();
      await rename(stage, destination);
      stage = undefined;
    }
    const probe = spawnSync(join(destination, 'bin/xon'), ['_check-release', ...(manifest.format === 3 ? ['--required'] : []), ...(withVoice ? ['--voice'] : [])], { stdio: 'ignore', timeout: 60000 });
    if (probe.status !== 0) throw new Error('安装包无法在本机运行；原安装未改动。');
    console.log('✓ 服务端生产依赖、SQLite 和 Agent 历史读取模块检查通过。');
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
      catch { console.log('未能自动配置命令路径，请手动将命令目录加入 PATH。'); }
    }
    console.log(`Xon ${manifest.version} 已安装。配置、配对和聊天数据未修改；服务未重启。`);
    if (!process.env.PATH?.split(':').includes(bin)) console.log(`当前终端请执行：export PATH=${shellQuote(bin)}:"$PATH"\n或直接运行 ${launcher}。新终端会加载已保存的路径。`);
    if (!firstInstall) console.log('✓ 升级完成，保留现有配置；服务未重启。任务结束后可运行 xon restart 启用新版。');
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
  console.log('─'.repeat(36));
  if (firstInstall && process.stdout.isTTY && process.env.XON_NO_SETUP !== '1') {
    let terminal;
    try {
      terminal = openSync('/dev/tty', 'r+');
      console.log('\n✓ 安装完成，正在进入 Xon 配置向导…');
      const result = spawnSync(process.execPath, [join(root, 'current/scripts/xon.mjs'), 'setup'], { stdio: [terminal, 'inherit', 'inherit'] });
      if (result.status !== 0) console.log('Xon 已安装；配置尚未完成，随时运行 xon setup 继续。');
    } catch { console.log(`没有可用交互终端，稍后运行 ${launcher} setup。`); }
    finally { if (terminal !== undefined) closeSync(terminal); }
  } else if (firstInstall) console.log(`接下来运行：${launcher} setup → xon start → xon pair`);
}
try { await main(); }
catch (error) { console.error(error.message); process.exitCode = 1; }
