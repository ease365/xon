import { mkdir, readdir, readFile, writeFile, rename, rm, access } from 'node:fs/promises';
import { join, dirname, relative, sep } from 'node:path';
import { componentCatalog, componentKeys, componentOwner, componentAsset, sharedPackages } from './xon/component-catalog.mjs';
import { fileHash } from './xon/download.mjs';
import { pack } from './release-components.mjs';

export async function pruneReleaseTools(root) {
  const modules = join(root, 'node_modules');
  for (const name of ['typescript', '@typescript']) await rm(join(modules, name), { recursive: true, force: true });
  const native = join(modules, 'onnxruntime-node/bin/napi-v6');
  const entries = path => readdir(path).catch(error => { if (error.code === 'ENOENT') return []; throw error; });
  for (const platform of await entries(native)) if (platform !== 'linux') await rm(join(native, platform), { recursive: true });
  for (const arch of await entries(join(native, 'linux'))) if (arch !== 'x64') await rm(join(native, 'linux', arch), { recursive: true });
  async function walk(path) {
    for (const entry of await readdir(path, { withFileTypes: true })) {
      const child = join(path, entry.name);
      if (entry.isDirectory()) {
        if (['.bin', 'coverage', '.nyc_output'].includes(entry.name)) await rm(child, { recursive: true });
        else await walk(child);
      } else if (entry.isFile() && /\.(?:test|spec)\.[cm]?js(?:\.map)?$/.test(entry.name)) await rm(child);
    }
  }
  await walk(modules);
}

async function packages(directory) {
  const names = [];
  for (const entry of await readdir(directory, { withFileTypes: true }).catch(error => { if (error.code === 'ENOENT') return []; throw error; })) {
    if (!entry.isDirectory() || entry.name.startsWith('.')) continue;
    if (entry.name.startsWith('@')) {
      for (const item of await readdir(join(directory, entry.name), { withFileTypes: true })) if (item.isDirectory()) names.push(`${entry.name}/${item.name}`);
    } else names.push(entry.name);
  }
  return names;
}

export async function dependencyAssignments(root) {
  const modules = join(root, 'node_modules'), names = await packages(modules);
  const graph = new Map(names.map(name => [name, new Set()]));
  async function resolveOwner(from, name) {
    for (let directory = from; directory.startsWith(root + sep) || directory === root; directory = dirname(directory)) {
      const path = join(directory, 'node_modules', name, 'package.json');
      try { await access(path); } catch (error) { if (error.code === 'ENOENT') continue; throw error; }
      const parts = relative(modules, path).split(sep);
      return parts[0].startsWith('@') ? parts.slice(0, 2).join('/') : parts[0];
    }
  }
  async function readPackage(path, owner) {
    const metadata = JSON.parse(await readFile(join(path, 'package.json'), 'utf8'));
    for (const name of new Set(Object.keys({ ...metadata.dependencies, ...metadata.optionalDependencies, ...metadata.peerDependencies }))) {
      const dependency = await resolveOwner(path, name);
      if (graph.has(dependency)) graph.get(owner).add(dependency);
    }
    for (const name of await packages(join(path, 'node_modules'))) await readPackage(join(path, 'node_modules', name), owner);
  }
  for (const name of names) await readPackage(join(modules, name), name);
  const closure = seeds => {
    const seen = new Set();
    const visit = name => { if (!graph.has(name) || seen.has(name)) return; seen.add(name); for (const child of graph.get(name)) visit(child); };
    for (const name of seeds) visit(name);
    return seen;
  };
  const coreRoots = [...sharedPackages];
  for (const workspace of ['server', 'relay']) {
    const p = JSON.parse(await readFile(join(root, workspace, 'package.json'), 'utf8'));
    coreRoots.push(...Object.keys(p.dependencies ?? {}).filter(name => !componentOwner(name)));
  }
  const core = closure(coreRoots);
  const needs = Object.fromEntries(componentKeys.map(key => [key, closure(names.filter(name => componentOwner(name) === key))]));
  const assignments = new Map();
  for (const name of names) {
    if (core.has(name)) continue;
    const owner = componentOwner(name), consumers = componentKeys.filter(key => needs[key].has(name));
    // Shared small dependencies remain in the core module tree, once per release.
    if (owner || consumers.length === 1) assignments.set(name, owner ?? consumers[0]);
  }
  const requires = Object.fromEntries(componentKeys.map(key => [key, new Set()]));
  for (const [name, owner] of assignments) for (const child of graph.get(name)) {
    const other = assignments.get(child);
    if (other && other !== owner) requires[owner].add(other);
  }
  return { assignments, requires: Object.fromEntries(componentKeys.map(key => [key, [...requires[key]].sort()])) };
}

export async function splitDependencies(root, staging, output) {
  await pruneReleaseTools(root);
  const { assignments, requires } = await dependencyAssignments(root);
  const components = {};
  for (const key of componentKeys) {
    const directory = join(staging, `dependency-${key}`), component = join(directory, 'component');
    const owned = [...assignments].filter(([, owner]) => owner === key).map(([name]) => name).sort();
    if (!owned.length) throw new Error(`发布组件为空：${key}`);
    for (const name of owned) {
      await mkdir(dirname(join(component, 'node_modules', name)), { recursive: true });
      await rename(join(root, 'node_modules', name), join(component, 'node_modules', name));
    }
    const files = {};
    async function walk(path, prefix = '') {
      for (const entry of await readdir(path, { withFileTypes: true })) {
        const child = join(path, entry.name), file = prefix + entry.name;
        if (entry.isDirectory()) await walk(child, file + '/');
        else if (entry.isFile()) files[file] = await fileHash(child);
        else throw new Error(`组件包含链接或非普通文件：${key}/${file}`);
      }
    }
    await walk(component);
    await writeFile(join(component, 'component.json'), JSON.stringify({ format: 1, name: `xon-${key}`, platform: 'linux-x64', files }, null, 2) + '\n');
    const filename = componentAsset(key).slice(0, -7);
    components[key] = { ...await pack({ parent: directory, entry: 'component' }, filename, output),
      label: componentCatalog[key].label, packages: owned, requires: requires[key], manifestSha256: await fileHash(join(component, 'component.json')) };
  }
  return components;
}
