import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { once } from 'node:events';
import { spawn, spawnSync } from 'node:child_process';
import { root, fixture } from './owner-gates.helpers.mjs';

const run = (t, mode = 'pass', covered = 2, options = {}) => {
  const f = fixture(t, mode, covered, false, { ...options, args: ['--precheck'] });
  const summaryPath = path.join(f.out, 'run-precheck-summary.txt');
  const summary = fs.existsSync(summaryPath) ? fs.readFileSync(summaryPath, 'utf8') : f.summary;
  return { ...f, summary };
};

test('1198 precheck refuses a foreign script with the full-run identity reason before lanes', t => {
  const foreign = path.join(root, '.agents/skills/mado-delegator/scripts/owner-gates.sh');
  const options = { env: { OWNER: foreign } };
  const quick = run(t, 'pass', 2, options);
  const full = fixture(t, 'pass', 2, true, options);
  assert.equal(quick.result.status, 2, quick.result.stderr);
  assert.equal(full.result.status, 2, full.result.stderr);
  assert.equal(quick.summary, full.summary);
  assert.match(quick.summary, /^refused: preflight: script is not the gated worktree copy$/m);
  assert.deepEqual(fs.readdirSync(quick.out), ['run-precheck-summary.txt']);
});

test('1198 precheck refuses an orphaned lock with the full-run reason before lanes', async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'precheck-orphan-'));
  t.after(() => fs.rmSync(dir, {recursive:true, force:true}));
  const lock = path.join(dir, 'heavy.lock');
  const child = spawn('/usr/bin/python3', ['-c', 'import fcntl,sys,time; f=open(sys.argv[1],"w"); fcntl.flock(f,fcntl.LOCK_EX); print("READY",flush=True); time.sleep(10)', lock], {stdio:['ignore','pipe','pipe']});
  t.after(() => child.kill());
  await once(child.stdout, 'data');
  const owner = fs.readFileSync(new URL('./fixtures/guardian.owner', import.meta.url), 'utf8')
    .replace(/^pid=\d+$/m, `pid=${child.pid}`).replace(/^supervisor=\d+$/m, 'supervisor=999999');
  fs.writeFileSync(`${lock}.guardian-orphan.owner`, owner);
  const options = { env: { MADO_HEAVY_LOCK: lock } };
  const quick = run(t, 'pass', 2, options);
  const full = fixture(t, 'pass', 2, true, options);
  assert.equal(quick.result.status, 2, quick.result.stderr);
  assert.equal(full.result.status, 2, full.result.stderr);
  assert.equal(quick.summary, full.summary);
  assert.match(quick.summary, new RegExp(`^refused: preflight: heavy-lock holder=${child.pid} supervisor=dead$`, 'm'));
  assert.deepEqual(fs.readdirSync(quick.out), ['run-precheck-summary.txt']);
});

test('pre-check runs the package and coverage lanes for a tooling-only diff, with no other lane artifacts', t => {
  const f = run(t, 'pass', 2, { diff: '.agents/skills/mado-delegator/scripts/owner-gates.sh' });
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^mode=precheck$/m);
  assert.match(f.summary, /^swift=0$/m);
  assert.match(f.summary, /^lcov=0$/m);
  assert.match(f.summary, /Package: lines 2\/2; functions 2\/2/);
  assert.equal(fs.readFileSync(f.marker, 'utf8'), 'evaluate\n');
  assert.deepEqual(fs.readdirSync(f.out).sort(), ['run-precheck-lcov.log', 'run-precheck-summary.txt', 'run-precheck-swift.log']);
  assert.equal(fs.existsSync(f.xcodegenMarker), false);
  assert.equal(fs.existsSync(f.xcodeMarker), false);
  assert.equal(fs.existsSync(f.nodeRecords), false);
  assert.doesNotMatch(f.summary, /^DONE$/m);
  assert.match(f.summary, /^PRECHECK_DONE$/m);
});

test('pre-check reports a failed Swift run and does not reuse old coverage', t => {
  const f = run(t, 'fail');
  assert.equal(f.result.status, 1, f.result.stderr);
  assert.match(f.summary, /^swift=1$/m);
  assert.match(f.summary, /^lcov=1$/m);
  assert.match(fs.readFileSync(path.join(f.out, 'run-precheck-lcov.log'), 'utf8'), /coverage skipped: Swift run failed/);
  assert.equal(fs.existsSync(f.marker), false);
});

test('pre-check reports a failed coverage gate after passing Swift', t => {
  const f = run(t, 'pass', 1);
  assert.equal(f.result.status, 1, f.result.stderr);
  assert.match(f.summary, /^swift=0$/m);
  assert.match(f.summary, /^lcov=1$/m);
  assert.match(f.summary, /Coverage gate: FAIL/);
});

test('pre-check cannot become a passing PR Gates row', t => {
  const f = run(t);
  const summaryPath = path.join(f.out, 'run-precheck-summary.txt');
  assert.ok(fs.existsSync(summaryPath), f.result.stderr + f.summary);
  // The harness uses fixture-sha; the PR row reader requires a hexadecimal Git head.
  fs.writeFileSync(summaryPath, f.summary.replace(/^head=fixture-sha$/m, `head=${'a'.repeat(40)}`));
  const rows = spawnSync(process.execPath, [path.join(root, 'scripts/agents/gates-rows.mjs'), summaryPath], { encoding: 'utf8' });
  assert.equal(rows.status, 0, rows.stderr);
  assert.match(rows.stdout, /\| package-tests \| NOT VERIFIED \|/);
  assert.match(rows.stdout, /owner-gates summary incomplete/);
  assert.doesNotMatch(rows.stdout, /\| package-tests \| PASS \|/);
});

test('normal full run retains its binding DONE and unmarked artifact names', t => {
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^DONE$/m);
  assert.doesNotMatch(f.summary, /^mode=precheck$/m);
  assert.match(f.summary, /^swift=0$/m);
  assert.match(f.summary, /^lcov=0$/m);
  assert.ok(fs.existsSync(path.join(f.out, 'run-xcodegen.log')));
  assert.ok(fs.existsSync(path.join(f.out, 'run-summary.txt')));
});
