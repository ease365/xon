import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm, stat, utimes, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { withInstallLock } from './xon/install-lock.mjs';

test('installer distinguishes a fresh legacy lock from an interrupted initialization', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon-install-lock-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const path = join(root, 'install.lock');
  await mkdir(path);
  await assert.rejects(withInstallLock(root, () => assert.fail()), /安装锁仍在使用/);
  await writeFile(join(path, 'owner.json'), '{"kind":');
  const stale = new Date(Date.now() - 60_000);
  await utimes(path, stale, stale);
  await assert.rejects(withInstallLock(root, async () => {
    await assert.rejects(withInstallLock(root, () => assert.fail()), /另一个安装任务仍在运行/);
    throw new Error('failed operation');
  }), /failed operation/);
  await assert.rejects(stat(path), { code: 'ENOENT' });
  assert.equal(await withInstallLock(root, () => 'retry completed'), 'retry completed');
});
