import test from 'node:test';
import assert from 'node:assert/strict';
import { computerInfo, linuxSystemName } from '../src/api/computer-info.js';

test('computer metadata uses the running account and Linux distribution without invoking a shell', async () => {
  assert.deepEqual(await computerInfo({ platform: 'linux', username: () => 'yangan', osRelease: async () => 'NAME="Debian GNU/Linux"\nID=debian\n' }), { accountName: 'yangan', systemName: 'Debian' });
  assert.equal(linuxSystemName('NAME="Ubuntu"\nID=ubuntu'), 'Ubuntu');
  assert.equal(linuxSystemName('NAME=Fedora Linux\n'), 'Fedora Linux');
  assert.equal(linuxSystemName('PRETTY_NAME="ignored"'), 'Linux');
  assert.equal(linuxSystemName('NAME="bad\u0001name"'), 'Linux');
  assert.deepEqual(await computerInfo({ platform: 'linux', username: () => { throw Error('unavailable'); }, osRelease: async () => { throw Error('missing'); } }), { accountName: null, systemName: 'Linux' });
  for (const [platform, expected] of [['darwin', 'macOS'], ['win32', 'Windows']]) {
    assert.equal((await computerInfo({ platform, osRelease: async () => { throw Error('must not read'); } })).systemName, expected);
  }
});
