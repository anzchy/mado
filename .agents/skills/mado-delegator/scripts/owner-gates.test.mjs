// #1170: owner-gates.sh core lanes (selection, coverage, native and App paths). Part of the owner-gates family; the
// shared fixture is in owner-gates.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {
  root, immutableExecutable, fixture
} from './owner-gates.helpers.mjs';
import { RULES_PATH } from '../../mado-verify/scripts/app-facing-rules.mjs';

test('owner node lane runs the name-check tests required by CI', t => {
  const ci = fs.readFileSync(path.join(root, '.github/workflows/ci.yml'), 'utf8');
  assert.match(ci, /run: node --test scripts\/name-checks\/\*\.test\.mjs scripts\/ci\/name-checks-ci\.test\.mjs/);
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr);
  const args = fs.readFileSync(f.nodeMarker, 'utf8').split('\n');
  assert.ok(args.includes('scripts/name-checks/fixture.test.mjs'), args.join('\n'));
  assert.ok(args.includes('scripts/ci/name-checks-ci.test.mjs'), args.join('\n'));
  assert.ok(args.includes('.agents/skills/mado-delegator/scripts/fixture.test.mjs'), args.join('\n'));
});

test('#1210 full gate summary pins three full commit IDs before suite selection', t => {
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr);
  for (const key of ['main-tip', 'merge-base', 'head']) assert.match(f.summary, new RegExp(`^${key}=[0-9a-f]{40}$`, 'm'));
  assert.match(f.summary, /^base=[0-9a-f]{40}$/m);
});

test('D07 rules-only diff runs the retained App group through owner-gates selection', t => {
  const forced = fixture(t, 'pass', 2, true, { diff: RULES_PATH });
  assert.equal(forced.result.status, 0, forced.result.stderr);
  assert.match(forced.summary, /^apptests-retained=0 2\/0$/m);
  assert.doesNotMatch(forced.summary, /^apptests=skip /m);
  for (const file of ['docs/x.md', 'Packages/MadoKit/Sources/MadoCore/A.swift']) {
    const ordinary = fixture(t, 'pass', 2, true, { diff: file });
    assert.equal(ordinary.result.status, 0, ordinary.result.stderr);
    assert.match(ordinary.summary, /^apptests=skip \(no App-facing change\)$/m);
  }
});

test('#1210 default origin/main resolves the same complete range as an explicit main snapshot', t => {
  const explicit = fixture(t);
  const implicit = fixture(t, 'pass', 2, true, { base: 'origin/main' });
  assert.equal(implicit.result.status, 0, implicit.result.stderr);
  for (const key of ['main-tip', 'merge-base', 'head', 'base']) {
    const line = new RegExp(`^${key}=[0-9a-f]{40}$`, 'm');
    assert.match(implicit.summary, line);
    assert.equal(implicit.summary.match(line)[0], explicit.summary.match(line)[0]);
  }
});

test('1119 D external artifact after admission is never truncated at diff or lane write', t => {
  for (const [injectAt, injectArtifact] of [['merge-base', 'diff.nul'], ['preflight', 'xcodegen.log']]) {
    const f = fixture(t, 'pass', 2, true, {injectAt, injectArtifact});
    assert.notEqual(f.result.status, 0, `${injectArtifact}: ${f.summary}`);
    assert.equal(fs.readFileSync(path.join(f.out, `run-${injectArtifact}`), 'utf8'), 'external evidence\n');
    assert.match(f.summary, /refused:|xcodegen=[1-9]/, f.summary);
  }
});

test('1119 D direct separation JSON writer cannot truncate an artifact created after admission', t => {
  const f = fixture(t, 'pass', 2, true, {injectAt: 'node', injectArtifact: 'tdd-separation.json'});
  assert.notEqual(f.result.status, 0, f.summary);
  assert.equal(fs.readFileSync(path.join(f.out, 'run-tdd-separation.json'), 'utf8'), 'external evidence\n');
  assert.match(f.summary, /tdd-separation=error|tdd-separation=[^\n]*[1-9]/, f.summary);
});

test('1119 D stderr-only separation log created after admission is retained', t => {
  const f = fixture(t, 'pass', 2, true, {injectAt: 'node', injectArtifact: 'tdd-separation.log'});
  assert.notEqual(f.result.status, 0, f.summary);
  assert.equal(fs.readFileSync(path.join(f.out, 'run-tdd-separation.log'), 'utf8'), 'external evidence\n');
  assert.match(f.summary, /tdd-separation=error/);
});

