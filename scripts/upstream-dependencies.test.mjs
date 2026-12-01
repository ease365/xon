import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile, mkdir, mkdtemp, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { dependencyPlan } from './release-dependency-plan.mjs';
import { ensureUpstreamDependencies, validateDependencyPlan, prefetchUpstreamDependencies } from './xon/upstream-dependencies.mjs';

test('release plans keep the locked Linux production tree and defer the LiveKit dependency chain', async () => {
  const lock = JSON.parse(await readFile(new URL('../package-lock.json', import.meta.url)));
  const plan = dependencyPlan(lock);
  const base = new Set(plan.base.map(entry => entry.name));
  const voice = new Set(plan.voice.map(entry => entry.name));
  assert.ok(base.has('fastify') && base.has('@anthropic-ai/claude-agent-sdk'));
  for (const name of ['@livekit/agents', '@livekit/agents-plugin-silero', 'onnxruntime-node', 'onnxruntime-common', 'fluent-ffmpeg', 'sharp', 'openai']) {
    assert.ok(voice.has(name) && !base.has(name), name);
  }
  const entries = [...plan.base, ...plan.voice];
  assert.ok(entries.some(entry => entry.path === 'node_modules/@livekit/agents/node_modules/pino'));
  for (const entry of entries) {
    assert.equal(entry.url, lock.packages[entry.path].resolved);
    assert.equal(entry.integrity, lock.packages[entry.path].integrity);
    assert.doesNotMatch(entry.name, /typescript|claude-agent-sdk-(?:linux|darwin|win32)|darwin|win32|musl/);
  }
  const invalid = structuredClone(plan);
  invalid.base[0].url = 'https://example.com/dependency.tgz';
  assert.throws(() => validateDependencyPlan(invalid), /下载地址/);
});

test('upstream integrity prevents partial installs and repaired archives are reused', { skip: process.platform !== 'linux' }, async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon upstream '));
  t.after(() => rm(root, { recursive: true, force: true }));
  const app = join(root, 'app'), cache = join(root, 'cache');
  const oldCache = process.env.XON_UPSTREAM_CACHE_DIR;
  process.env.XON_UPSTREAM_CACHE_DIR = cache;
  t.after(() => { if (oldCache === undefined) delete process.env.XON_UPSTREAM_CACHE_DIR; else process.env.XON_UPSTREAM_CACHE_DIR = oldCache; });
  await mkdir(app);
  async function archive(name) {
    const pkg = join(root, name);
    await mkdir(pkg);
    await writeFile(join(pkg, 'package.json'), JSON.stringify({ name, version: '1.0.0' }));
    const file = join(root, name + '.tgz');
    assert.equal(spawnSync('tar', ['-czf', file, '-C', root, name]).status, 0);
    const bytes = await readFile(file);
    const entry = { name, path: 'node_modules/' + name, version: '1.0.0',
      url: `https://registry.npmjs.org/${name}/-/${name}-1.0.0.tgz`,
      integrity: 'sha512-' + createHash('sha512').update(bytes).digest('base64') };
    return { entry, bytes };
  }
  const first = await archive('fixture-base'), second = await archive('fixture-helper'), voice = await archive('fixture-voice');
  const plan = { base: [first.entry, second.entry], voice: [voice.entry] };
  let fail = true;
  const calls = [];
  const options = {
    announce() {},
    async request(url, path) {
      calls.push(url);
      assert.notEqual(url, voice.entry.url);
      await writeFile(path, url === first.entry.url ? first.bytes : fail ? 'corrupt archive' : second.bytes);
    },
  };
  await assert.rejects(ensureUpstreamDependencies(app, plan, 'base', options), /完整性校验失败/);
  assert.deepEqual(await readdir(app), []);
  fail = false;
  await ensureUpstreamDependencies(app, plan, 'base', options);
  await ensureUpstreamDependencies(app, plan, 'base', options);
  assert.deepEqual((await readdir(join(app, 'node_modules'))).sort(), ['fixture-base', 'fixture-helper']);
  assert.equal(calls.filter(url => url === first.entry.url).length, 1);
  assert.equal(calls.filter(url => url === second.entry.url).length, 2);
  const archives = await prefetchUpstreamDependencies(plan, 'base', { cacheOnly: true });
  const offline = { announce() {}, cacheOnly: true, request() { throw new Error('stage four must not download'); } };
  await ensureUpstreamDependencies(app, plan, 'base', offline);
  await writeFile(archives.get(first.entry.integrity), 'damaged after prefetch');
  await assert.rejects(ensureUpstreamDependencies(app, plan, 'base', offline), /缓存缺失或损坏/);
  assert.equal((JSON.parse(await readFile(join(app, first.entry.path, 'package.json'), 'utf8'))).name, first.entry.name);
});
