import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { UNIT_LIMITS } from './unit-lane.mjs';
import { coverageAtomicSwiftArgs, coverageAtomicScratchPath } from '../ci/coverage-atomic.mjs';
import { root, launcher, lock, alive, delay, fixture, run } from './unit-lane.helpers.mjs';

// #1172: the unit-lane family is this file (launcher status, coverage, hang and drain cases), unit-lane-queue.test.mjs (the
// lock queue case) and unit-lane-m1.test.mjs (i632M1 interruption cases); the shared fixture is unit-lane.helpers.mjs.

function captures(f) { return fs.readdirSync(path.join(f.dir, '.build/unit-watchdog')).map(name => path.join(f.dir, '.build/unit-watchdog', name)); }

test('full unit success and ordinary failure preserve output, status and single execution', t => {
  for (const status of [0, 1]) {
    const f = fixture(t); f.env.STATUS = String(status);
    const r = run(f);
    assert.equal(r.status, status, r.stderr);
    assert.match(r.stdout, /normal-output/); assert.match(r.stderr, /normal-stderr/);
    assert.deepEqual(fs.readFileSync(f.env.ATTEMPTS, 'utf8').trim().split('\n').map(JSON.parse),
      [['test', '--package-path', 'Packages/MadoKit', '--scratch-path', coverageAtomicScratchPath, '--enable-code-coverage', ...coverageAtomicSwiftArgs]]);
    assert.match(fs.readFileSync(path.join(captures(f)[0], 'test.log'), 'utf8'), /7 tests/);
  }
});

test('atomic probe, fresh profile cleanup, Swift coverage command and strict evaluation share one lock admission', t => {
  const f = fixture(t);
  f.env.ORDER = path.join(f.dir, 'order');
  for (const [name, marker] of [['package-coverage-clear.mjs', 'clear'], ['package-coverage-local.mjs', 'evaluate']]) {
    fs.writeFileSync(path.join(f.dir, 'scripts/ci', name),
      `import fs from 'node:fs';if(process.env.MADO_HEAVY_LOCK_HELD!=='1')process.exit(23);fs.appendFileSync(process.env.ORDER,${JSON.stringify(marker + '\n')});`);
  }
  const r = run(f, { verifyCoverage: true });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(fs.readFileSync(f.env.ORDER, 'utf8').trim().split('\n'), ['verify', 'clear', 'swift', 'evaluate']);
  assert.deepEqual(fs.readFileSync(f.env.ATTEMPTS, 'utf8').trim().split('\n').map(JSON.parse),
    [['test', '--package-path', 'Packages/MadoKit', '--scratch-path', coverageAtomicScratchPath, '--enable-code-coverage', ...coverageAtomicSwiftArgs]]);
});

test('coverage rejection has a distinct status after the Swift tests pass', t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-clear.mjs'), '');
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-local.mjs'),
    "console.log('Coverage gate: FAIL (invalid evidence)'); process.exitCode = 1;\n");
  const r = run(f, { verifyCoverage: true });
  assert.equal(r.status, 65, r.stderr + r.stdout);
  assert.match(r.stdout, /Test run with 7 tests/);
  assert.match(r.stdout, /Coverage gate: FAIL/);
  assert.match(r.stderr, /coverage verification failed after Swift tests passed/i);
});

test('hung detached helper exits 124, keeps diagnostics and releases the lock', async t => {
  const f = fixture(t); f.env.MODE = 'hang';
  const started = Date.now(), r = run(f);
  assert.equal(r.status, 124, r.stderr);
  assert.ok(Date.now() - started < 60_000, 'bounded test run and cleanup');
  assert.match(r.stderr, /deadline passed/); assert.match(r.stderr, /exit 124 \(timed out\)/);
  const dir = captures(f)[0];
  assert.match(fs.readFileSync(path.join(dir, 'stacks/ps.txt'), 'utf8'), /PID PPID %CPU/);
  const pids = [f.env.LEADER, f.env.HELPER].map(file => Number(fs.readFileSync(file, 'utf8')));
  for (let i = 0; i < 30 && pids.some(alive); i++) await delay(50);
  assert.deepEqual(pids.map(alive), [false, false], 'leader and independent helper are dead');
  assert.equal(fs.readFileSync(f.env.ATTEMPTS, 'utf8').trim().split('\n').length, 1);
  const follower = spawnSync(lock, [process.execPath, '-e', "console.log('admitted')"], { env: f.env, encoding: 'utf8', timeout: 30000 });
  assert.equal(follower.status, 0, follower.stderr); assert.match(follower.stdout, /admitted/);
});

