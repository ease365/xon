/** @param {import('node:sqlite').DatabaseSync} db */
export function readSchemaVersion(db) {
  return Number(db.prepare('PRAGMA user_version').get().user_version);
}

/**
 * @param {number} actual
 * @param {number} expected
 * @param {boolean} [allowOlder]
 */
export function supportsSchemaVersion(actual, expected, allowOlder = false) {
  return allowOlder ? actual <= expected : actual === expected;
}
