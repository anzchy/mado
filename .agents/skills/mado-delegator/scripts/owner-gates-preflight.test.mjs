// #1170: owner-gates.sh node-lane inventory (#750), load preflight (#760) and the shared heavy lock (#891). Part of the
// owner-gates family, split from owner-gates.test.mjs; the shared fixture is in owner-gates.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import {
  root, fixture, records
} from './owner-gates.helpers.mjs';

test('750 node lane runs scripts/ci and the mado-verify tests and names its exceptions', t => {
  for (const diff of ['docs/guide.md', 'App/MadoApp.swift']) {
    const f = fixture(t, 'pass', 2, true, {diff});
    assert.equal(f.result.status, 0, f.result.stderr);
    const args = fs.readFileSync(f.nodeMarker, 'utf8').split('\n');
    for (const file of ['scripts/ci/for-where-ban.test.mjs', 'scripts/ci/name-checks-ci.test.mjs', '.agents/skills/mado-verify/tests/fixture.test.mjs',
      'scripts/ledger/fixture.test.mjs', 'scripts/name-checks/fixture.test.mjs', '.agents/skills/mado-delegator/scripts/fixture.test.mjs'])
      assert.ok(args.includes(file), `${diff}: ${file} in ${args.join(' ')}`);
    assert.equal(args.filter(a => a === 'scripts/ci/name-checks-ci.test.mjs').length, 1, 'each file once');
    assert.match(f.summary, /^node-excepted=\d+ /m);
  }
});

test('760 load preflight writes the facts, refuses over a threshold before any lane, and only notes unreadable facts', t => {
  const under = fixture(t, 'pass', 2, true, {env: {}});
  assert.equal(under.result.status, 0, under.result.stderr);
  assert.match(under.summary, /^load=4\.2 mem_free=55% pressure=1$/m);
  assert.match(under.summary, /^competing-heavy=101:swift-frontend$/m);
  assert.match(under.summary, /^DONE$/m);
  for (const [env, reason] of [[{FAKE_LOADAVG: '{ 23.40 9.00 5.00 }'}, /load 23\.4 over OWNER_GATES_MAX_LOAD=6/],
    [{FAKE_MEM_LEVEL: '9'}, /mem_free 9% under OWNER_GATES_MIN_MEM_FREE=25/], [{FAKE_PRESSURE: '4'}, /pressure 4 over OWNER_GATES_MAX_PRESSURE=1/],
    [{OWNER_GATES_MAX_LOAD: '3'}, /load 4\.2 over OWNER_GATES_MAX_LOAD=3/]]) {
    const over = fixture(t, 'pass', 2, true, {env, diff: 'App/MadoApp.swift'});
    assert.equal(over.result.status, 2, `${JSON.stringify(env)} ${over.result.stderr}`);
    assert.match(over.summary, /^refused: preflight: /m);
    assert.match(over.summary, /^result=no evidence$/m);
    assert.match(over.summary, reason);
    assert.match(over.summary, /^load=\S+ mem_free=\S+ pressure=\S+$/m);
    assert.doesNotMatch(over.summary, /^DONE$/m);
    assert.doesNotMatch(over.summary, /^(swift|xcodegen|xcodebuild|node|design)=/m, 'no lane ran');
    for (const marker of [over.nodeMarker, over.xcodeMarker, over.xcodegenMarker]) assert.equal(fs.existsSync(marker), false, marker);
  }
  const unreadable = fixture(t, 'pass', 2, true, {env: {FAKE_LOADAVG: 'unreadable', FAKE_MEM_LEVEL: 'unreadable', FAKE_PRESSURE: 'unreadable'}});
  assert.equal(unreadable.result.status, 0, unreadable.result.stderr);
  assert.match(unreadable.summary, /^load=unknown mem_free=unknown pressure=unknown$/m);
  assert.equal(unreadable.summary.match(/^preflight-note: .+ unreadable; no refusal on it$/gm)?.length, 3);
  assert.match(unreadable.summary, /^DONE$/m);
});

test('760 explicit off override records bypass while still reporting facts and competitors', t => {
  const f=fixture(t,'pass',2,true,{env:{MADO_GATES_PREFLIGHT:'off',FAKE_LOADAVG:'{ 23.40 9.00 5.00 }',FAKE_MEM_LEVEL:'9',FAKE_PRESSURE:'4'}});
  assert.equal(f.result.status,0,f.result.stderr);
  assert.match(f.summary,/^preflight-guard=off$/m);
  assert.match(f.summary,/^load=23\.4 mem_free=9% pressure=4$/m);
  assert.match(f.summary,/^competing-heavy=101:swift-frontend$/m);
  assert.match(f.summary,/^DONE$/m);
});

test('fix1 a native-only diff still runs the scripts/agents and scripts/tdd suites CI runs on every PR', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift'});
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.doesNotMatch(f.summary, /^node-agents=skipped /m);
  assert.doesNotMatch(f.summary, /^node-tdd=skipped /m);
  const args = fs.readFileSync(f.nodeMarker, 'utf8').split('\n');
  for (const file of ['scripts/agents/fixture.test.mjs', 'scripts/tdd/fixture.test.mjs']) assert.ok(args.includes(file), `${file} in ${args.join(' ')}`);
});

test('fix1 the summary records the thresholds in force when one is set by environment', t => {
  const set = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_MAX_LOAD: '999', OWNER_GATES_MIN_MEM_FREE: '5'}});
  assert.equal(set.result.status, 0, set.result.stderr);
  assert.match(set.summary, /^load=4\.2 mem_free=55% pressure=1\nlimits=999\/5%\/1$/m);
  const refused = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_MAX_LOAD: '3'}});
  assert.equal(refused.result.status, 2, refused.result.stderr);
  assert.match(refused.summary, /^limits=3\/25%\/1$/m);
  const defaults = fixture(t, 'pass', 2, true, {env: {}});
  assert.doesNotMatch(defaults.summary, /^limits=/m);
});