// #672 fix r1 (AC-2): Swift exits green but leaves a descendant that outlives
// the heavy-lock drain; the forced stop must not leave a green package gate.
test('unitDrainExpiryWithSurvivingDescendantHasNoGreenGate', t => {
  const f = fixture(t);
  f.env.MADO_HEAVY_LOCK_DRAIN_SECS = '0.2'; f.env.MADO_HEAVY_LOCK_KILL_GRACE_SECS = '0.1';
  // The watchdog already reaps Swift's own group; a survivor that outlives the
  // drain sits in heavy-lock's root group, here left by the coverage evaluator.
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-clear.mjs'), '');
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-local.mjs'),
    "import fs from 'node:fs'; import cp from 'node:child_process';\n" +
    "const c = cp.spawn(process.execPath, ['-e', 'setInterval(()=>{},1000)'], { stdio: 'ignore' }); c.unref();\n" +
    "fs.writeFileSync(process.env.HELPER, String(c.pid)); console.log('Coverage gate: PASS');\n");
  const r = run(f, { verifyCoverage: true });
  assert.match(r.stderr, /drain timed out/);
  assert.equal(r.status, 70, r.stderr);
  assert.match(r.stderr, /unit-lane: drain expired/);
  assert.equal(alive(Number(fs.readFileSync(f.env.HELPER, 'utf8'))), false);
});

// #672 fix r2 (gpt confirm F1): Swift and coverage exit green, but the private
// cleanup status is missing, malformed, stale or contradictory. Unverified
// cleanup must not leave a green package gate.
test('unitUnattestedStatusWithGreenChildHasNoGreenGate', t => {
  for (const statusFault of ['missing', 'malformed', 'stale', 'contradictory']) {
    const f = fixture(t);
    const r = run(f, { statusFault });
    assert.match(r.stdout, /7 tests/, statusFault);
    assert.equal(r.status, 70, `${statusFault}: ${r.stderr}`);
    assert.match(r.stderr, /unit-lane: cleanup status not attested/, statusFault);
  }
});

test('consecutive invocations keep distinct logs and earlier diagnostic evidence', t => {
  const f = fixture(t); f.env.MARKER = 'first-run';
  assert.equal(run(f).status, 0);
  assert.ok(fs.existsSync(path.join(f.dir, '.build/unit-watchdog')), 'persistent captures created');
  const first = captures(f)[0], before = fs.readFileSync(path.join(first, 'test.log'));
  fs.mkdirSync(path.join(first, 'stacks')); fs.writeFileSync(path.join(first, 'stacks/marker'), 'retained');
  f.env.MARKER = 'second-run'; assert.equal(run(f).status, 0);
  const dirs = captures(f); assert.equal(dirs.length, 2);
  assert.ok(dirs.every(dir => path.basename(dir).startsWith('run-')));
  const second = dirs.find(dir => dir !== first); assert.ok(second);
  assert.deepEqual(fs.readFileSync(path.join(first, 'test.log')), before);
  assert.equal(fs.readFileSync(path.join(first, 'stacks/marker'), 'utf8'), 'retained');
  assert.match(fs.readFileSync(path.join(second, 'test.log'), 'utf8'), /second-run/);
});

test('guardian fixes the production deadline and preserves coverage policy', () => {
  const config = JSON.parse(fs.readFileSync(path.join(root, '.claude/tdd-guardian/config.json'), 'utf8'));
  const unit = config.lanes.find(l => l.name === 'unit');
  assert.equal(unit.command, 'node scripts/tdd/unit-lane.mjs');
  assert.equal(unit.timeoutMs, 9000000);
  assert.deepEqual(UNIT_LIMITS, { timeoutSeconds: 600, captureSeconds: 90, graceSeconds: 15, lockWaitSeconds: 7200 });
  assert.equal(unit.coverageReportCommand, 'node scripts/ci/package-coverage-local.mjs --reuse');
  assert.equal(unit.coverageSummaryPath, 'coverage/package-eligible.lcov');
  assert.deepEqual(config.coverageThresholds, { lines: 100, functions: 100, branches: 0, statements: 100 });
  const lane = config.lanes.find(l => l.name === 'unit-watchdog-node');
  assert.deepEqual(lane.gateOn, ['manual']); assert.equal(lane.coverage, 'none');
  const r = spawnSync(process.execPath, [launcher, '--timeout-seconds', '0.01'], { encoding: 'utf8' });
  assert.equal(r.status, 64); assert.match(r.stderr, /usage/);
});
