// #1170: owner-gates.sh implementer role (#892 WI-1) and the one node rerun (#892 WI-2). Part of the owner-gates family,
// split from owner-gates.test.mjs; the shared fixture is in owner-gates.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {
  fixture, nodeRuns, block, passed, tddFile, agentsFile, records, script
} from './owner-gates.helpers.mjs';

test('892 WI-1 an implementer run skips the node lane on a product-only diff and says so', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift', args: ['--role', 'implementer']});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^role=implementer$/m);
  assert.match(f.summary, /^node=skipped \(implementer run; diff touches no scripts\/, \.agents\/, \.github\/ or \.claude\/ path; the delegator's owner-gates run and GitHub CI cover node\)$/m);
  // #916 WI-4: the one node --test invocation left is the Swift-source scans, not the node lane.
  const scans = fs.existsSync(f.nodeRecords) ? fs.readFileSync(f.nodeRecords, 'utf8').trim().split('\n').map(line => JSON.parse(line)) : [];
  assert.equal(scans.length, 1, 'one node --test invocation: the source scans');
  const [scan, ...rest] = scans;
  assert.deepEqual(rest, [], 'only the source-scan invocation');
  assert.deepEqual(scan.argv.filter(a => !a.startsWith('--')), ['scripts/ci/for-where-ban.test.mjs', 'scripts/name-checks/module-name.test.mjs']);
  for (const lane of ['swift', 'lcov', 'xcodegen', 'xcodebuild', 'apptests-retained', 'apptests', 'source-scans', 'ledger', 'diffcheck', 'design'])
    assert.match(f.summary, new RegExp(`^${lane}=0( |$)`, 'm'), lane);
  assert.match(f.summary, /^DONE$/m);
});

test('892 WI-1 an implementer run on a tooling diff and every delegator run still run the node lane', t => {
  // #892 fix1 WI-4: the role comes from `--role`, not OWNER_GATES_ROLE.
  for (const [diff, args] of [['scripts/ci/foo.mjs', ['--role', 'implementer']], ['.claude/agents/x.md', ['--role', 'implementer']],
    ['', ['--role', 'implementer']],
    ['App/MadoApp.swift', []], ['App/MadoApp.swift', ['--role', 'delegator']]]) {
    const f = fixture(t, 'pass', 2, true, {diff, args});
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.match(f.summary, /^node=0$/m, `${diff} ${args}`);
    assert.equal(nodeRuns(f), 1, `${diff} ${args}`);
    assert.match(f.summary, new RegExp(`^role=${args[1] ?? 'delegator'}$`, 'm'));
  }
});

test('892 WI-1 an unknown --role is refused before any lane', t => {
  const f = fixture(t, 'pass', 2, true, {args: ['--role', 'auditor']});
  assert.equal(f.result.status, 2, f.result.stderr + f.summary);
  assert.match(f.summary, /refused: .*--role auditor/);
  assert.doesNotMatch(f.summary, /^DONE$/m);
  assert.doesNotMatch(f.summary, /^(swift|xcodegen|node)=/m);
});

test('1119 D rerun log created after admission survives and keeps the run failed', t => {
  const f = fixture(t, 'pass', 2, true, {
    injectAt: 'node', injectArtifact: 'node-rerun.log',
    env: script([[1, block([[tddFile, 'first exec, slow']])], [0, passed(1)]])
  });
  assert.equal(f.result.status, 1, f.summary);
  assert.equal(fs.readFileSync(path.join(f.out, 'run-node-rerun.log'), 'utf8'), 'external evidence\n');
  assert.match(f.summary, /^node-rerun=[1-9]/m);
  assert.match(f.summary, /^DONE$/m);
});

test('892 WI-2 an out-of-diff failure reruns only its file once, serially, and a pass is a flake candidate, not green', t => {
  const f = fixture(t, 'pass', 2, true, {env: script([[1, block([[tddFile, 'first exec, slow']])], [0, passed(1)]])});
  assert.equal(f.result.status, 1, 'never silently green: ' + f.result.stderr + f.summary);
  const runs = records(f);
  assert.equal(runs.length, 2, 'attempt 1 and exactly one rerun');
  assert.deepEqual(runs[1].argv, ['--test', '--test-concurrency=4', '--test-reporter=spec', tddFile]);
  assert.deepEqual(runs[1].env, {MADO_HEAVY_LOCK_HELD: '', MADO_HEAVY_CONTROL_FD: '', MADO_HEAVY_FLOCK_EXPECTED: '', MDPRO_HEAVY_LOCK_HELD: ''});
  assert.match(f.summary, /^node=1$/m);
  assert.match(f.summary, /^node-attempt1=1 log=run-node\.log files=scripts\/tdd\/fixture\.test\.mjs$/m);
  assert.match(f.summary, /^node-failed-test=scripts\/tdd\/fixture\.test\.mjs :: first exec, slow$/m);
  assert.match(f.summary, /^node-rerun=0 log=run-node-rerun\.log files=scripts\/tdd\/fixture\.test\.mjs$/m);
  assert.match(f.summary, /^node-verdict=flaky \(attempt1=1 rerun=0\); red until a reviewed disposition is recorded \(exact test, issue, owner, expires, failed attempt run-node\.log\)$/m);
  assert.match(fs.readFileSync(path.join(f.out, 'run-node.log'), 'utf8'), /first exec, slow/, 'the failed attempt is retained');
  assert.match(fs.readFileSync(path.join(f.out, 'run-node-rerun.log'), 'utf8'), /ℹ pass 1/);
  assert.match(f.summary, /^DONE$/m);
});

test('892 WI-2 a rerun that fails, times out on the lock or passes nothing stays red', t => {
  for (const [rerun, code] of [[[1, block([[tddFile, 'first exec, slow']])], 1], [[75, '[heavy-lock] lock wait timed out after 1s\n'], 75],
    [[0, 'ℹ tests 0\nℹ pass 0\nℹ fail 0\n'], 1]]) {
    const f = fixture(t, 'pass', 2, true, {env: script([[1, block([[tddFile, 'first exec, slow']])], rerun])});
    assert.equal(f.result.status, 1, f.summary);
    assert.equal(records(f).length, 2);
    assert.match(f.summary, new RegExp(`^node-rerun=${code} `, 'm'));
    assert.match(f.summary, new RegExp(`^node-verdict=failed \\(attempt1=1 rerun=${code}\\)$`, 'm'));
    assert.doesNotMatch(f.summary, /^node-verdict=flaky/m);
  }
});

test('892 WI-2 two failing files, one flaky and one real: both rerun together and the lane stays failed', t => {
  const f = fixture(t, 'pass', 2, true, {env: script([[1, block([[tddFile, 'flaky'], [agentsFile, 'real']])], [1, block([[agentsFile, 'real']])]])});
  assert.equal(f.result.status, 1, f.summary);
  const runs = records(f);
  assert.equal(runs.length, 2);
  assert.deepEqual(runs[1].argv.slice(3), [agentsFile, tddFile]);
  assert.match(f.summary, /^node-verdict=failed \(attempt1=1 rerun=1\)$/m);
});

test('892 WI-2 an in-diff or unlocated failure never gets a rerun', t => {
  for (const [diff, out, reason] of [[tddFile, block([[tddFile, 'mine']]), 'in-diff=yes'], ['scripts/tdd/other.mjs', block([[tddFile, 'sibling']]), 'in-diff=yes'],
    ['Packages/MadoKit/Sources/MadoCore/Fake.swift', 'crashed\n', 'failing tests unknown']]) {
    const f = fixture(t, 'pass', 2, true, {diff, env: script([[1, out], [0, passed(1)]])});
    assert.equal(f.result.status, 1, f.summary);
    assert.equal(records(f).length, 1, `${diff}: no rerun`);
    assert.match(f.summary, new RegExp(`^node-rerun=skipped \\(${reason}\\)$`, 'm'));
    assert.match(f.summary, /^node-verdict=failed \(attempt1=1; no rerun\)$/m);
    assert.equal(fs.existsSync(path.join(f.out, 'run-node-rerun.log')), false);
  }
});

test('892 WI-2 a passing node lane has no rerun lines', t => {
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.summary);
  assert.equal(records(f).length, 1);
  assert.doesNotMatch(f.summary, /^node-(rerun|verdict|attempt1)/m);
});
