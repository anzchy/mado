import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { UNIT_LIMITS } from './unit-lane.mjs';
import { coverageAtomicSwiftArgs, coverageAtomicScratchPath } from '../ci/coverage-atomic.mjs';
import { root, launcher, lock, alive, delay, fixture, run, coverageFixture } from './unit-lane.helpers.mjs';
import { UNIT_PARTS, partSkip, partArgs, checkUnitParts } from './unit-locked.mjs';

// #1172: the unit-lane family is this file (launcher status, coverage, hang and drain cases), unit-lane-queue.test.mjs (the
// lock queue case) and unit-lane-m1.test.mjs (i632M1 interruption cases); the shared fixture is unit-lane.helpers.mjs.

function captures(f) { return fs.readdirSync(path.join(f.dir, '.build/unit-watchdog')).map(name => path.join(f.dir, '.build/unit-watchdog', name)); }
// #1258: the full run is two `swift test` processes, as CI runs them: non-UI in parallel, then MacUI serially.
const base = ['test', '--package-path', 'Packages/MadoKit', '--scratch-path', coverageAtomicScratchPath, '--enable-code-coverage', ...coverageAtomicSwiftArgs];
const nonUiArgs = [...base, '--skip', 'MadoMacUITests\\.'];
const macUiArgs = [...base, '--no-parallel', '--skip', '(MadoCoreTests|MadoApplicationTests|MadoInfrastructureTests)\\.'];
const attempts = f => fs.readFileSync(f.env.ATTEMPTS, 'utf8').trim().split('\n').map(JSON.parse);
const partLine = (shard, status, count) => new RegExp(`^unit-lane: part ${shard} exit=${status}: ${status ? '✘' : '✔'} Test run with ${count} tests in 1 suite`, 'm');
function recordingCoverage(f, { exportFails = '' } = {}) {
  f.env.ORDER = path.join(f.dir, 'order'); f.env.COVERAGE_ARGS = path.join(f.dir, 'coverage-args');
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-clear.mjs'),
    "import fs from 'node:fs';if(process.env.MADO_HEAVY_LOCK_HELD!=='1')process.exit(23);fs.appendFileSync(process.env.ORDER,'clear\\n');");
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-local.mjs'),
    "import fs from 'node:fs';if(process.env.MADO_HEAVY_LOCK_HELD!=='1')process.exit(23);const a=process.argv.slice(2);" +
    "fs.appendFileSync(process.env.COVERAGE_ARGS,JSON.stringify(a)+'\\n');const s=a[a.indexOf('--shard')+1];" +
    "fs.appendFileSync(process.env.ORDER,(a.includes('--evaluate')?'evaluate':'export '+s)+'\\n');" +
    `if(a.includes('--shard')&&s===${JSON.stringify(exportFails)})process.exitCode=1;`);
}
// A missing file reads as empty, so a missing part log fails its assertion rather than the read.
const text = file => fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
const order = f => fs.readFileSync(f.env.ORDER, 'utf8').trim().split('\n');

test('full unit success and ordinary failure preserve output, status and single execution', t => {
  for (const status of [0, 1]) {
    const f = fixture(t); f.env.STATUS = String(status);
    const r = run(f);
    assert.equal(r.status, status, r.stderr);
    assert.match(r.stdout, /normal-output/); assert.match(r.stderr, /normal-stderr/);
    assert.deepEqual(attempts(f), [nonUiArgs, macUiArgs]);
    assert.match(text(path.join(captures(f)[0], 'non-ui/test.log')), /7 tests/);
    assert.match(text(path.join(captures(f)[0], 'macui/test.log')), /3 tests/);
    assert.match(r.stdout, partLine('non-ui', status, 7)); assert.match(r.stdout, partLine('macui', status, 3));
  }
});

