import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { budgetMs, captureDiagnostics, exitStatus, outcome, parseArgs, processTree, sampleTargets, TIMEOUT_STATUS,
  watch } from './test-watchdog.mjs';
import { lastSummary, noTestsReason } from './swift-test-summary.mjs';

const script = fileURLToPath(new URL('./test-watchdog.mjs', import.meta.url));
const tempDir = () => fs.mkdtempSync(path.join(os.tmpdir(), 'watchdog-'));
const alive = pid => { try { process.kill(pid, 0); return true; } catch { return false; } };
// The real-hang tests need `ps` and `sample` (macOS, outside a sandbox that blocks process listing). Spindump is off in
// every test: on a CI runner with passwordless sudo it would otherwise run for real.
const realHang = process.platform !== 'darwin' ? 'needs macOS sample'
  : spawnSync('ps', ['-A', '-o', 'pid=']).status !== 0 ? 'ps is not permitted here' : false;
const watchdog = (args, command) => spawnSync('node', [script, '--no-spindump', ...args, '--', ...command],
  { encoding: 'utf8' });

test('parseArgs takes options before -- and the command after it', () => {
  const options = parseArgs(['--out', 'o', '--timeout-seconds', '5', '--no-spindump', '--match', 'x',
    '--capture-seconds', '40', '--snapshot-seconds', '2', '--', 'swift', 'test', '--', 'y'], {});
  assert.deepEqual(options.command, ['swift', 'test', '--', 'y']);
  assert.equal(options.out, 'o');
  assert.equal(options.timeoutSeconds, 5);
  assert.equal(options.match, 'x');
  assert.equal(options.spindump, false);
  assert.equal(options.captureSeconds, 40);
  assert.equal(options.snapshotSeconds, 2);
  const defaults = parseArgs(['--out', 'o', '--timeout-seconds', '5', '--', 'true'], {});
  assert.deepEqual([defaults.sampleSeconds, defaults.captureSeconds, defaults.graceSeconds, defaults.snapshotSeconds,
    defaults.spindump], [10, 90, 15, 30, true]);
  assert.equal(parseArgs(['--out', 'o', '--timeout-seconds', '5', '--', 'true'],
    { MADO_WATCHDOG_NO_SPINDUMP: '1' }).spindump, false);
});

test('parseArgs rejects a missing command, output, budget or value', () => {
  assert.throws(() => parseArgs(['--out', 'o', '--timeout-seconds', '5']), /usage/);
  assert.throws(() => parseArgs(['--out', 'o', '--timeout-seconds', '5', '--']), /usage/);
  assert.throws(() => parseArgs(['--timeout-seconds', '5', '--', 'true']), /--out/);
  assert.throws(() => parseArgs(['--out', 'o', '--', 'true']), /--timeout-seconds or --deadline-epoch/);
  assert.throws(() => parseArgs(['--out', 'o', '--timeout-seconds', '0', '--', 'true']), /positive/);
  assert.throws(() => parseArgs(['--out', 'o', '--timeout-seconds', 'soon', '--', 'true']), /positive/);
  assert.throws(() => parseArgs(['--out', 'o', '--timeout-seconds', '--', 'true']), /positive|needs a value/);
  assert.throws(() => parseArgs(['--out', 'o', '--wait', '1', '--', 'true']), /unknown option/);
});

test('budgetMs takes the earlier of the timeout and the deadline, never below zero', () => {
  const now = 1_000_000_000;
  assert.equal(budgetMs({ timeoutSeconds: 60 }, now), 60_000);
  assert.equal(budgetMs({ deadlineEpoch: now / 1000 + 30 }, now), 30_000);
  assert.equal(budgetMs({ timeoutSeconds: 60, deadlineEpoch: now / 1000 + 30 }, now), 30_000);
  assert.equal(budgetMs({ timeoutSeconds: 10, deadlineEpoch: now / 1000 + 30 }, now), 10_000);
  assert.equal(budgetMs({ deadlineEpoch: now / 1000 - 5 }, now), 0);
});

const PS = [
  '  1     0 /sbin/launchd',
  ' 10     1 swift test --package-path Packages/MadoKit',
  ' 11    10 /usr/bin/swift-build --build-tests',
  ' 12    10 /Applications/Xcode.app/usr/libexec/swift/pm/swiftpm-testing-helper --test-bundle-path MadoKitPackageTests.xctest',
  ' 13    12 /bin/sh -c child',
  ' 14    10 /usr/bin/xctest MadoKitPackageTests.xctest',
  ' 20     1 unrelated MadoKitPackageTests',
  ' 30     1 swiftpm-testing-helper orphan',
].join('\n');

