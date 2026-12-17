#!/usr/bin/env bun
// Private Bun launcher for this test's unchanged offline Herdr simulator.
// The name means that calls to the shared simulator are imported in-process, not that the simulator avoids state writes.
// Each invocation still starts an independent process and reads its own state file.
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

// Keep both diagnostic imports on their original child launch shape.
const spawnAgyImportChild = (moduleURL, options) => spawnSync(process.execPath,
    ['--input-type=module', '-e', `await import(${JSON.stringify(moduleURL)}); process.exit(0)`], options);
module.exports.runHungBunProbe = spawnAgyImportChild;
module.exports.runNodeDiagnostic = spawnAgyImportChild;

const thisFile = fs.realpathSync(__filename);
const isThisFile = candidate => Boolean(candidate && fs.existsSync(candidate) && fs.realpathSync(candidate) === thisFile);
const launchedAsCLI = require.main === module || isThisFile(process.argv[1]);
const preloaded = process.execArgv.some((arg, i, args) => (arg === '--require' || arg === '-r') && isThisFile(args[i + 1]));

const hookDir = process.env.MADO_FIXTURE_AGY_HOOK_DIR;
const hookNonce = process.env.MADO_FIXTURE_AGY_HOOK_NONCE;
if (hookDir && hookNonce && (preloaded || launchedAsCLI)) {
  // When preloaded with node --require, this private fixture observes the real child lifecycle.
  // The same hook can be used by the selected-test children without changing their parent process.
  fs.mkdirSync(hookDir);
  fs.writeFileSync(path.join(hookDir, 'nonce'), hookNonce);
  process.once('exit', () => {
    fs.rmSync(hookDir, { recursive: true });
    fs.writeSync(2, `agy-private-hook-cleaned ${hookNonce}\n`);
  });
} else if (launchedAsCLI) {
  if (process.env.MADO_FIXTURE_AGY_TRACE) {
    fs.appendFileSync(process.env.MADO_FIXTURE_AGY_TRACE, JSON.stringify({
      pid: process.pid,
      argv: process.argv.slice(2),
      runtime: process.execPath,
    }) + '\n');
  }

  require(path.join(__dirname, '..', 'dispatch-agy-audit', 'fake-herdr-pane.cjs'));
}