test('invalid select output refuses before every lane', t => {
  for (const selectOutput of ['native=0\nagents=0', 'native=maybe\nagents=0\ntdd=0\nnode=1', 'native=0\nnative=1\nagents=0\ntdd=0',
    // #892: the selection has a node line; the old three-line shape and a bad node value are refused.
    'native=0\nagents=0\ntdd=0', 'native=0\nagents=0\ntdd=0\nnode=2', 'native=0\nagents=0\ntdd=0\nnode=yes', 'native=0\nagents=0\ntdd=0\nnode=']) {
    const f = fixture(t, 'pass', 2, true, {selectOutput});
    assert.equal(f.result.status, 2, f.result.stderr);
    assert.match(f.summary, /^owner-gates: refused: invalid suite selection/m);
    assert.doesNotMatch(f.summary, /^DONE$/m);
  }
});

test('free lock with a captured stale owner record reports a fact and continues', t => {
  const f = fixture(t, 'pass', 2, true, {staleOwner:true});
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^preflight: stale-owner-records=1$/m);
  assert.match(f.summary, /^DONE$/m);
});

test('owner reports failure and timeout, rejects old coverage and completes later lanes', t => {
  for (const [mode, status] of [['fail', 1], ['hang', 124]]) {
    const f = fixture(t, mode);
    assert.equal(f.result.status, 1, f.result.stderr);
    assert.match(f.summary, new RegExp(`^swift=${status}$`, 'm'));
    assert.match(f.summary, /^lcov=1$/m);
    assert.match(fs.readFileSync(path.join(f.out, 'run-lcov.log'), 'utf8'), /skipped.*Swift.*failed/i);
    assert.equal(fs.existsSync(f.marker), false, 'coverage tools never consume old profile/report');
    for (const lane of ['xcodegen', 'xcodebuild', 'node', 'ledger', 'diffcheck', 'design']) assert.match(f.summary, new RegExp(`^${lane}=0$`, 'm'));
    assert.match(f.summary, /^apptests=skip \(no App-facing change\)$/m);
    assert.equal(f.summary.match(/^DONE$/gm)?.length, 1);
    if (mode === 'hang') assert.match(fs.readFileSync(path.join(f.out, 'run-swift.log'), 'utf8'), /exit 124 \(timed out\)/);
  }
});

test('missing npm dependencies fail preflight before lanes', t => {
  const f = fixture(t, 'pass', 2, false);
  assert.equal(f.result.status, 2, f.result.stderr);
  assert.match(f.summary, /refused: preflight: missing node_modules/);
  assert.doesNotMatch(f.summary, /^DONE$/m);
});

test('owner normal pass keeps full-suite evidence and applies the strict shared coverage verdict', t => {
  const fixtures = [];
  for (const covered of [2, 1]) {
    const f = fixture(t, 'pass', covered);
    fixtures.push(f);
    assert.equal(f.result.status, covered === 2 ? 0 : 1, f.result.stderr);
    assert.match(f.summary, /^swift=0$/m);
    assert.match(f.summary, new RegExp(`^lcov=${covered === 2 ? 0 : 1}$`, 'm'));
    assert.match(f.summary, new RegExp(`lines ${covered}/2; functions ${covered}/2`));
    assert.match(f.summary, /Test run with 7 tests/); assert.match(f.summary, /^DONE$/m);
    // #1258: the full Package run is two parts; the summary keeps both part lines, not only the last Test run line.
    assert.match(f.summary, /^unit-lane: part non-ui exit=0: ✔ Test run with 7 tests/m);
    assert.match(f.summary, /^unit-lane: part macui exit=0: ✔ Test run with 7 tests/m);
    assert.equal(fs.readFileSync(f.marker, 'utf8'), 'evaluate\n');
  }
  const [high, low] = fixtures;
  assert.notEqual(high.dir, low.dir);
  assert.notEqual(high.env.MADO_HEAVY_LOCK, low.env.MADO_HEAVY_LOCK);
  assert.notEqual(high.marker, low.marker);
  for (const name of ['swift', 'node', 'xcrun', 'npm', 'xcodegen', 'xcodebuild']) {
    const a = path.join(high.dir, 'bin', name), b = path.join(low.dir, 'bin', name);
    const highBody = fs.readFileSync(a, 'utf8'), lowBody = fs.readFileSync(b, 'utf8');
    assert.notEqual(a, b, `${name} keeps a scenario-local command path`);
    assert.ok(fs.lstatSync(a).isSymbolicLink(), `${name} should link to one assessed body`);
    assert.ok(fs.lstatSync(b).isSymbolicLink(), `${name} should link to one assessed body`);
    assert.equal(fs.realpathSync(a), fs.realpathSync(immutableExecutable(name, highBody)));
    assert.equal(fs.realpathSync(b), fs.realpathSync(immutableExecutable(name, lowBody)));
    assert.equal(fs.statSync(a).mode & 0o111, 0o111, `${name} stays executable`);
    assert.equal(fs.statSync(a).mode & 0o222, 0, `${name} shared body is read-only`);
    assert.equal(fs.statSync(b).mode & 0o222, 0, `${name} coverage variant is read-only`);
    if (name === 'node' || name === 'xcrun') {
      assert.notEqual(highBody, lowBody, `${name} 2/2 and 1/2 contents differ`);
      assert.notEqual(fs.realpathSync(a), fs.realpathSync(b), `${name} coverage variants stay separate`);
    } else {
      assert.equal(highBody, lowBody, `${name} contents match`);
      assert.equal(fs.realpathSync(a), fs.realpathSync(b), `${name} shares one body`);
    }
  }
});