test('unitPartsMatchCiJobsAndRunEveryPackageTestTargetOnce', () => {
  const workflow = fs.readFileSync(path.join(root, '.github/workflows/ci.yml'), 'utf8');
  const job = id => workflow.match(new RegExp(String.raw`^  ${id}:\n([\s\S]*?)(?=^  [a-z][a-z0-9-]*:\n|$(?![\s\S]))`, 'm'))?.[1] ?? '';
  const ci = { 'non-ui': job('package-tests'), macui: job('package-macui-tests') };
  assert.deepEqual(UNIT_PARTS.map(p => p.shard), ['non-ui', 'macui']);
  for (const part of UNIT_PARTS) {
    const skips = [...ci[part.shard].matchAll(/--skip '([^']+)'/g)].map(m => m[1]);
    assert.deepEqual(skips, [partSkip(part)], `${part.shard}: one --skip, the same as ci.yml`);
    assert.equal(/--no-parallel/.test(ci[part.shard]), part.serial, `${part.shard}: serial as in ci.yml`);
  }
  assert.deepEqual(partArgs(UNIT_PARTS[0]), ['--skip', 'MadoMacUITests\\.']);
  assert.deepEqual(partArgs(UNIT_PARTS[1]), ['--no-parallel', '--skip', '(MadoCoreTests|MadoApplicationTests|MadoInfrastructureTests)\\.']);
  const targets = [...fs.readFileSync(path.join(root, 'Packages/MadoKit/Package.swift'), 'utf8')
    .matchAll(/\.testTarget\(\s*name:\s*"([^"]+)"/g)].map(m => m[1]);
  assert.equal(targets.length, 4, 'Package.swift test targets read');
  assert.deepEqual(checkUnitParts(targets), []);
  // A new target that no part names would run in both parts; a part list that skips a target everywhere runs it nowhere.
  assert.match(checkUnitParts([...targets, 'MadoNewTests']).join('\n'), /MadoNewTests runs in 2 parts \(non-ui, macui\)/);
  const nowhere = [{ shard: 'a', targets: ['X'], serial: false }, { shard: 'b', targets: ['X'], serial: true }];
  assert.match(checkUnitParts(['X'], nowhere).join('\n'), /X runs in 0 parts/);
  assert.match(checkUnitParts(targets.filter(t => t !== 'MadoMacUITests')).join('\n'), /MadoMacUITests is not a Package\.swift test target/);
});

test('a failing part never stops the other part and the first failing status is the lane status', t => {
  for (const [nonUi, macUi, expected] of [[1, 0, 1], [0, 2, 2], [3, 2, 3]]) {
    const f = fixture(t); f.env.STATUS_NONUI = String(nonUi); f.env.STATUS_MACUI = String(macUi);
    const r = run(f);
    assert.equal(r.status, expected, `${nonUi}/${macUi}: ${r.stderr}`);
    assert.deepEqual(attempts(f), [nonUiArgs, macUiArgs], `${nonUi}/${macUi}`);
    assert.match(r.stdout, partLine('non-ui', nonUi, 7)); assert.match(r.stdout, partLine('macui', macUi, 3));
  }
});

// #1258 fix1 F1: exit 0 alone is no proof that a part ran tests. A part passes only with a completed Swift Testing summary
// of at least one test in its own log; XCTest's "Executed N tests" line is not that evidence. Otherwise the lane is 66.
test('a part without a completed Swift Testing summary of at least one test fails the lane with 66 and exports no shard', t => {
  for (const [part, shard] of [['NONUI', 'non-ui'], ['MACUI', 'macui']]) for (const summary of ['zero', 'none']) {
    const f = fixture(t); f.env[`SUMMARY_${part}`] = summary; recordingCoverage(f);
    const r = run(f, { verifyCoverage: true }), label = `${shard} ${summary}`;
    assert.equal(r.status, 66, `${label}: ${r.stderr}`);
    assert.match(r.stdout, new RegExp(`^unit-lane: part ${shard} ran no tests: ${summary === 'zero'
      ? 'its Swift Testing summary counts 0 tests' : 'no completed Swift Testing summary in its log'}$`, 'm'), label);
    assert.deepEqual(attempts(f), [nonUiArgs, macUiArgs], `${label}: the other part still runs`);
    assert.deepEqual(order(f), part === 'NONUI' ? ['verify', 'clear', 'swift', 'clear', 'swift']
      : ['verify', 'clear', 'swift', 'export non-ui', 'clear', 'swift'], `${label}: no shard of that part, no evaluation`);
    assert.doesNotMatch(r.stderr, /coverage verification failed/i, label);
  }
  // Without coverage too; an earlier test failure keeps its own status.
  const plain = fixture(t); plain.env.SUMMARY_MACUI = 'zero';
  assert.equal(run(plain).status, 66);
  const first = fixture(t); first.env.STATUS_NONUI = '1'; first.env.SUMMARY_MACUI = 'none';
  const r = run(first);
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stdout, /^unit-lane: part macui ran no tests: no completed Swift Testing summary in its log$/m);
});