// #891: owner-gates runs its node lane under the heavy lock, so this file can inherit the lane's supervision
// handoff and timing overrides. A fixture launches its own top-level lock and must not see them.
test('891 fixture ignores the caller lock supervision and timing overrides', t => {
  const inherited = {MADO_HEAVY_LOCK_HELD: '1', MADO_HEAVY_CONTROL_FD: '99', MADO_HEAVY_FLOCK_EXPECTED: '1',
    MDPRO_HEAVY_LOCK_HELD: '1', MADO_HEAVY_LOCK_EXEC_SECS: '0'};
  const saved = Object.fromEntries(Object.keys(inherited).map(name => [name, process.env[name]]));
  t.after(() => { for (const [name, value] of Object.entries(saved)) { if (value === undefined) delete process.env[name]; else process.env[name] = value; } });
  Object.assign(process.env, inherited);
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^xcodegen=0$/m);
  assert.equal(fs.readFileSync(f.xcodegenMarker, 'utf8'), 'held=1 generate\n');
  assert.match(f.summary, /^DONE$/m);
});

test('891 fixture also drops the private status channel and wait override of its caller', t => {
  const inherited = {MADO_HEAVY_STATUS_DIR: '/nonexistent', MADO_HEAVY_ATTEST_FD: '99', MADO_HEAVY_LOCK_WAIT_SECS: 'abc'};
  const saved = Object.fromEntries(Object.keys(inherited).map(name => [name, process.env[name]]));
  t.after(() => { for (const [name, value] of Object.entries(saved)) { if (value === undefined) delete process.env[name]; else process.env[name] = value; } });
  Object.assign(process.env, inherited);
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^xcodegen=0$/m);
  assert.equal(fs.readFileSync(f.xcodegenMarker, 'utf8'), 'held=1 generate\n');
  assert.match(f.summary, /^DONE$/m);
});

test('891 node lane holds the shared heavy lock once, at the default concurrency (#1164), without the lock handoff', t => {
  const f = fixture(t, 'pass', 2, true, {env: {PROBE_COMPETITOR: '1'}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^node=0$/m);
  assert.match(f.summary, /^DONE$/m);
  const records = fs.readFileSync(f.nodeRecords, 'utf8').trim().split('\n').map(line => JSON.parse(line));
  assert.equal(records.length, 1, 'exactly one node --test invocation');
  const [record] = records;
  // A second lane on the same heavy.lock (mdpro lock off) waited and timed out; its test never ran.
  assert.equal(record.competitor.status, 75, record.competitor.stderr);
  assert.match(record.competitor.stderr, /waiting for .*heavy\.lock/);
  assert.match(record.competitor.stderr, /lock wait timed out/);
  assert.equal(fs.existsSync(f.competitorMarker), false, 'the competitor lane must not run while the node lane holds the lock');
  const files = record.argv.filter(arg => !arg.startsWith('--'));
  // #1164 (#1145 step 2): the lane runs four files at a time by default.
  assert.deepEqual(record.argv.slice(0, record.argv.length - files.length).sort(), ['--test', '--test-concurrency=4', '--test-reporter=spec']);
  assert.ok(files.includes('scripts/tdd/fixture.test.mjs') && files.includes('.agents/skills/mado-verify/tests/fixture.test.mjs'), files.join(' '));
  assert.deepEqual(record.env, {MADO_HEAVY_LOCK_HELD: '', MADO_HEAVY_CONTROL_FD: '', MADO_HEAVY_FLOCK_EXPECTED: '', MDPRO_HEAVY_LOCK_HELD: ''});
  // Negative control: once the lane has released the lock, the same competitor command runs.
  const env = {...f.env, MADO_MDPRO_LOCK: 'off', MADO_HEAVY_LOCK_WAIT_SECS: '1'};
  const after = spawnSync(f.env.COMPETITOR_LOCK, [process.execPath, '--test', f.env.COMPETITOR_SCRIPT], {env, encoding: 'utf8', timeout: 30000});
  assert.equal(after.status, 0, after.stderr);
  assert.equal(fs.readFileSync(f.competitorMarker, 'utf8'), 'ran');
});

test('891 a failing node lane under the lock is reported, not swallowed', t => {
  const f = fixture(t, 'node-fail');
  assert.equal(f.result.status, 1, f.result.stderr + f.summary);
  assert.match(f.summary, /^node=1$/m);
  assert.match(f.summary, /^DONE$/m);
});

test('891 static sysctl and ps fakes are linked checked-in executables', t => {
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  const fakes = path.join(root, '.agents/skills/mado-delegator/scripts/fixtures/owner-gates');
  for (const name of ['sysctl', 'fakeps']) {
    const linked = path.join(f.dir, 'bin', name);
    assert.ok(fs.lstatSync(linked).isSymbolicLink(), `bin/${name} must be a symlink`);
    assert.equal(fs.realpathSync(linked), fs.realpathSync(path.join(fakes, name)));
    assert.ok(fs.statSync(linked).mode & 0o111, `${name} must be executable`);
    const index = spawnSync('git', ['ls-files', '-s', '--', path.join(fakes, name)], { cwd: root, encoding: 'utf8' });
    assert.match(index.stdout, /^100755 /, `${name} must be committed as 100755`);
  }
  assert.match(f.summary, /^load=4\.2 mem_free=55% pressure=1$/m);
  assert.match(f.summary, /^competing-heavy=101:swift-frontend$/m);
});
