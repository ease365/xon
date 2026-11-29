import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, readFile, rm, readlink, readdir, symlink } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { ensureVoiceComponent, validateComponent } from './xon/components.mjs';
import { fileHash } from './xon/download.mjs';
import { pruneClaudeExecutable } from './release-components.mjs';

async function fixture(t, { broken = false } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'xon component '));
  t.after(() => rm(root, { recursive: true, force: true }));
  const component = join(root, 'staging/voice'), app = join(root, 'app'), cache = join(root, 'cache');
  await mkdir(join(app, 'node_modules'), { recursive: true });
  const files = {};
  for (const [name, body] of Object.entries({
    'node_modules/onnxruntime-node/package.json': JSON.stringify({ type: 'module', version: '1.0.0' }),
    'node_modules/onnxruntime-common/package.json': JSON.stringify({ type: 'module', version: '1.0.0' }),
    'node_modules/onnxruntime-node/dist/index.js': broken ? "throw new Error('incompatible fixture');" : 'export const version = 1;',
  })) {
    const path = join(component, name); await mkdir(join(path, '..'), { recursive: true }); await writeFile(path, body); files[name] = await fileHash(path);
  }
  await writeFile(join(component, 'component.json'), JSON.stringify({ format: 1, name: 'xon-voice', platform: 'linux-x64', files }));
  const archive = join(root, 'voice.tar.gz');
  assert.equal(spawnSync('tar', ['-czf', archive, '-C', join(root, 'staging'), 'voice']).status, 0);
  const descriptor = { asset: 'xon-voice-linux-x64.tar.gz', sha256: await fileHash(archive), manifestSha256: await fileHash(join(component, 'component.json')) };
  const manifest = { format: 2, version: '1.0.0', repository: 'example/xon', components: { voice: descriptor } };
  await writeFile(join(app, 'release.json'), JSON.stringify(manifest));
  const previous = process.env.XON_COMPONENT_DIR; process.env.XON_COMPONENT_DIR = cache;
  t.after(() => { if (previous === undefined) delete process.env.XON_COMPONENT_DIR; else process.env.XON_COMPONENT_DIR = previous; });
  let downloads = 0;
  const options = { announce() {}, async request(url, destination) { downloads++; assert.match(url, /^https:\/\/github.com\/example\/xon\/releases\/download\/v1.0.0\//); await writeFile(destination, await readFile(archive)); } };
  return { root, app, cache, archive, descriptor, manifest, options, downloads: () => downloads };
}

test('voice downloads only on demand, validates every file, repairs corruption without replacing in-use files and reuses the repair', async t => {
  const f = await fixture(t);
  assert.equal(f.downloads(), 0);
  await ensureVoiceComponent(f.app, f.options); assert.equal(f.downloads(), 1);
  const link = join(f.app, 'node_modules/onnxruntime-node'), original = await readlink(link);
  await ensureVoiceComponent(f.app, f.options); assert.equal(f.downloads(), 1);
  await writeFile(join(original, 'dist/index.js'), 'corrupted cache');
  await ensureVoiceComponent(f.app, f.options); assert.equal(f.downloads(), 2);
  const repaired = await readlink(link); assert.notEqual(repaired, original);
  assert.equal(await readFile(join(original, 'dist/index.js'), 'utf8'), 'corrupted cache');
  await ensureVoiceComponent(f.app, f.options); assert.equal(f.downloads(), 2); assert.equal(await readlink(link), repaired);
  assert.ok(!(await readdir(f.cache)).some(name => name.startsWith('.voice-download-')));
});

test('untrusted archives, changed manifests and incompatible bindings leave existing voice links untouched', async t => {
  const f = await fixture(t, { broken: true });
  const link = join(f.app, 'node_modules/onnxruntime-node'); await symlink('/previous/voice', link);
  await assert.rejects(ensureVoiceComponent(f.app, f.options), /不兼容/); assert.equal(await readlink(link), '/previous/voice');
  const cache = join(f.cache, `voice-${f.descriptor.sha256}`);
  await writeFile(join(cache, 'component.json'), '{}');
  await assert.rejects(ensureVoiceComponent(f.app, { ...f.options, request: (_, path) => writeFile(path, 'damaged download') }), /SHA-256/);
  assert.equal(await readlink(link), '/previous/voice');
  await assert.rejects(validateComponent(cache, f.descriptor.manifestSha256), /清单校验/);
});

test('removing bundled Claude executables preserves SDK JavaScript and licenses', async t => {
  const root = await mkdtemp(join(tmpdir(), 'xon sdk prune ')); t.after(() => rm(root, { recursive: true, force: true }));
  const sdk = join(root, 'node_modules/@anthropic-ai/claude-agent-sdk-linux-x64'); await mkdir(sdk, { recursive: true });
  for (const file of ['claude', 'claude.exe', 'sdk.mjs', 'LICENSE']) await writeFile(join(sdk, file), file);
  await pruneClaudeExecutable(root);
  assert.deepEqual((await readdir(sdk)).sort(), ['LICENSE', 'sdk.mjs']);
});
