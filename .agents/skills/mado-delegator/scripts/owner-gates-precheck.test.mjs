import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { root, fixture } from './owner-gates.helpers.mjs';

const run = (t, mode = 'pass', covered = 2, options = {}) => {
  const f = fixture(t, mode, covered, false, { ...options, args: ['--precheck'] });
  const summaryPath = path.join(f.out, 'run-precheck-summary.txt');
  const summary = fs.existsSync(summaryPath) ? fs.readFileSync(summaryPath, 'utf8') : f.summary;
  return { ...f, summary };
};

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
