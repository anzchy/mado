// #1170: owner-gates.sh implementer source scans (#916 WI-4) and the node-lane concurrency (#1164). Part of the
// owner-gates family, split from owner-gates.test.mjs; the shared fixture is in owner-gates.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import {
  fixture, block, passed, tddFile, records, script, forWhere, guarded, concurrencyOf
} from './owner-gates.helpers.mjs';

test('916 WI-4 a for-where loop in a product-only diff fails the implementer gate through the source scans', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/New.swift', args: ['--role', 'implementer'], realScans: {'App/New.swift': forWhere}});
  assert.equal(f.result.status, 1, 'the gate fails: ' + f.result.stderr + f.summary);
  assert.match(f.summary, /^node=skipped \(implementer run;/m);
  assert.match(f.summary, /^source-scans=1 files=scripts\/ci\/for-where-ban\.test\.mjs,scripts\/name-checks\/module-name\.test\.mjs$/m);
  const scanLog = path.join(f.out, 'run-source-scans.log');
  assert.ok(fs.existsSync(scanLog), 'source-scan log written');
  assert.match(fs.readFileSync(scanLog, 'utf8'), /issue #358: replace for … where with a leading guard: App\/New\.swift:1/);
  assert.ok(f.summary.indexOf('\nsource-scans=') < f.summary.indexOf('\nDONE'), 'reported before DONE');
  assert.match(f.summary, /^DONE$/m);
});

test('916 WI-4 the same diff without the banned loop passes the source scans; the delegator run has no separate scan lane', t => {
  const clean = fixture(t, 'pass', 2, true, {diff: 'App/New.swift', args: ['--role', 'implementer'], realScans: {'App/New.swift': guarded}});
  assert.equal(clean.result.status, 0, clean.result.stderr + clean.summary);
  assert.match(clean.summary, /^source-scans=0 files=/m);
  // The delegator's (and a tooling-diff implementer's) full node lane already contains the scans.
  for (const [diff, args] of [['App/New.swift', []], ['scripts/ci/foo.mjs', ['--role', 'implementer']]]) {
    const f = fixture(t, 'pass', 2, true, {diff, args});
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.match(f.summary, /^node=0$/m);
    assert.doesNotMatch(f.summary, /^source-scans=/m, `${diff} ${args}`);
  }
});

test('916 WI-4 a missing source-scan file fails closed instead of passing', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/New.swift', args: ['--role', 'implementer'], realScans: {'App/New.swift': guarded}});
  fs.rmSync(path.join(f.dir, 'scripts/name-checks/module-name.test.mjs'));
  // #1119 D: one prefix is one run; the rerun starts from an empty output directory.
  fs.rmSync(f.out, { recursive: true, force: true });
  const again = spawnSync('/bin/zsh', [path.join(f.dir, 'invoke.zsh')], {env: f.env, cwd: f.dir, encoding: 'utf8', timeout: 90_000});
  const summary = fs.existsSync(path.join(f.out, 'run-summary.txt')) ? fs.readFileSync(path.join(f.out, 'run-summary.txt'), 'utf8') : '';
  assert.equal(again.status, 1, again.stderr + summary);
  assert.match(summary, /^source-scans=70 /m);
  const log = path.join(f.out, 'run-source-scans.log');
  assert.ok(fs.existsSync(log), 'source-scan log written');
  assert.match(fs.readFileSync(log, 'utf8'), /missing source scan: scripts\/name-checks\/module-name\.test\.mjs/);
});
test('1164 the node lane and its rerun default to --test-concurrency=4 and the summary records it', t => {
  const f = fixture(t, 'pass', 2, true, {env: script([[1, block([[tddFile, 'first exec, slow']])], [0, passed(1)]])});
  assert.equal(f.result.status, 1, f.result.stderr + f.summary);
  const runs = records(f);
  assert.equal(runs.length, 2, 'attempt 1 and its rerun');
  for (const run of runs) assert.deepEqual(concurrencyOf(run), ['--test-concurrency=4'], run.argv.join(' '));
  assert.match(f.summary, /^node-concurrency=4$/m);
  assert.equal(f.summary.match(/^node-concurrency=/gm).length, 1, 'one node-concurrency line');
  assert.match(f.summary, /^DONE$/m);
});

test('1164 OWNER_GATES_NODE_CONCURRENCY overrides the node lane and its rerun with the same value', t => {
  for (const value of ['1', '2', '8']) {
    const f = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_NODE_CONCURRENCY: value, ...script([[1, block([[tddFile, 'first exec, slow']])], [0, passed(1)]])}});
    assert.equal(f.result.status, 1, `${value}: ${f.result.stderr}${f.summary}`);
    const runs = records(f);
    assert.equal(runs.length, 2, `${value}: attempt 1 and its rerun`);
    for (const run of runs) assert.deepEqual(concurrencyOf(run), [`--test-concurrency=${value}`], `${value}: ${run.argv.join(' ')}`);
    assert.deepEqual(runs[1].argv, ['--test', `--test-concurrency=${value}`, '--test-reporter=spec', tddFile]);
    assert.match(f.summary, new RegExp(`^node-concurrency=${value}$`, 'm'));
    assert.match(f.summary, /^DONE$/m);
  }
});

test('1164 an empty OWNER_GATES_NODE_CONCURRENCY means the default 4', t => {
  const f = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_NODE_CONCURRENCY: ''}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  const runs = records(f);
  assert.equal(runs.length, 1);
  assert.deepEqual(concurrencyOf(runs[0]), ['--test-concurrency=4']);
  assert.match(f.summary, /^node-concurrency=4$/m);
});

test('1164 an implementer run\'s source scans use the same concurrency', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift', args: ['--role', 'implementer'], env: {OWNER_GATES_NODE_CONCURRENCY: '3'}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  const runs = records(f);
  assert.equal(runs.length, 1, 'only the source scans');
  assert.deepEqual(concurrencyOf(runs[0]), ['--test-concurrency=3']);
  assert.match(f.summary, /^node-concurrency=3$/m);
});

test('1164 an invalid OWNER_GATES_NODE_CONCURRENCY is refused before any lane, never clamped', t => {
  for (const value of ['0', '9', '10', '-1', '1.5', '04', ' 4', '4 ', 'abc', 'four', '4x']) {
    const f = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_NODE_CONCURRENCY: value}});
    assert.equal(f.result.status, 2, `${JSON.stringify(value)}: ${f.result.stderr}${f.summary}`);
    assert.ok(f.result.stderr.includes(`owner-gates: OWNER_GATES_NODE_CONCURRENCY must be an integer from 1 to 8 (got '${value}')`), `${JSON.stringify(value)}: ${f.result.stderr}`);
    assert.equal(f.summary, '', `${JSON.stringify(value)}: no summary is written`);
    assert.equal(records(f).length, 0, `${JSON.stringify(value)}: no node --test ran`);
    assert.equal(fs.existsSync(f.xcodegenMarker), false, `${JSON.stringify(value)}: no lane ran`);
  }
});