// #1258 fix2 F1: only the last "Test run with" line of a part's own log counts, and it must be a complete passing Swift
// Testing summary (✔ or ━, at least one test, final full stop). A later failed or cut-off summary is not rescued by an
// earlier good one. The real formats below are taken from local logs.
const good = '✔ Test run with 954 tests in 26 suites passed after 106.2 seconds.';
const known = '━ Test run with 2128 tests in 43 suites passed after 15.0 seconds with 2 known issues.';
const failed = '✘ Test run with 7 tests in 1 suite failed after 0.1 seconds.';
const cutOff = '✔ Test run with 7 tests in 1 su';
test('a part passes only when the last Swift Testing summary of its log is a complete passing one', t => {
  const refused = [
    ['failed with exit 0', [failed]],
    ['real failed format with exit 0', ['✘ Test run with 2128 tests in 43 suites failed after 15.0 seconds with 3 issues (including 2 known issues).']],
    ['no final full stop', ['✔ Test run with 7 tests in 1 suite passed after 0.1 seconds']],
    ['different leading symbol', ['◇ Test run with 7 tests in 1 suite passed after 0.1 seconds.']],
    ['no leading symbol', ['Test run with 7 tests in 1 suite passed after 0.1 seconds.']],
    ['trailing text after the full stop', [good + ' extra']],
    ['good, then a failed summary', [good, failed]],
    ['good, then a cut-off summary', [known, cutOff]],
  ];
  for (const [part, shard] of [['NONUI', 'non-ui'], ['MACUI', 'macui']]) for (const [label, lines] of refused) {
    const f = fixture(t); f.env[`SUMMARY_${part}`] = 'lines'; f.env[`SUMMARY_LINES_${part}`] = JSON.stringify(lines);
    recordingCoverage(f);
    const r = run(f, { verifyCoverage: true }), what = `${shard} ${label}`;
    assert.equal(r.status, 66, `${what}: ${r.stderr}`);
    const found = lines.at(-1).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    assert.match(r.stdout, new RegExp(`^unit-lane: part ${shard} ran no tests: its last Swift Testing summary is not a complete passing one: ${found}$`, 'm'), what);
    assert.deepEqual(order(f), part === 'NONUI' ? ['verify', 'clear', 'swift', 'clear', 'swift']
      : ['verify', 'clear', 'swift', 'export non-ui', 'clear', 'swift'], `${what}: no shard of that part, no evaluation`);
  }
  const accepted = [
    ['plain passing format', [good]],
    ['known issues format', [known]],
    ['one known issue', ['━ Test run with 2128 tests in 43 suites passed after 15.0 seconds with 1 known issue.']],
    ['singular test, suite and second', ['✔ Test run with 1 test in 1 suite passed after 1 second.']],
    ['an earlier failed summary, then a passing last one', [failed, known]],
  ];
  for (const [label, lines] of accepted) {
    const f = fixture(t); f.env.SUMMARY_NONUI = 'lines'; f.env.SUMMARY_LINES_NONUI = JSON.stringify(lines);
    f.env.SUMMARY_MACUI = 'lines'; f.env.SUMMARY_LINES_MACUI = JSON.stringify(lines);
    recordingCoverage(f);
    const r = run(f, { verifyCoverage: true });
    assert.equal(r.status, 0, `${label}: ${r.stdout}\n${r.stderr}`);
    assert.doesNotMatch(r.stdout, /ran no tests/, label);
    assert.deepEqual(order(f), ['verify', 'clear', 'swift', 'export non-ui', 'clear', 'swift', 'export macui', 'evaluate'], label);
  }
});

