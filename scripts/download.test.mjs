import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, readFile, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { once } from 'node:events';
import { downloadFile } from './xon/download.mjs';

async function fixture(t) {
  const previousTerm = process.env.TERM; process.env.TERM = 'xterm';
  t.after(() => { if (previousTerm === undefined) delete process.env.TERM; else process.env.TERM = previousTerm; });
  const root = await mkdtemp(join(tmpdir(), 'xon download '));
  t.after(() => rm(root, { recursive: true, force: true }));
  const body = Buffer.alloc(1_000_000, 'x');
  const server = createServer((req, res) => {
    if (req.url === '/redirect') { res.writeHead(302, { location: '/known', 'content-length': '0' }).end(); return; }
    if (req.url === '/denied') { res.writeHead(403).end(); return; }
    res.writeHead(200, req.url === '/known' ? { 'content-length': String(body.length) } : {});
    let sent = 0;
    const timer = setInterval(() => {
      if (sent >= body.length) { clearInterval(timer); res.end(); return; }
      res.write(body.subarray(sent, sent + 100_000)); sent += 100_000;
    }, 50);
    res.on('close', () => clearInterval(timer));
  });
  server.listen(0, '127.0.0.1'); await once(server, 'listening');
  t.after(() => new Promise(resolve => server.close(resolve)));
  let text = '';
  const output = { isTTY: true, write(chunk) { text += chunk; } };
  return { root, body, output, text: () => text, url: `http://127.0.0.1:${server.address().port}`, path: join(root, 'download') };
}

test('terminal downloads show MB and genuine percentages on one refreshing line, including redirects', async t => {
  const f = await fixture(t);
  await downloadFile(f.url + '/redirect', f.path, { testing: true, label: 'ONNX Runtime', output: f.output });
  const rows = f.text().split('\r\x1b[2K').filter(Boolean);
  assert.ok(rows.some(row => /0\.[1-9] MB · [1-9][0-9]?%$/.test(row)), f.text());
  assert.equal(rows.at(-1), '下载 ONNX Runtime  1.0 MB · 100%\n');
  assert.equal((f.text().match(/\n/g) ?? []).length, 1);
  assert.doesNotMatch(f.text(), /Average Speed|字节|耗时/);
  assert.deepEqual(await readFile(f.path), f.body);
  assert.deepEqual(await readdir(f.root), ['download']);
});

test('unknown totals stay unknown until success, and non-terminal output retains only the final row', async t => {
  const f = await fixture(t);
  await downloadFile(f.url + '/chunked', f.path, { testing: true, label: 'LiveKit', output: f.output });
  const rows = f.text().split('\r\x1b[2K').filter(Boolean);
  assert.ok(rows.slice(0, -1).every(row => row.endsWith('--%')));
  assert.equal(rows.at(-1), '下载 LiveKit  1.0 MB · 100%\n');
  let plain = '';
  await downloadFile(f.url + '/known', f.path, { testing: true, label: 'Node.js', output: { write(chunk) { plain += chunk; } } });
  assert.equal(plain, '下载 Node.js  1.0 MB · 100%\n');
});

test('failed downloads never show completion; silent metadata downloads leave no progress row or temporary header', async t => {
  const f = await fixture(t);
  await assert.rejects(downloadFile(f.url + '/denied', f.path, { testing: true, label: 'Xon Server', output: f.output }), /下载失败/);
  assert.match(f.text(), /失败/); assert.doesNotMatch(f.text(), /100%/);
  assert.ok(!(await readdir(f.root)).some(name => name.includes('.headers-')));
  let silent = '';
  await downloadFile(f.url + '/known', f.path, { testing: true, label: null, output: { isTTY: true, write(chunk) { silent += chunk; } } });
  assert.equal(silent, '');
});