test('processTree walks descendants only, and sampleTargets prefers the test runner', () => {
  const tree = processTree(PS, 10);
  assert.deepEqual(tree.map(p => p.pid), [10, 11, 12, 14, 13]);
  assert.deepEqual(sampleTargets(tree, 'swiftpm-testing|PackageTests').map(p => p.pid), [12, 14]);
  assert.deepEqual(sampleTargets(tree, 'no-such-runner').map(p => p.pid), [10, 11, 12, 14, 13]);
  assert.deepEqual(processTree(PS, 99).map(p => p.pid), [99], 'an exited root is still listed once');
});

test('exitStatus passes the command status through and maps every signal to 128+n', () => {
  assert.equal(exitStatus({ timedOut: false, code: 0 }), 0);
  assert.equal(exitStatus({ timedOut: false, code: 1 }), 1);
  assert.equal(exitStatus({ timedOut: false, code: 70 }), 70);
  assert.equal(exitStatus({ timedOut: false, code: null, signal: 'SIGKILL' }), 137);
  assert.equal(exitStatus({ timedOut: false, code: null, signal: 'SIGTERM' }), 143);
  assert.equal(exitStatus({ timedOut: false, code: null, signal: 'SIGQUIT' }), 131);
  assert.equal(exitStatus({ timedOut: false, code: null, signal: 'SIGABRT' }), 134);
  assert.equal(exitStatus({ timedOut: false, code: null, signal: 'SIGSEGV' }), 128 + os.constants.signals.SIGSEGV);
  assert.equal(exitStatus({ timedOut: true, code: null, signal: 'SIGTERM' }), TIMEOUT_STATUS);
});

/** A fake process runner on a fake clock: `ps` lists PS, each sample or spindump takes `cost` seconds. */
function fakeRun({ cost, sudo = true, psFails = false }) {
  const clock = { now: 0 }, calls = [];
  const run = (cmd, args, options = {}) => {
    calls.push({ cmd, args, timeout: options.timeout, at: clock.now });
    if (cmd === 'ps') {
      if (psFails) return { status: 1, stdout: '', stderr: 'ps: operation not permitted' };
      if (args[0] === '-A') return { status: 0, stdout: PS, stderr: '' };
      const pid = Number(args.at(-1));
      return { status: 0, stdout: `${pid} 1 0.0 1000 00:10 S ${processTree(PS, pid)[0].command}\n`, stderr: '' };
    }
    if (cmd === 'sudo' && args[1] === 'true') return { status: sudo ? 0 : 1, stdout: '', stderr: '' };
    clock.now += Math.min(cost * 1000, options.timeout);
    fs.writeFileSync(args.at(-1), `report ${cmd} ${args.join(' ')}\n`);
    return { status: 0, stdout: '', stderr: '' };
  };
  return { run, calls, now: () => clock.now };
}

test('the capture phase samples in order within its budget and logs what it skipped', () => {
  const out = tempDir(), lines = [];
  // Two matching processes (12, 14). A 10 s sample costs 12 s, the budget is 30 s: both samples fit (24 s), the
  // spindumps do not (6 s left < 11 s needed).
  const fake = fakeRun({ cost: 12 });
  const result = captureDiagnostics({ root: 10, out, sampleSeconds: 10, captureSeconds: 30,
    match: 'swiftpm-testing|PackageTests', log: line => lines.push(line), run: fake.run, now: fake.now });
  const captures = fake.calls.filter(c => c.cmd === 'sample' || c.args[1] === 'spindump');
  assert.deepEqual(captures.map(c => `${c.cmd} ${c.args[0]}`), ['sample 12', 'sample 14']);
  assert.deepEqual(result.skipped, ['spindump 12', 'spindump 14']);
  assert.match(lines.join('\n'), /capture budget of 30 s spent; skipped spindump 12, spindump 14/);
  assert.doesNotMatch(lines.join('\n'), /spindump of/, 'a skipped capture is not announced as started');
  for (const c of captures) assert.ok(c.timeout <= 30_000 - c.at, `timeout ${c.timeout} at ${c.at}`);
  assert.ok(fake.now() <= 30_000, `capture took ${fake.now()} ms`);
  assert.deepEqual(result.written.map(f => path.basename(f)), ['ps.txt', 'sample-12.txt', 'sample-14.txt']);

  // A call that would run past the budget is cut off at what is left, and later captures are skipped.
  const slow = fakeRun({ cost: 100 });
  const cut = captureDiagnostics({ root: 10, out: tempDir(), sampleSeconds: 10, captureSeconds: 25,
    match: 'swiftpm-testing|PackageTests', log: () => {}, run: slow.run, now: slow.now });
  assert.equal(slow.calls.find(c => c.cmd === 'sample').timeout, 25_000);
  assert.deepEqual(cut.skipped, ['sample 14', 'spindump 12', 'spindump 14']);
  assert.ok(slow.now() <= 25_000, `capture took ${slow.now()} ms`);

  // With room for everything, the samples are followed by spindumps of the same processes, each bounded.
  const fast = fakeRun({ cost: 1 });
  const full = captureDiagnostics({ root: 10, out: tempDir(), sampleSeconds: 10, captureSeconds: 90,
    match: 'swiftpm-testing|PackageTests', log: () => {}, run: fast.run, now: fast.now });
  assert.deepEqual(full.skipped, []);
  assert.deepEqual(full.written.map(f => path.basename(f)),
    ['ps.txt', 'sample-12.txt', 'sample-14.txt', 'spindump-12.txt', 'spindump-14.txt']);
  for (const c of fast.calls.filter(c => c.cmd === 'sample' || c.args[1] === 'spindump')) assert.equal(c.timeout, 30_000);

  // Disabled spindump never asks sudo.
  const off = fakeRun({ cost: 1 });
  captureDiagnostics({ root: 10, out: tempDir(), sampleSeconds: 10, captureSeconds: 90, spindump: false, match: 'x',
    log: () => {}, run: off.run, now: off.now });
  assert.equal(off.calls.some(c => c.cmd === 'sudo'), false);
});

