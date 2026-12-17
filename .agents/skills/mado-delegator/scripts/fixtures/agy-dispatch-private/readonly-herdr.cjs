#!/usr/bin/env bun
// Private Bun launcher for this test's unchanged offline Herdr simulator.
// The name means that calls to the shared simulator are imported in-process, not that the simulator avoids state writes.
// Each invocation still starts an independent process and reads its own state file.
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');

const INNER_ID = 'i1132 replacement inner context sentinel';
const escaped = value => value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

module.exports.runHungBunProbe = (moduleURL, options) => {
  const env = { ...options.env };
  delete env.MADO_AGY_FIXTURE_RUNTIME;
  return spawnSync(process.execPath,
    ['--input-type=module', '-e', `await import(${JSON.stringify(moduleURL)}); process.exit(0)`],
    { ...options, env });
};

module.exports.validateSelectedNodeResult = (report, requested) => {
  if (report?.complete !== true) return { accepted: false, reason: 'complete' };
  if (report.identity !== requested) return { accepted: false, reason: 'identity' };
  if (report.skipped !== false) return { accepted: false, reason: 'skipped' };
  if (report.pass !== 1) return { accepted: false, reason: 'pass' };
  if (report.fail !== 0) return { accepted: false, reason: 'fail' };
  return { accepted: true, reason: null };
};

// Parse only the explicit TAP 13 shape produced by this task's Node 24.15.0 child.
// Every required summary line and the test entry must exist; unknown output fails closed.
const parseSelectedTap = stdout => {
  const lines = stdout.split(/\r?\n/);
  const one = pattern => {
    const matches = lines.map(line => pattern.exec(line)).filter(Boolean);
    return matches.length === 1 ? matches[0] : null;
  };
  const number = key => {
    const match = one(new RegExp(`^# ${key} (\\d+)$`));
    return match ? Number(match[1]) : null;
  };
  const counts = Object.fromEntries(['tests', 'pass', 'fail', 'skipped', 'cancelled', 'todo'].map(key => [key, number(key)]));
  const plan = one(/^1\.\.(\d+)$/);
  const names = lines.map(line => /^# Subtest: (.*)$/.exec(line)).filter(Boolean).map(match => match[1]);
  const results = lines.map(line => /^(ok|not ok) (\d+) - (.*)$/.exec(line)).filter(Boolean);
  const count = counts.tests;
  const shape = lines[0] === 'TAP version 13' && plan !== null && count !== null
    && Object.values(counts).every(Number.isInteger) && Number(plan[1]) === count
    && count <= 1 && names.length === count && results.length === count
    && counts.pass + counts.fail + counts.skipped + counts.cancelled + counts.todo === count
    && counts.cancelled === 0 && counts.todo === 0
    && (count === 0 || (results[0][1] === 'ok' && Number(results[0][2]) === 1
      && names[0] === results[0][3] && counts.pass === 1 && counts.fail === 0 && counts.skipped === 0));
  const identity = count === 1 && names[0] === results[0]?.[3] ? names[0] : null;
  const skipped = count === 1 && (/\s+# SKIP\b/.test(results[0]?.[3] ?? '') || counts.skipped !== 0);
  return { identity, pass: counts.pass, fail: counts.fail, skipped, complete: shape };
};
module.exports.parseSelectedTap = parseSelectedTap;

module.exports.runNodeDiagnostic = (moduleURL, options, requested = INNER_ID) => {
  const nonce = options.env?.MADO_FIXTURE_AGY_HOOK_NONCE || crypto.randomUUID();
  const hookDir = options.env?.MADO_FIXTURE_AGY_HOOK_DIR || path.join(os.tmpdir(), `nonce-${nonce}`);
  const env = { ...options.env, MADO_AGY_FIXTURE_RUNTIME: 'node',
    MADO_AGY_REPLACEMENT_INNER_NONCE: nonce, MADO_FIXTURE_AGY_HOOK_DIR: hookDir, MADO_FIXTURE_AGY_HOOK_NONCE: nonce };
  delete env.NODE_TEST_CONTEXT;
  const child = spawnSync(process.execPath,
    ['--require', __filename, '--test-reporter=tap', `--test-name-pattern=^${escaped(requested)}$`,
      '--input-type=module', '-e', `await import(${JSON.stringify(moduleURL)})`],
    { ...options, env });
  child.inner = parseSelectedTap(child.stdout ?? '');
  child.validation = module.exports.validateSelectedNodeResult(child.inner, requested);
  if (child.validation.accepted && (child.error || child.signal || child.status !== 0))
    child.validation = { accepted: false, reason: 'process' };
  if (child.validation.accepted && (!child.stderr?.includes(`agy-private-hook-cleaned ${nonce}\n`) || fs.existsSync(hookDir)))
    child.validation = { accepted: false, reason: 'hook' };
  return child;
};

const thisFile = fs.realpathSync(__filename);
const isThisFile = candidate => {
  if (!candidate) return false;
  try { return fs.realpathSync(candidate) === thisFile; } catch { return false; }
};
const launchedAsCLI = require.main === module || isThisFile(process.argv[1]);
const preloaded = process.execArgv.some((arg, i, args) => (arg === '--require' || arg === '-r') && isThisFile(args[i + 1]));

const hookDir = process.env.MADO_FIXTURE_AGY_HOOK_DIR;
const hookNonce = process.env.MADO_FIXTURE_AGY_HOOK_NONCE;
if (hookDir && hookNonce && preloaded && !launchedAsCLI && !process.versions.bun) {
  if (path.basename(hookDir) !== `nonce-${hookNonce}`) throw new Error('hook nonce does not match directory');
  const parent = path.dirname(hookDir);
  let parentInfo;
  try { parentInfo = fs.lstatSync(parent); } catch { /* reported below */ }
  if (!parentInfo?.isDirectory()) throw new Error('hook parent is not a directory');
  try {
    fs.lstatSync(hookDir);
    throw new Error('hook target already exists');
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }
  fs.mkdirSync(hookDir);
  fs.writeFileSync(path.join(hookDir, 'nonce'), hookNonce);
  const owned = fs.lstatSync(hookDir);
  process.once('exit', () => {
    let current;
    try { current = fs.lstatSync(hookDir); } catch { /* lost ownership */ }
    if (!current?.isDirectory() || current.dev !== owned.dev || current.ino !== owned.ino) {
      fs.writeSync(2, `hook ownership lost ${hookNonce}\n`);
      return;
    }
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