// #1258 fix1 M1: a watchdog killed by a signal is 128+signal (SIGKILL 137), like a timeout it stops the run.
test('a watchdog killed by a signal keeps 128 plus the signal and stops the run', t => {
  const f = fixture(t); f.env.MODE_NONUI = 'kill-watchdog';
  const r = run(f);
  assert.equal(r.status, 137, r.stderr + r.stdout);
  assert.equal(attempts(f).length, 1, 'the MacUI part does not run');
  assert.match(r.stdout, /^unit-lane: part non-ui exit=137: no Test run line$/m);
  assert.match(r.stdout, /^unit-lane: part macui not run: part non-ui exit=137$/m);
});

test('the lane outer limit covers both parts at their production limits', () => {
  const unit = JSON.parse(fs.readFileSync(path.join(root, '.claude/tdd-guardian/config.json'), 'utf8')).lanes.find(l => l.name === 'unit');
  assert.equal(UNIT_PARTS.length, 2);
  const perPart = UNIT_LIMITS.timeoutSeconds + UNIT_LIMITS.captureSeconds + UNIT_LIMITS.graceSeconds;
  // Two parts at their worst plus the full lock wait leave at least 5 minutes for the probe, clears, exports and evaluation.
  assert.ok(UNIT_PARTS.length * perPart + UNIT_LIMITS.lockWaitSeconds + 300 <= unit.timeoutMs / 1000,
    `${UNIT_PARTS.length} x ${perPart} s + ${UNIT_LIMITS.lockWaitSeconds} s within ${unit.timeoutMs / 1000} s`);
});

test('atomic probe, fresh profile cleanup, Swift coverage command and strict evaluation share one lock admission', t => {
  const f = fixture(t); recordingCoverage(f);
  const r = run(f, { verifyCoverage: true });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(order(f), ['verify', 'clear', 'swift', 'export non-ui', 'clear', 'swift', 'export macui', 'evaluate']);
  assert.deepEqual(attempts(f), [nonUiArgs, macUiArgs]);
  const [nonUi, macUi, evaluate] = fs.readFileSync(f.env.COVERAGE_ARGS, 'utf8').trim().split('\n').map(JSON.parse);
  const out = captures(f)[0];
  for (const [args, shard] of [[nonUi, 'non-ui'], [macUi, 'macui']]) {
    assert.deepEqual(args.slice(0, 5), ['--out', out, '--shard', shard, '--not-before'], shard);
    assert.match(args[5], /^\d{10}$/, shard); assert.equal(args.length, 6, shard);
  }
  assert.ok(Number(macUi[5]) >= Number(nonUi[5]), 'the MacUI shard is not older than the non-UI one');
  assert.deepEqual(evaluate, ['--out', out, '--evaluate']);
});

test('a shard is exported only after its tests pass and its export failure is 65 without evaluation', t => {
  for (const [env, exportFails, expected, steps] of [
    [{ STATUS_NONUI: '1' }, '', 1, ['verify', 'clear', 'swift', 'clear', 'swift']],
    [{ STATUS_MACUI: '1' }, '', 1, ['verify', 'clear', 'swift', 'export non-ui', 'clear', 'swift']],
    [{}, 'non-ui', 65, ['verify', 'clear', 'swift', 'export non-ui', 'clear', 'swift']],
    [{}, 'macui', 65, ['verify', 'clear', 'swift', 'export non-ui', 'clear', 'swift', 'export macui']],
  ]) {
    const f = fixture(t); Object.assign(f.env, env); recordingCoverage(f, { exportFails });
    const r = run(f, { verifyCoverage: true });
    const label = JSON.stringify(env) + exportFails;
    assert.equal(r.status, expected, `${label}: ${r.stderr}`);
    assert.deepEqual(order(f), steps, label);
    assert.deepEqual(attempts(f), [nonUiArgs, macUiArgs], label);
    if (expected === 65) assert.match(r.stderr, /coverage verification failed after Swift tests passed/i, label);
    else assert.doesNotMatch(r.stderr, /coverage verification failed/i, label);
  }
});