test('a failed ps is reported, written to ps.txt, and leaves only the leader group to signal', () => {
  const out = tempDir(), lines = [];
  const fake = fakeRun({ cost: 1, psFails: true });
  const result = captureDiagnostics({ root: 10, known: [{ pid: 12, command: 'swiftpm-testing-helper' }], out,
    sampleSeconds: 1, captureSeconds: 30, spindump: false, match: 'swiftpm-testing', log: line => lines.push(line),
    run: fake.run, now: fake.now });
  assert.deepEqual(result.tree, [{ pid: 10, command: '' }], 'unverifiable snapshot pids are not signalled');
  assert.match(lines.join('\n'), /ps failed \(status 1\): ps: operation not permitted; only the command's process group/);
  assert.match(fs.readFileSync(path.join(out, 'stacks', 'ps.txt'), 'utf8'), /^# ps failed .*operation not permitted/m);
});

test('a snapshot process is kept only while ps lists it with the same command', () => {
  const fake = fakeRun({ cost: 1 });
  const result = captureDiagnostics({ root: 99, out: tempDir(), sampleSeconds: 1, captureSeconds: 30, spindump: false,
    known: [{ pid: 30, command: 'swiftpm-testing-helper orphan' }, { pid: 20, command: 'some earlier helper' },
      { pid: 77, command: 'gone' }], match: 'swiftpm-testing', log: () => {}, run: fake.run, now: fake.now });
  assert.deepEqual(result.tree.map(p => p.pid), [99, 30]);
});

test('watch falls back to the process group when ps fails, and still stops the command', async () => {
  const out = tempDir(), lines = [];
  const fake = fakeRun({ cost: 0, psFails: true });
  const sampled = [];
  const run = (cmd, args, options) => { if (cmd === 'sample') sampled.push(Number(args[0])); return fake.run(cmd, args, options); };
  const started = Date.now();
  const status = await watch(parseArgs(['--out', out, '--timeout-seconds', '1', '--sample-seconds', '1',
    '--grace-seconds', '1', '--no-spindump', '--', 'sh', '-c', "trap '' TERM; sleep 60"], {}),
    { log: line => lines.push(line), run });
  assert.equal(status, TIMEOUT_STATUS);
  assert.ok(Date.now() - started < 20_000);
  assert.match(lines.join('\n'), /ps failed/);
  assert.match(lines.join('\n'), /sending KILL/);
  assert.equal(sampled.length, 1, 'the leader alone is sampled');
  assert.equal(alive(-sampled[0]), false, 'the leader group is gone');
});

test('a finished command keeps its status and output, with no stacks', () => {
  const out = tempDir();
  const run = watchdog(['--out', out, '--timeout-seconds', '30'], ['sh', '-c', 'echo hello; echo oops >&2; exit 3']);
  assert.equal(run.status, 3);
  assert.match(run.stdout, /hello/);
  assert.match(fs.readFileSync(path.join(out, 'test.log'), 'utf8'), /hello[\s\S]*oops|oops[\s\S]*hello/);
  assert.equal(fs.existsSync(path.join(out, 'stacks')), false);
});

test('a command killed by a signal other than TERM or KILL exits 128+n', () => {
  const run = watchdog(['--out', tempDir(), '--timeout-seconds', '30'], ['sh', '-c', 'kill -QUIT $$']);
  assert.equal(run.status, 128 + os.constants.signals.SIGQUIT, run.stderr);
});

test('a finished command\'s leftover group members are killed', () => {
  const run = watchdog(['--out', tempDir(), '--timeout-seconds', '30'],
    ['sh', '-c', 'sleep 60 >/dev/null 2>&1 & echo $!']);
  assert.equal(run.status, 0, run.stderr);
  const leftover = Number(run.stdout.trim());
  assert.ok(leftover > 0, run.stdout);
  assert.match(run.stderr, /killing what is left of its process group/);
  assert.equal(alive(leftover), false);
});

test('a missing command fails with 127', () => {
  const run = watchdog(['--out', tempDir(), '--timeout-seconds', '5'], ['no-such-command-391']);
  assert.equal(run.status, 127);
  assert.match(run.stderr, /cannot start/);
});

test('a hung command is sampled, recorded and killed with 124', { skip: realHang }, () => {
  const out = tempDir();
  const started = Date.now();
  // The child ignores TERM, so only the KILL after the grace period ends it.
  const run = watchdog(['--out', out, '--timeout-seconds', '1', '--sample-seconds', '1', '--grace-seconds', '1',
    '--match', 'sleep'], ['sh', '-c', "trap '' TERM; echo $$; sleep 60 & wait; sleep 60"]);
  assert.equal(run.status, TIMEOUT_STATUS, run.stderr);
  assert.ok(Date.now() - started < 30_000, 'killed well before the child would finish');
  assert.match(run.stderr, /deadline passed/);
  assert.match(run.stderr, /spindump disabled/);
  assert.match(run.stderr, /sending TERM/);
  assert.match(run.stderr, /sending KILL/);
  // #1263 W-I1: the outcome line comes right before the exit line.
  assert.match(run.stderr, /^watchdog: outcome: incomplete: the deadline passed \(exit 124\)\nwatchdog: exit 124 \(timed out\)$/m);
  const stacks = fs.readdirSync(path.join(out, 'stacks'));
  const ps = fs.readFileSync(path.join(out, 'stacks', 'ps.txt'), 'utf8');
  assert.match(ps, /%CPU RSS/);
  assert.match(ps, /sleep 60/);
  const samples = stacks.filter(name => name.startsWith('sample-'));
  assert.ok(samples.length >= 1, `samples: ${stacks}`);
  assert.match(fs.readFileSync(path.join(out, 'stacks', samples[0]), 'utf8'), /Call graph|Analysis of sampling/);
  assert.equal(alive(-Number(run.stdout.trim())), false, 'no process of the group survives');
});

test('a hung helper in its own process group is killed when the leader exits on TERM', { skip: realHang }, () => {
  const out = tempDir();
  // Like swift test: the leader dies on TERM, its helper runs in a group of its own and ignores TERM.
  const helper = "perl -e 'setpgrp(0, 0); $SIG{TERM} = q(IGNORE); $| = 1; print qq($$\\n); sleep 60; # helper-391'";
  const started = Date.now();
  const run = watchdog(['--out', out, '--timeout-seconds', '1', '--sample-seconds', '1', '--grace-seconds', '1',
    '--match', 'helper-391'], ['sh', '-c', `${helper} & wait`]);
  assert.equal(run.status, TIMEOUT_STATUS, run.stderr);
  // The helper holds the output pipe open, so a watchdog that misses it waits the helper's full 60 s.
  assert.ok(Date.now() - started < 30_000, `took ${Date.now() - started} ms`);
  assert.match(run.stderr, /sending KILL/);
  assert.doesNotMatch(run.stderr, /still alive/);
  assert.ok(fs.readdirSync(path.join(out, 'stacks')).some(name => name.startsWith('sample-')));
  assert.equal(alive(Number(run.stdout.trim())), false, 'the helper does not survive the watchdog');
});

test('a helper orphaned by a leader that exited normally is found by the snapshots and killed', { skip: realHang }, () => {
  const out = tempDir();
  // The leader exits 0 after 2 s; its helper, in a group of its own and reparented to launchd, keeps the pipe open.
  const helper = "perl -e 'setpgrp(0, 0); $SIG{TERM} = q(IGNORE); $| = 1; print qq($$\\n); sleep 60; # orphan-391'";
  const started = Date.now();
  const run = watchdog(['--out', out, '--timeout-seconds', '5', '--sample-seconds', '1', '--grace-seconds', '1',
    '--snapshot-seconds', '0.5', '--match', 'orphan-391'], ['sh', '-c', `${helper} & sleep 2; exit 0`]);
  assert.equal(run.status, TIMEOUT_STATUS, run.stderr);
  assert.ok(Date.now() - started < 30_000, `took ${Date.now() - started} ms`);
  const pid = Number(run.stdout.trim());
  assert.ok(fs.readdirSync(path.join(out, 'stacks')).includes(`sample-${pid}.txt`), run.stderr);
  assert.match(fs.readFileSync(path.join(out, 'stacks', 'ps.txt'), 'utf8'), /orphan-391/);
  assert.equal(alive(pid), false, 'the orphaned helper does not survive the watchdog');
});

// MARK: - #1263: one outcome line per run (matrix .claude/tdd-guardian/tests-20261227-i1263.md, W-* and T-1)

// Verbatim from CI run 52078947033 (package-macui-tests-logs/test.log lines 30236, 30238, 32463-32467, 32472, 32632)
// and from fixtures in the repo (scripts/ci/fixtures/app-a1.txt:447, scripts/tdd/fixtures/xctest-partial-crash.txt:17
// and :24, scripts/tdd/fixtures/xctest-two-assertions.txt:20). MERGE is the llvm-profdata error as SwiftPM printed it,
// spliced into a progress line.
const X0a = "\t Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.000) seconds";
const X0b = "\t Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.032) seconds";
const P0 = "◇ Test case passing 2 arguments source → .preview, folder → false to i444ReturnToGridToolEnabledIffCanReturnAndPressReturns(source:folder:) started.";
const MERGE = "◇ Test case passing 2 arguments source → .preview, folder → true to i444ReturnToGridToolEnabledIffCanReturnAnderror: terminated(1): /Applications/Xcode_26.6.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/llvm-profdata merge -sparse /Users/runner/work/mado/mado/Packages/MadoKit/.build-coverage-atomic/arm64-apple-macosx/debug/codecov/XCTest17158899492912484905_0.14759.profraw /Users/runner/work/mado/mado/Packages/MadoKit/.build-coverage-atomic/arm64-apple-macosx/debug/codecov/XCTest17158899492912484905_0.14826.profraw '/Users/runner/work/mado/mado/Packages/MadoKit/.build-coverage-atomic/arm64-apple-macosx/debug/codecov/Swift Testing17158899492912484905_0.22685.profraw' '/Users/runner/work/mado/mado/Packages/MadoKit/.build-coverage-atomic/arm64-apple-macosx/debug/codecov/Swift Testing17158899492912484905_0.17420.profraw' '/Users/runner/work/mado/mado/Packages/MadoKit/.build-coverage-atomic/arm64-apple-macosx/debug/codecov/Swift Testing17158899492912484905_0.15951.profraw' '/Users/runner/work/mado/mado/Packages/MadoKit/.build-coverage-atomic/arm64-apple-macosx/debug/codecov/Swift Testing17158899492912484905_0.14832.profraw' -o /Users/runner/work/mado/mado/Packages/MadoKit/.build-coverage-atomic/arm64-apple-macosx/debug/codecov/default.profdata output:";
const WARN = "    warning: /Users/runner/work/mado/mado/Packages/MadoKit/.build-coverage-atomic/arm64-apple-macosx/debug/codecov/Swift Testing17158899492912484905_0.15951.profraw: invalid instrumentation profile data (file header is corrupt)";
const NOMERGE = "    error: no profile can be merged";
const TAIL = "PressReturns(source:folder:) started.";
const P1 = "✔ Test i444ReturnToGridToolEnabledIffCanReturnAndPressReturns(source:folder:) with 8 test cases passed after 0.241 seconds.";
const PASS = "✔ Test run with 954 tests in 26 suites passed after 328.570 seconds.";
const FAIL = "✘ Test run with 187 tests in 2 suites failed after 244.025 seconds with 1 issue.";
const XFAIL1 = "\t Executed 1 test, with 1 failure (0 unexpected) in 0.030 (0.031) seconds";
const XFAIL2 = "\t Executed 1 test, with 2 failures (0 unexpected) in 0.097 (0.097) seconds";
const ZERO = "✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.";
// Derived, not verbatim: a second damaged profile the merge line really names, and a cut-off summary.
const WARN2 = WARN.replace('0.15951', '0.17420');
const CUT = PASS.slice(0, -1);
const BLOCK = [MERGE, WARN, NOMERGE, TAIL];
const REAL = [X0a, X0b, P0, ...BLOCK, P1, PASS].join('\n') + '\n';
const DAMAGED = 'Swift Testing17158899492912484905_0.15951.profraw';
const join = lines => lines.length ? lines.join('\n') + '\n' : '';
const START = { code: 127, error: Error('spawn x ENOENT') };

// W-U1: one row per outcome, and the edges between neighbouring rows.
const ROWS = [
  ['u1', REAL, { code: 1 }, `tests passed, coverage merge failed (exit 1): ${DAMAGED}`],
  ['u2', join([X0a, X0b, P0, P1, PASS]), { code: 0 }, 'tests passed (exit 0)'],
  ['u3', REAL, { code: 0 }, 'tests passed (exit 0)'],
  ['u4', join([P0, P1, PASS]), { code: 70 }, 'tests passed, then the command failed (exit 70)'],
  ['u5', join([P0, WARN, P1, PASS]), { code: 1 }, 'tests passed, then the command failed (exit 1)'],
  ['u6', join([P0, MERGE, NOMERGE, TAIL, PASS]), { code: 1 }, 'tests passed, coverage merge failed (exit 1)'],
  ['u7', join([MERGE, WARN, WARN2, WARN, NOMERGE, TAIL, PASS]), { code: 1 },
    `tests passed, coverage merge failed (exit 1): ${DAMAGED}, Swift Testing17158899492912484905_0.17420.profraw`],
  ['u8', join([P0, ...BLOCK, FAIL]), { code: 1 }, 'tests failed (exit 1)'],
  ['u9', join([XFAIL1, ZERO]), { code: 1 }, 'tests failed (exit 1)'],
  ['u10', join([XFAIL2, PASS]), { code: 0 }, 'tests failed (exit 0)'],
  ['u11', join([FAIL, PASS]), { code: 0 }, 'tests passed (exit 0)'],
  ['u12', join([PASS, FAIL]), { code: 0 }, 'tests failed (exit 0)'],
  ['u13', join([P0, ...BLOCK]), { code: 1 }, 'incomplete: no completed Swift Testing summary in its log (exit 1)'],
  ['u14', '', { code: 0 }, 'incomplete: no completed Swift Testing summary in its log (exit 0)'],
  ['u15', join([ZERO]), { code: 0 }, 'incomplete: its Swift Testing summary counts 0 tests (exit 0)'],
  ['u16', join([P0, CUT]), { code: 0 },
    `incomplete: its last Swift Testing summary is not a complete passing one: ${CUT} (exit 0)`],
  ['u17', REAL, { timedOut: true, code: null, signal: 'SIGTERM' }, 'incomplete: the deadline passed (exit 124)'],
  ['u18', REAL, { code: null, signal: 'SIGKILL' }, 'incomplete: ended by SIGKILL (exit 137)'],
  ['u19', join([FAIL]), { code: null, signal: 'SIGQUIT' }, 'incomplete: ended by SIGQUIT (exit 131)'],
  ['u20', '', START, 'incomplete: the command did not start (exit 127)'],
  ['u21', [P0, P1, PASS].join('\r\n') + '\r\n', { code: 0 }, 'tests passed (exit 0)'],
];

test('#1263 W-U1: outcome names each way a run can end', () => {
  for (const [row, log, input, want] of ROWS) assert.equal(outcome({ log, ...input }), want, row);
});

test('#1263 W-P1: the first matching row wins over the whole domain, and (exit N) is the watchdog status', () => {
  const terminations = [
    ...[0, 1, 70].map(code => ({ kind: 'normal', input: { code } })),
    { kind: 'timeout', input: { timedOut: true, signal: 'SIGTERM', code: null } },
    { kind: 'signal', input: { signal: 'SIGKILL', code: null } },
    { kind: 'signal', input: { signal: 'SIGTERM', code: 0 } }, // a signal the watchdog received, merged in
    { kind: 'start', input: START },
  ];
  const summaries = { PASS, FAIL, CUT, ZERO, none: null };
  let cases = 0;
  for (const { kind, input } of terminations) for (const [name, summary] of Object.entries(summaries))
    for (const xfail of [false, true]) for (const merge of [false, true]) {
      const log = join([X0a, P0, ...(xfail ? [XFAIL1] : []), ...(merge ? BLOCK : []), P1, ...(summary ? [summary] : [])]);
      const status = exitStatus(input);
      // The precedence list as data: [applies, prefix].
      const table = [
        [kind === 'timeout', 'incomplete: the deadline passed'],
        [kind === 'signal', 'incomplete: ended by '],
        [kind === 'start', 'incomplete: the command did not start'],
        [name === 'FAIL' || xfail, 'tests failed'],
        [name !== 'PASS', 'incomplete: '],
        [status === 0, 'tests passed ('],
        [merge, 'tests passed, coverage merge failed'],
        [true, 'tests passed, then the command failed'],
      ];
      const prefix = table.find(([applies]) => applies)[1];
      const out = outcome({ log, ...input });
      const label = JSON.stringify({ input, name, xfail, merge });
      assert.ok(out.startsWith(prefix), `${label}: ${out}`);
      const exit = /\(exit (\d+)\)(: .*)?$/.exec(out);
      assert.ok(exit, `${label}: ${out}`);
      assert.equal(Number(exit[1]), status, label);
      cases += 1;
    }
  assert.equal(cases, 7 * 5 * 2 * 2);
});

test('#1263 W-P2: termination ignores the log; a merge block or a failed last summary moves only the right rows', () => {
  const logs = ROWS.filter(([row]) => !['u17', 'u18', 'u19', 'u20'].includes(row));
  for (const t of [{ timedOut: true, signal: 'SIGTERM', code: null }, { signal: 'SIGKILL', code: null }, START]) {
    const seen = new Set(logs.map(([, log]) => outcome({ log, ...t })));
    assert.equal(seen.size, 1, `${JSON.stringify(t)}: ${[...seen]}`);
  }
  for (const [row, log, input] of logs) {
    const own = outcome({ log, ...input });
    const lines = log.replace(/\n$/, '').split('\n');
    for (let i = 0; i <= lines.length; i += 1) {
      const inserted = join([...lines.slice(0, i), ...BLOCK, ...lines.slice(i)]);
      // A run with the merge error but no warning (u6) gains the block's warning, so the profile is then named.
      const named = own.startsWith('tests passed, then the command failed') || own === `tests passed, coverage merge failed (exit ${input.code})`;
      const want = named ? `tests passed, coverage merge failed (exit ${input.code}): ${DAMAGED}` : own;
      assert.equal(outcome({ log: inserted, ...input }), want, `${row} block at ${i}`);
    }
    assert.equal(outcome({ log: log + FAIL + '\n', ...input }), `tests failed (exit ${input.code})`, `${row} + FAIL`);
  }
});

test('#1263 T-1: the shared summary rule on real lines', () => {
  const rows = [
    ['a', [PASS], PASS, null],
    ['b', [], undefined, 'no completed Swift Testing summary in its log'],
    ['c', [ZERO], ZERO, 'its Swift Testing summary counts 0 tests'],
    ['d', [FAIL], FAIL, `its last Swift Testing summary is not a complete passing one: ${FAIL}`],
    ['e', [PASS + '\r'], PASS, null],
    ['f', [FAIL, PASS, "Test Suite 'Selected tests' passed at 2026-12-27 08:15:37.606."], PASS, null],
  ];
  for (const [row, lines, last, reason] of rows) {
    assert.equal(lastSummary(lines), last, row);
    assert.equal(noTestsReason(lines), reason, row);
  }
});

// W-E*: the real watchdog around a node command that writes the fixture in one write, then exits or signals itself.
// The fixture goes through a file: a 5 MB environment variable is over the exec size limit.
const fake = (out, text, code, then = `process.exit(Number(process.env.I1263_CODE))`) => {
  const fixture = path.join(tempDir(), 'fixture.txt');
  fs.writeFileSync(fixture, text);
  return spawnSync(process.execPath, [script, '--no-spindump', '--out', out, '--timeout-seconds', '30', '--',
    process.execPath, '-e', `process.stdout.write(require('fs').readFileSync(process.env.I1263_FIXTURE), () => ${then})`],
  { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, env: { ...process.env, I1263_FIXTURE: fixture, I1263_CODE: String(code) } });
};
const watchdogLines = r => r.stderr.split('\n').filter(l => l.startsWith('watchdog: '));
const endsWith = (r, text, status, label) => {
  const lines = watchdogLines(r);
  assert.deepEqual(lines.slice(-2), [`watchdog: outcome: ${text}`, `watchdog: exit ${status}`], label);
  assert.equal(lines.filter(l => l.startsWith('watchdog: outcome:')).length, 1, label);
};

test('#1263 W-E1: the real merge failure is named, and the job stays red', () => {
  const out = tempDir();
  const r = fake(out, REAL, 1);
  assert.equal(r.status, 1, r.stderr);
  endsWith(r, `tests passed, coverage merge failed (exit 1): ${DAMAGED}`, 1);
  assert.equal(fs.readFileSync(path.join(out, 'test.log'), 'utf8'), REAL, 'test.log is the command output, unchanged');
});

test('#1263 W-E2..E5: passed, failed, killed and not started each get their own line', () => {
  const passed = fake(tempDir(), join([X0a, X0b, P0, P1, PASS]), 0);
  assert.equal(passed.status, 0, passed.stderr);
  endsWith(passed, 'tests passed (exit 0)', 0, 'passed');
  const failed = fake(tempDir(), join([P0, ...BLOCK, FAIL]), 1);
  assert.equal(failed.status, 1, failed.stderr);
  endsWith(failed, 'tests failed (exit 1)', 1, 'failed');
  const killed = fake(tempDir(), REAL, 0, `process.kill(process.pid, 'SIGKILL')`);
  assert.equal(killed.status, 137, killed.stderr);
  endsWith(killed, 'incomplete: ended by SIGKILL (exit 137)', 137, 'killed');
  const missing = watchdog(['--out', tempDir(), '--timeout-seconds', '5'], ['no-such-command-1263']);
  assert.equal(missing.status, 127);
  assert.match(missing.stderr, /cannot start/);
  endsWith(missing, 'incomplete: the command did not start (exit 127)', 127, 'did not start');
});

test('#1263 W-E6, W-E8: the whole log is read, after it is complete', () => {
  const big = (P0 + '\n').repeat(30_000) + REAL;
  const out = tempDir();
  const tail = fake(out, big, 1);
  assert.equal(tail.status, 1, tail.stderr);
  endsWith(tail, `tests passed, coverage merge failed (exit 1): ${DAMAGED}`, 1, 'large log');
  assert.equal(fs.statSync(path.join(out, 'test.log')).size, Buffer.byteLength(big));
  const early = fake(tempDir(), XFAIL1 + '\n' + (P0 + '\n').repeat(30_000) + PASS + '\n', 0);
  assert.equal(early.status, 0, early.stderr);
  endsWith(early, 'tests failed (exit 0)', 0, 'an early XCTest failure');
});

test('#1263 W-E7: the status never depends on what the command printed', () => {
  const fixtures = { REAL, passed: join([X0a, X0b, P0, P1, PASS]), failed: join([P0, ...BLOCK, FAIL]), empty: '' };
  for (const code of [0, 1, 3, 70]) for (const [name, text] of Object.entries(fixtures)) {
    const r = fake(tempDir(), text, code);
    assert.equal(r.status, code, `${name} ${code}: ${r.stderr}`);
    const lines = watchdogLines(r);
    assert.equal(lines.at(-1), `watchdog: exit ${code}`, `${name} ${code}`);
    assert.match(lines.at(-2), new RegExp(`^watchdog: outcome: .*\\(exit ${code}\\)(: .*)?$`), `${name} ${code}`);
    assert.equal(lines.filter(l => l.startsWith('watchdog: outcome:')).length, 1, `${name} ${code}`);
  }
});

// W-I*: in process, with ps failing so only the command's own group is ever signalled.
// The interrupt path asks /bin/ps; the fake runner only knows `ps`.
const psFailing = (cmd, args, options) =>
  fakeRun({ cost: 0, psFails: true }).run(cmd === '/bin/ps' ? 'ps' : cmd, args, options);

test('#1263 W-I1: a timed-out run is incomplete even when its log holds a passing summary', async () => {
  const out = tempDir(), lines = [];
  const command = ['-e', `process.stdout.write(${JSON.stringify(join([P0, P1, PASS]))}); setInterval(() => {}, 1e6)`];
  const status = await watch(parseArgs(['--out', out, '--timeout-seconds', '1', '--sample-seconds', '1',
    '--grace-seconds', '1', '--no-spindump', '--', process.execPath, ...command], {}),
  { log: line => lines.push(line), run: psFailing });
  assert.equal(status, TIMEOUT_STATUS);
  assert.deepEqual(lines.slice(-2), ['watchdog: outcome: incomplete: the deadline passed (exit 124)',
    'watchdog: exit 124 (timed out)']);
});

test('#1263 W-I2: a run the watchdog was told to stop is incomplete, whatever the command exited with', async () => {
  const out = tempDir(), lines = [];
  const command = ['-e', `process.on('SIGTERM', () => process.exit(0)); ` +
    `process.stdout.write(${JSON.stringify(join([P0, P1, PASS]))}); setInterval(() => {}, 1e6)`];
  const running = watch(parseArgs(['--out', out, '--timeout-seconds', '30', '--grace-seconds', '1', '--no-spindump',
    '--', process.execPath, ...command], {}), { log: line => lines.push(line), run: psFailing });
  const logFile = path.join(out, 'test.log'), until = Date.now() + 10_000;
  while (!(fs.existsSync(logFile) && fs.readFileSync(logFile, 'utf8').includes(PASS)) && Date.now() < until)
    await new Promise(resolve => setTimeout(resolve, 25));
  process.emit('SIGTERM');
  const status = await running;
  assert.equal(status, 128 + os.constants.signals.SIGTERM);
  assert.deepEqual(lines.slice(-2), ['watchdog: outcome: incomplete: ended by SIGTERM (exit 143)', 'watchdog: exit 143']);
});
