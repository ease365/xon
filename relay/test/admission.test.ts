import test from 'node:test';
import assert from 'node:assert/strict';
import { UpgradeAdmission } from '../src/admission.js';

test('a full source table retains active callers and recovers idle entries', () => {
  const admission = new UpgradeAdmission(2);
  const active = admission.admit('active', 0)!;
  active.active++;
  assert.ok(admission.admit('idle', 0));
  assert.equal(admission.admit('new', 0), undefined);
  assert.equal(admission.admit('active', 1), active);
  assert.ok(admission.admit('new', 60_000));
  assert.equal(admission.admit('active', 60_001), active);
});
