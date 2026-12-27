#!/usr/bin/env node
// Runs inside one heavy-lock admission. #1258: the full Package run is two `swift test`
// processes, as CI runs them: the non-UI targets in parallel, then MacUI serially. The
// #632 watchdog supervises each; #631 clears the profile before each part, exports each
// part's shard, and evaluates both shards at the end.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { coverageAtomicSwiftArgs, coverageAtomicScratchPath } from '../ci/coverage-atomic.mjs';

const root = fileURLToPath(new URL('../..', import.meta.url));
const watchdog = fileURLToPath(new URL('../ci/test-watchdog.mjs', import.meta.url));
const clear = fileURLToPath(new URL('../ci/package-coverage-clear.mjs', import.meta.url));
const coverage = fileURLToPath(new URL('../ci/package-coverage-local.mjs', import.meta.url));
const atomicVerify = fileURLToPath(new URL('../ci/coverage-atomic-verify.mjs', import.meta.url));

// #1258: the one list of parts. ci.yml's two Package jobs use the same --skip patterns
// (unit-lane.test.mjs compares them), and every Package.swift test target is in one part.
export const UNIT_PARTS = Object.freeze([
  Object.freeze({ shard: 'non-ui', targets: Object.freeze(['MadoCoreTests', 'MadoApplicationTests', 'MadoInfrastructureTests']), serial: false }),
  Object.freeze({ shard: 'macui', targets: Object.freeze(['MadoMacUITests']), serial: true }),
]);

// A part skips every target of the other parts: `A\.` for one, `(A|B)\.` for more.
export function partSkip(part, parts = UNIT_PARTS) {
  const others = parts.filter(p => p !== part).flatMap(p => p.targets);
  return others.length === 1 ? `${others[0]}\\.` : `(${others.join('|')})\\.`;
}
export function partArgs(part, parts = UNIT_PARTS) {
  return [...(part.serial ? ['--no-parallel'] : []), '--skip', partSkip(part, parts)];
}
// Problems with the part list for these test targets; empty when each target runs in exactly one part.
export function checkUnitParts(targets, parts = UNIT_PARTS) {
  const problems = [];
  for (const target of targets) {
    const runs = parts.filter(p => !new RegExp(partSkip(p, parts)).test(`${target}.x()`)).map(p => p.shard);
    if (runs.length !== 1) problems.push(`${target} runs in ${runs.length} parts (${runs.join(', ')})`);
  }
  for (const target of parts.flatMap(p => p.targets))
    if (!targets.includes(target)) problems.push(`${target} is not a Package.swift test target`);
  return problems;
}

// A timeout (124), lost cleanup (70) or a signal stops the run; an ordinary test failure does not.
const stops = status => status === 124 || status === 70 || status >= 128;
const logLines = file => { try { return fs.readFileSync(file, 'utf8').split('\n'); } catch { return []; } };
const lastRunLine = file => logLines(file).filter(l => /Test run with .* tests/.test(l)).at(-1);
// #1258 fix1 F1: exit 0 alone does not prove that a part ran tests. Its own log must end with a completed Swift Testing
// summary of at least one test; XCTest's "Executed N tests" line is not that evidence. Otherwise the lane exits 66
// (distinct from 65 coverage, 70 cleanup, 75 lock wait and 124 timeout) and the part's shard is not exported.
const NO_TESTS = 66;
// #1258 fix2 F1: only the last line that starts a run summary counts, and it must be a complete passing one, anchored at
// both ends (✔ or ━, singular or plural, optional "with N known issue(s)", final full stop). A later failed or cut-off
// summary is never rescued by an earlier good one. A test that prints a perfect copy of the summary last is out of scope.
const summaryStart = /^(?:\S+ )?Test run with\b/;
const passingSummary = /^[✔━] Test run with (\d+) tests? in \d+ suites? passed after \d+(?:\.\d+)? seconds?(?: with [1-9]\d* known issues?)?\.$/;
const noTestsReason = file => {
  const last = logLines(file).map(line => line.replace(/\r$/, '')).filter(line => summaryStart.test(line)).at(-1);
  if (last === undefined) return 'no completed Swift Testing summary in its log';
  const summary = passingSummary.exec(last);
  if (!summary) return `its last Swift Testing summary is not a complete passing one: ${last}`;
  return Number(summary[1]) > 0 ? null : 'its Swift Testing summary counts 0 tests';
};

