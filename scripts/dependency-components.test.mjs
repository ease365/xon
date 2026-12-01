import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, readFile, rm, readdir, cp, lstat, symlink } from 'node:fs/promises';
import { join, dirname } from 'node:path';
import { tmpdir } from 'node:os';
import { pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';
import { componentPlan } from './xon/component-catalog.mjs';
import { ensureReleaseComponents } from './xon/components.mjs';
import { fileHash } from './xon/download.mjs';

async function temporary(t) {
  const root=await mkdtemp(join(tmpdir(),'xon granular '));t.after(()=>rm(root,{recursive:true,force:true}));return root;
}
async function packageAt(root,name,dependencies={},files={}) {
  const path=join(root,'node_modules',name);await mkdir(path,{recursive:true});
  await writeFile(join(path,'package.json'),JSON.stringify({name,type:'module',main:'index.js',dependencies}));
  for(const [file,text] of Object.entries({ 'index.js':'export default 1;',...files })) {await mkdir(dirname(join(path,file)),{recursive:true});await writeFile(join(path,file),text);}
  return path;
}

async function componentFixture(t) {
  const root=await temporary(t),cache=join(root,'cache'),app=join(root,'app'),archives=join(root,'archives');
  await mkdir(app);await mkdir(archives);await writeFile(join(app,'package.json'),'{}');
  const components={},sources=new Map(),downloads=[];
  async function make(key,name,text,requires=[]) {
    const staging=join(root,'staging-'+key),component=join(staging,'component');
    await packageAt(component,name,{}, {'index.js':text});
    const files={};for(const file of ['package.json','index.js'])files[`node_modules/${name}/${file}`]=await fileHash(join(component,'node_modules',name,file));
    await writeFile(join(component,'component.json'),JSON.stringify({format:1,name:'xon-'+key,platform:'linux-x64',files}));
    const asset=`xon-${key}-linux-x64.tar.gz`,path=join(archives,asset);
    assert.equal(spawnSync('tar',['-czf',path,'-C',staging,'component']).status,0);
    components[key]={asset,sha256:await fileHash(path),manifestSha256:await fileHash(join(component,'component.json')),packages:[name],requires};
    sources.set(asset,path);return {component,path};
  }
  await make('openai','fixture-model',"import n from 'fixture-shared'; export default n+1;");
  await make('livekit','fixture-voice',"import n from 'fixture-model'; export default n+1;",['openai']);
  const release={format:3,version:'1.0.0',repository:'example/xon',components,requiredComponents:[],voiceComponents:['livekit']};
  await writeFile(join(app,'release.json'),JSON.stringify(release));
  await packageAt(app,'fixture-shared',{}, {'index.js':'export default 40;'});
  const options={cacheDirectory:cache,announce(){},async request(url,destination){const asset=new URL(url).pathname.split('/').at(-1);downloads.push(asset);await cp(sources.get(asset),destination);}};
  return {root,cache,app,archives,components,release,options,downloads,make};
}

test('component plans order prerequisites and reject cycles, unknown components and package collisions',async t=>{
  const f=await componentFixture(t);
  assert.deepEqual(componentPlan(f.release,['livekit','openai']),['openai','livekit']);
  const cycle=structuredClone(f.release);cycle.components.openai.requires=['livekit'];assert.throws(()=>componentPlan(cycle,['livekit']),/循环/);
  assert.throws(()=>componentPlan(f.release,['constructor']),/缺少/);
  const duplicate=structuredClone(f.release);duplicate.components.livekit.packages=f.components.openai.packages;assert.throws(()=>componentPlan(duplicate,['livekit']),/重复/);
  const traversal=structuredClone(f.release);traversal.components.livekit.packages=['../outside'];assert.throws(()=>componentPlan(traversal,['livekit']),/名称/);
});

test('separate components resolve each other and core dependencies without symlinks, and immutable caches are reused and repaired',async t=>{
  const f=await componentFixture(t);
  await ensureReleaseComponents(f.app,['livekit'],f.options);assert.equal(f.downloads.length,2);
  const module=await import(pathToFileURL(join(f.app,'node_modules/fixture-voice/index.js')).href);assert.equal(module.default,42);
  assert.equal((await lstat(join(f.app,'node_modules/fixture-voice'))).isDirectory(),true);
  await ensureReleaseComponents(f.app,['livekit'],f.options);assert.equal(f.downloads.length,2);
  const old=(await readdir(f.cache)).find(name=>name.startsWith('openai-'));
  const file=join(f.cache,old,'node_modules/fixture-model/index.js');await writeFile(file,'damaged');
  await ensureReleaseComponents(f.app,['livekit'],f.options);assert.equal(f.downloads.length,3);assert.equal(await readFile(file,'utf8'),'damaged');
  await ensureReleaseComponents(f.app,['livekit'],f.options);assert.equal(f.downloads.length,3);
  assert.ok(!(await readdir(f.app)).some(name=>name.startsWith('.component-install-')));
});

test('installed package corruption is rejected without overwriting existing files',async t=>{
  const f=await componentFixture(t);await ensureReleaseComponents(f.app,['livekit'],f.options);
  const path=join(f.app,'node_modules/fixture-model/index.js');await writeFile(path,'keep altered file');
  await assert.rejects(ensureReleaseComponents(f.app,['livekit'],f.options),/文件已改变/);assert.equal(await readFile(path,'utf8'),'keep altered file');
});

test('prefetched archives are verified again against the core manifest and do not trigger another download',async t=>{
  const f=await componentFixture(t);
  const options={...f.options,archiveDirectory:f.archives,request(){throw Error('unexpected network')}};
  await ensureReleaseComponents(f.app,['livekit'],options);
  assert.equal((await import(pathToFileURL(join(f.app,'node_modules/fixture-voice/index.js')).href)).default,42);
  const other=await componentFixture(t);await writeFile(join(other.archives,other.components.openai.asset),'damaged archive');
  await assert.rejects(ensureReleaseComponents(other.app,['livekit'],{...other.options,archiveDirectory:other.archives}),/SHA-256/);
  await assert.rejects(lstat(join(other.app,'node_modules/fixture-voice')),{code:'ENOENT'});
});

test('archives with links are rejected before extraction or package installation',async t=>{
  const f=await componentFixture(t);
  const component=join(f.root,'staging-openai/component');await symlink('/tmp',join(component,'outside'));
  const archive=join(f.archives,f.components.openai.asset);assert.equal(spawnSync('tar',['-czf',archive,'-C',dirname(component),'component']).status,0);
  f.components.openai.sha256=await fileHash(archive);await writeFile(join(f.app,'release.json'),JSON.stringify(f.release));
  await assert.rejects(ensureReleaseComponents(f.app,['livekit'],f.options),/路径或类型/);
  await assert.rejects(lstat(join(f.app,'node_modules/fixture-model')),{code:'ENOENT'});
});
