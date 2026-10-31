import test from 'node:test';
import assert from 'node:assert/strict';
import { permissionOptions } from '../src/adapters/claude/permissions.js';

test('remember choices exclude permission bypass, directory grants, unrelated tools and unbounded tool rules', () => {
  const suggestions = [
    { type: 'setMode', mode: 'bypassPermissions', destination: 'session' },
    { type: 'addDirectories', directories: ['/'], destination: 'session' },
    { type: 'addRules', behavior: 'allow', rules: [{ toolName: 'Bash' }] },
    { type: 'addRules', behavior: 'allow', rules: [{ toolName: 'Bash', ruleContent: '*' }] },
    { type: 'addRules', behavior: 'deny', rules: [{ toolName: 'Bash', ruleContent: '*' }] },
    { type: 'addRules', behavior: 'allow', rules: [{ toolName: 'Edit', ruleContent: '/**' }] },
    { type: 'addRules', behavior: 'allow', rules: [{ toolName: 'Bash', ruleContent: 'npm test *' }] },
  ];
  const options = permissionOptions('Bash', { command: 'npm test' }, suggestions);
  assert.equal(options.length, 1);
  assert.equal(options[0]!.label, 'Bash(npm test *)');
  assert.equal(options[0]!.id.length, 64);
  assert.deepEqual(permissionOptions('Bash', {}, suggestions), options);
});

test('edit fallback remembers one literal file, not a directory or a wildcard path', () => {
  assert.equal(permissionOptions('Write', { file_path: '/project/src/app.ts' }, [])[0]!.label, 'Edit(//project/src/app.ts)');
  for (const path of ['/project/*', '/project/../secret', 'relative.txt', '/project/[ab].txt']) {
    assert.deepEqual(permissionOptions('Write', { file_path: path }, []), []);
  }
  assert.deepEqual(permissionOptions('Bash', { command: 'rm -rf *' }, []), []);
});