test('owner identifies post-test coverage failure and preserves its invalid-evidence report', t => {
  const f = fixture(t, 'coverage-fail', 1);
  assert.equal(f.result.status, 1, f.result.stderr);
  assert.match(f.summary, /^swift=0$/m);
  assert.match(f.summary, /^lcov=1$/m);
  assert.match(f.summary, /coverage failed after Swift tests passed/i);
  assert.match(f.summary, /Coverage gate: FAIL/);
  assert.doesNotMatch(fs.readFileSync(path.join(f.out, 'run-lcov.log'), 'utf8'), /coverage skipped/i);
});

test('tooling-only diff skips native and runs both Node suites', t => {
  const f = fixture(t, 'pass', 2, true, {diff:'docs/guide.md'});
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^swift=skipped \(no native inputs\)$/m);
  assert.match(f.summary, /^lcov=skipped \(no native inputs\)$/m);
  assert.doesNotMatch(f.summary, /^node-agents=skipped /m);
  assert.doesNotMatch(f.summary, /^node-tdd=skipped /m);
  const args = fs.readFileSync(f.nodeMarker, 'utf8');
  assert.match(args, /scripts\/agents\/fixture\.test\.mjs/);
  assert.match(args, /scripts\/tdd\/fixture\.test\.mjs/);
  assert.match(f.summary, /^DONE$/m);
});

test('App-facing diff reuses build-for-testing and optionally runs hosted', t => {
  for (const hosted of [false, true]) {
    const f = fixture(t, 'pass', 2, true, {diff:'App/MadoApp.swift', hosted});
    assert.equal(f.result.status, 0, f.result.stderr);
    assert.equal(fs.readFileSync(f.xcodeMarker, 'utf8'), 'build-for-testing\n');
    assert.match(f.summary, /^apptests-retained=0 2\/0$/m);
    assert.match(f.summary, hosted ? /^apptests-hosted=0$/m : /^apptests-hosted=skipped /m);
    assert.match(f.summary, /^apptests=0$/m);
  }
});
test('1044 retained permission skips propagate separately through owner-gates', t => {
  const f = fixture(t, 'app-permission-skips', 2, true, {diff:'App/MadoApp.swift'});
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^apptests-retained=0 3\/0 skipped-permission=2$/m);
  assert.match(f.summary, /^apptests=0 skipped-permission=2$/m);
  assert.match(f.summary, /^apptests-hosted=skipped .*hosted CI binding/m);
});

test('App zero-count and hosted hang cannot turn into a passing compatibility line', t => {
  for (const mode of ['app-empty', 'app-hosted-hung']) {
    const f = fixture(t, mode, 2, true, {diff:'App/MadoApp.swift', hosted:true});
    assert.equal(f.result.status, 1, f.result.stderr);
    assert.match(f.summary, mode === 'app-empty' ? /^apptests-retained=1 0\/0$/m : /^apptests-hosted=70$/m);
    assert.match(f.summary, mode === 'app-empty' ? /^apptests=1$/m : /^apptests=70$/m);
    assert.match(f.summary, mode === 'app-empty' ? /apptests-retained: exit=1/ : /apptests-hosted: hung/);
    assert.match(f.summary, /^DONE$/m);
  }
});

test('xcodegen runs through scripts/heavy-lock.sh (758)', t => {
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^xcodegen=0$/m);
  assert.equal(fs.readFileSync(f.xcodegenMarker, 'utf8'), 'held=1 generate\n');
});