test('coverage rejection has a distinct status after the Swift tests pass', t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-clear.mjs'), '');
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-local.mjs'),
    "console.log('Coverage gate: FAIL (invalid evidence)'); process.exitCode = 1;\n");
  const r = run(f, { verifyCoverage: true });
  assert.equal(r.status, 65, r.stderr + r.stdout);
  assert.match(r.stdout, /Test run with 7 tests/); assert.match(r.stdout, /Test run with 3 tests/);
  assert.match(r.stdout, /Coverage gate: FAIL/);
  assert.match(r.stderr, /coverage verification failed after Swift tests passed/i);
});

// #1258 WI-2: the real local coverage scripts export one shard per part and evaluate their merge, like CI.
const shardMeta = (out, shard) => JSON.parse(text(path.join(out, 'coverage', shard, 'metadata.json')) || '{}');
const pointerFile = f => path.join(f.dir, 'coverage/local-unit-current.json');
function staleProfile(f) {
  const codecov = path.join(f.dir, coverageAtomicScratchPath, 'arm64-apple-macosx/debug/codecov');
  fs.mkdirSync(codecov, { recursive: true }); fs.writeFileSync(path.join(codecov, 'default.profdata'), 'left over');
}

test('local coverage exports one shard per part and a gap in one part is covered by the other', t => {
  const f = coverageFixture(t); staleProfile(f);
  f.env.HITS_NONUI = JSON.stringify({ MadoMacUI: 0 }); f.env.HITS_MACUI = JSON.stringify({ MadoCore: 0, MadoInfrastructure: 0 });
  const r = run(f, { verifyCoverage: true });
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.match(r.stdout, /Coverage gate: PASS/);
  // Each part starts without a profile: the left-over one and the non-UI part's are both cleared first.
  assert.deepEqual(text(f.env.PROFILES).trim().split('\n'), ['non-ui false', 'macui false']);
  const out = captures(f)[0], [nonUi, macUi] = ['non-ui', 'macui'].map(shard => shardMeta(out, shard));
  assert.deepEqual([nonUi.shard, macUi.shard], ['non-ui', 'macui']);
  assert.deepEqual([nonUi.commit, macUi.commit], [f.sha, f.sha]);
  assert.match(String(nonUi.runId), /^[1-9]\d*$/); assert.equal(macUi.runId, nonUi.runId);
  const pointer = JSON.parse(text(pointerFile(f)) || '{}');
  assert.deepEqual(pointer, { input: path.join(out, 'coverage'), commit: f.sha, runId: nonUi.runId, attempt: 1 });
  assert.match(text(path.join(f.dir, 'coverage/package-report.md')), /Coverage gate: PASS/);
  const reuse = f.local(['--reuse']);
  assert.equal(reuse.status, 0, reuse.stderr); assert.match(reuse.stdout, /Coverage gate: PASS/);
});

