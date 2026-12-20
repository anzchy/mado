// #1170: owner-gates.sh #892 review and fix1 cases (rerun lock and names, caller role, non-ASCII paths, --role). Part of the
// owner-gates family, split from owner-gates.test.mjs; the shared fixture is in owner-gates.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { spawnSync } from 'node:child_process';
import { fixtureEnv } from '../../../../scripts/tdd/fixture-env.mjs';
import {
  owner, fixture, nodeRuns, block, passed, tddFile, records, script
} from './owner-gates.helpers.mjs';

test('892 review the rerun holds the shared heavy lock, and test names are written verbatim', t => {
  const name = String.raw`name with \n node=0 and \c cut`;
  const f = fixture(t, 'pass', 2, true, {env: {...script([[1, block([[tddFile, name]])], [0, passed(1)]]), PROBE_COMPETITOR: '1'}});
  assert.equal(f.result.status, 1, f.summary);
  const runs = records(f);
  assert.equal(runs.length, 2);
  // A second lane on the same heavy.lock waited and timed out while the rerun ran: the rerun held the lock.
  assert.equal(runs[1].competitor.status, 75, runs[1].competitor.stderr);
  assert.equal(fs.existsSync(f.competitorMarker), false);
  assert.ok(f.summary.split('\n').includes(`node-failed-test=${tddFile} :: ${name}`), f.summary);
  assert.equal(f.summary.match(/^node=/gm).length, 1, 'no injected node= line');
});

// #892 fix1: an implementer's owner-gates run (OWNER_GATES_ROLE=implementer) runs this file in its node lane; the fixture's
// own owner-gates run must not inherit that role, or it would skip the node lane every other test here expects.
test('892 fix1 fixture ignores the caller OWNER_GATES_ROLE', t => {
  const saved = process.env.OWNER_GATES_ROLE;
  t.after(() => { if (saved === undefined) delete process.env.OWNER_GATES_ROLE; else process.env.OWNER_GATES_ROLE = saved; });
  process.env.OWNER_GATES_ROLE = 'implementer';
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^role=delegator$/m);
  assert.match(f.summary, /^node=0$/m);
});

// #892 fix1 WI-1 (gpt F1 / opus M1): a non-ASCII path is read from `git diff -z`, not Git's quoted display form, so it
// selects the node lane for an implementer and the App-facing lanes for App/ paths.
test('892 fix1 WI-1 non-ASCII paths select the node lane and the App-facing build', t => {
  const tooling = fixture(t, 'pass', 2, true, {diff: 'scripts/测试.test.mjs', args: ['--role', 'implementer']});
  assert.equal(tooling.result.status, 0, tooling.result.stderr + tooling.summary);
  assert.match(tooling.summary, /^node=0$/m);
  assert.equal(nodeRuns(tooling), 1);
  const app = fixture(t, 'pass', 2, true, {diff: 'App/视图.swift'});
  assert.equal(app.result.status, 0, app.result.stderr + app.summary);
  assert.match(fs.readFileSync(app.xcodeMarker, 'utf8'), /^build-for-testing$/m);
  assert.match(app.summary, /^apptests-retained=0 /m);
});

// #892 fix1 WI-4 (gpt F4 / opus L4): an implementer run is chosen by an explicit `--role implementer` argument. An
// OWNER_GATES_ROLE left in the delegator's shell is ignored with a warning, so the delegator's run never skips node.
test('892 fix1 WI-4 an ambient OWNER_GATES_ROLE=implementer is ignored with a warning; the run is the delegator\'s', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift', env: {OWNER_GATES_ROLE: 'implementer'}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^role=delegator$/m);
  assert.match(f.summary, /^role-env-ignored=implementer \(OWNER_GATES_ROLE is not read; pass --role implementer\)$/m);
  assert.match(f.result.stderr, /owner-gates: warning: OWNER_GATES_ROLE=implementer ignored/);
  assert.match(f.summary, /^node=0$/m);
  assert.equal(nodeRuns(f), 1);
});

test('892 fix1 WI-4 --role needs implementer or delegator, and the positional arguments still follow', t => {
  for (const args of [['--role', 'Implementer'], ['--role', 'IMPLEMENTER'], ['--role', 'implementer,delegator']]) {
    const f = fixture(t, 'pass', 2, true, {args});
    assert.equal(f.result.status, 2, `${args}: ${f.result.stderr}${f.summary}`);
    assert.match(f.summary, /refused: --role .* is not implementer or delegator/, `${args}`);
    assert.doesNotMatch(f.summary, /^DONE$/m, `${args}`);
  }
  // A bare --role (no value, no positional arguments) is a usage error before any summary.
  const bare = spawnSync('/bin/zsh', [owner, '--role'], {encoding: 'utf8', env: fixtureEnv({})});
  assert.equal(bare.status, 2);
  assert.match(bare.stdout, /^usage: owner-gates\.sh \[--role implementer\|delegator\] <worktree>/);
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift', args: ['--role', 'implementer'], env: {OWNER_GATES_ROLE: 'delegator'}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^role=implementer$/m);
  assert.match(f.summary, /^node=skipped /m);
});
