// Node 22 reports this advisory when its built-in SQLite module is first used.
const emitWarning = process.emitWarning;
process.emitWarning = function (warning, ...args) {
  if (warning === 'SQLite is an experimental feature and might change at any time' && args[0] === 'ExperimentalWarning') return;
  return Reflect.apply(emitWarning, this, [warning, ...args]);
};