test('local coverage fails for a gap in both parts, a stale part profile, or a missing or foreign shard', t => {
  const both = coverageFixture(t);
  both.env.HITS_NONUI = both.env.HITS_MACUI = JSON.stringify({ MadoCore: 0 });
  const gap = run(both, { verifyCoverage: true });
  assert.equal(gap.status, 65, gap.stderr); assert.match(gap.stdout, /Coverage gate: FAIL/);
  assert.equal(fs.existsSync(pointerFile(both)), false, 'no pointer to a failing evaluation');
  assert.equal(both.local(['--reuse']).status, 1);

  const stale = coverageFixture(t); stale.env.STALE_MACUI = '1';
  const old = run(stale, { verifyCoverage: true });
  assert.equal(old.status, 65, old.stderr); assert.match(old.stderr, /profile is stale/);
  assert.equal(fs.existsSync(path.join(captures(stale)[0], 'coverage/non-ui/metadata.json')), true, 'the non-UI shard was exported');
  assert.equal(fs.existsSync(pointerFile(stale)), false);

  const f = coverageFixture(t);
  assert.equal(run(f, { verifyCoverage: true }).status, 0);
  const out = captures(f)[0], macui = path.join(out, 'coverage/macui/metadata.json'), saved = text(macui);
  const foreign = (edit, pattern) => {
    fs.writeFileSync(macui, JSON.stringify(edit(JSON.parse(saved))));
    const r = f.local(['--out', out, '--evaluate']);
    assert.equal(r.status, 1, r.stdout); assert.match(r.stderr, pattern);
    assert.equal(fs.existsSync(pointerFile(f)), false, `${pattern}: pointer invalidated`);
  };
  foreign(meta => ({ ...meta, runId: String(Number(meta.runId) + 1) }), /macui run provenance mismatch/);
  foreign(meta => ({ ...meta, commit: 'b'.repeat(40) }), /macui commit provenance mismatch/);
  fs.rmSync(path.join(out, 'coverage/macui'), { recursive: true });
  const missing = f.local(['--out', out, '--evaluate']);
  assert.equal(missing.status, 1); assert.match(missing.stderr, /macui artifact missing/);
});

test('local coverage takes the MacUI shard only after the non-UI shard of the same run', t => {
  const f = coverageFixture(t), out = path.join(f.dir, '.build/unit-watchdog/run-direct');
  fs.mkdirSync(out, { recursive: true });
  const first = f.local(['--out', out, '--shard', 'macui', '--not-before', '1']);
  assert.equal(first.status, 1); assert.match(first.stderr, /export the non-ui shard first/);
  for (const [bad, pattern] of [[['--out', out, '--shard', 'all', '--not-before', '1'], /unknown shard: all/],
    [['--out', out, '--shard', 'non-ui'], /usage/], [['--evaluate'], /usage/]]) {
    const r = f.local(bad);
    assert.equal(r.status, 1, bad.join(' ')); assert.match(r.stderr, pattern, bad.join(' '));
  }
});

test('hung detached helper exits 124, keeps diagnostics and releases the lock', async t => {
  const f = fixture(t); f.env.MODE = 'hang';
  const started = Date.now(), r = run(f);
  assert.equal(r.status, 124, r.stderr);
  assert.ok(Date.now() - started < 60_000, 'bounded test run and cleanup');
  assert.match(r.stderr, /deadline passed/); assert.match(r.stderr, /exit 124 \(timed out\)/);
  const dir = captures(f)[0];
  assert.match(text(path.join(dir, 'non-ui/stacks/ps.txt')), /PID PPID %CPU/);
  assert.match(r.stdout, /^unit-lane: part non-ui exit=124: no Test run line$/m);
  assert.match(r.stdout, /^unit-lane: part macui not run: part non-ui exit=124$/m);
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
  const first = captures(f)[0], before = text(path.join(first, 'non-ui/test.log'));
  fs.mkdirSync(path.join(first, 'stacks')); fs.writeFileSync(path.join(first, 'stacks/marker'), 'retained');
  f.env.MARKER = 'second-run'; assert.equal(run(f).status, 0);
  const dirs = captures(f); assert.equal(dirs.length, 2);
  assert.ok(dirs.every(dir => path.basename(dir).startsWith('run-')));
  const second = dirs.find(dir => dir !== first); assert.ok(second);
  assert.deepEqual(text(path.join(first, 'non-ui/test.log')), before);
  assert.equal(fs.readFileSync(path.join(first, 'stacks/marker'), 'utf8'), 'retained');
  assert.match(text(path.join(second, 'non-ui/test.log')), /second-run/);
  assert.match(text(path.join(second, 'macui/test.log')), /second-run/);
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