const main = () => {
const args = process.argv.slice(2);
if (args.length !== 10 || args[0] !== '--out' || args[2] !== '--timeout-seconds' ||
    args[4] !== '--capture-seconds' || args[6] !== '--grace-seconds' ||
    args[8] !== '--verify-coverage' || !['true', 'false'].includes(args[9])) {
  process.stderr.write('usage: unit-locked.mjs --out PATH --timeout-seconds N --capture-seconds N --grace-seconds N --verify-coverage true|false\n');
  process.exitCode = 64;
} else {
  const [out, timeout, capture, grace, verify] = [args[1], args[3], args[5], args[7], args[9] === 'true'];
  const run = (script, params) => {
    const result = spawnSync(process.execPath, [script, ...params], { cwd: root, env: process.env, stdio: 'inherit' });
    if (result.error) process.stderr.write(`unit-locked: ${result.error.message}\n`);
    // #1258 fix1 M1: a child killed by a signal is 128+signal (it stops the run), not an ordinary failure.
    if (result.status === null && result.signal) return 128 + (os.constants.signals[result.signal] ?? 0);
    return result.status ?? 1;
  };
  const say = line => process.stdout.write(`unit-lane: ${line}\n`);
  let status = verify ? run(atomicVerify, []) : 0, coverageOk = true, stopped;
  for (const part of status === 0 ? UNIT_PARTS : []) {
    if (stopped) { say(`part ${part.shard} not run: ${stopped}`); continue; }
    // Each part starts from an empty profile, so its shard holds only its own counts.
    const cleared = verify ? run(clear, []) : 0;
    if (cleared !== 0) { status ||= cleared; stopped = 'profile not cleared'; say(`part ${part.shard} not run: ${stopped}`); continue; }
    const notBefore = Math.floor(Date.now() / 1000), partOut = path.join(out, part.shard);
    const partStatus = run(watchdog, ['--out', partOut, '--timeout-seconds', timeout,
      '--capture-seconds', capture, '--grace-seconds', grace, '--',
      'swift', 'test', '--package-path', 'Packages/MadoKit', '--scratch-path', coverageAtomicScratchPath, '--enable-code-coverage',
      ...coverageAtomicSwiftArgs, ...partArgs(part)]);
    const log = path.join(partOut, 'test.log');
    say(`part ${part.shard} exit=${partStatus}: ${lastRunLine(log) ?? 'no Test run line'}`);
    if (partStatus !== 0) { status ||= partStatus; if (stops(partStatus)) stopped = `part ${part.shard} exit=${partStatus}`; continue; }
    const noTests = noTestsReason(log);
    if (noTests) { say(`part ${part.shard} ran no tests: ${noTests}`); status ||= NO_TESTS; continue; }
    if (status === 0 && verify && coverageOk)
      coverageOk = run(coverage, ['--out', out, '--shard', part.shard, '--not-before', String(notBefore)]) === 0;
  }
  if (status === 0 && verify && coverageOk) coverageOk = run(coverage, ['--out', out, '--evaluate']) === 0;
  if (status === 0 && verify && !coverageOk) {
    process.stderr.write('unit-locked: coverage verification failed after Swift tests passed\n');
    status = 65;
  }
  process.exitCode = status;
}
};
// Run as a script, not when a test imports the part list (realpath: the fixtures live under a symlinked tmp dir).
const entry = process.argv[1] ? fs.realpathSync(path.resolve(process.argv[1])) : '';
if (entry === fs.realpathSync(fileURLToPath(import.meta.url))) main();
