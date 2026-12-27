import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { once } from 'node:events';
import { spawn, spawnSync } from 'node:child_process';
import { root, fixture } from './owner-gates.helpers.mjs';
import { precheckNodeFiles } from './owner-gates-tools.mjs';

const run = (t, mode = 'pass', covered = 2, options = {}) => {
  const f = fixture(t, mode, covered, false, { ...options, args: ['--precheck', ...(options.args ?? [])] });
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

test('1217 precheck skips Swift and coverage for a tooling-only diff', t => {
  const f = run(t, 'pass', 2, { diff: '.agents/skills/mado-delegator/scripts/owner-gates.sh' });
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^mode=precheck$/m);
  assert.match(f.summary, /^swift=skipped \(no native inputs\)$/m);
  assert.match(f.summary, /^lcov=skipped \(no native inputs\)$/m);
  assert.equal(fs.existsSync(f.marker), false);
  assert.equal(fs.existsSync(path.join(f.out, 'run-precheck-swift.log')), false);
  assert.equal(fs.existsSync(path.join(f.out, 'run-precheck-lcov.log')), false);
  assert.equal(fs.existsSync(f.xcodegenMarker), false);
  assert.equal(fs.existsSync(f.xcodeMarker), false);
  assert.doesNotMatch(f.summary, /^DONE$/m);
  assert.match(f.summary, /^PRECHECK_DONE$/m);
});

test('1217 precheck and full implementer run agree on native and node decisions for the same ranges', t => {
  for (const [diff, swift, node] of [
    ['docs/notes.md', 'skipped', 'skipped'],
    ['.agents/skills/mado-delegator/scripts/owner-gates.sh', 'skipped', 'run'],
    ['Packages/MadoKit/Sources/MadoCore/Fake.swift', 'run', 'skipped'],
  ]) {
    const options = {diff, args: ['--role', 'implementer'], base: 'fixture-base'};
    const quick = run(t, 'pass', 2, options);
    const full = fixture(t, 'pass', 2, true, options);
    assert.equal(quick.result.status, 0, `${diff}: ${quick.result.stderr}`);
    assert.equal(full.result.status, 0, `${diff}: ${full.result.stderr}`);
    assert.match(quick.summary, /^main-tip=[0-9a-f]{40}$/m);
    assert.match(quick.summary, /^merge-base=[0-9a-f]{40}$/m);
    assert.equal(quick.summary.match(/^main-tip=.+$/m)?.[0], full.summary.match(/^main-tip=.+$/m)?.[0]);
    assert.equal(quick.summary.match(/^merge-base=.+$/m)?.[0], full.summary.match(/^merge-base=.+$/m)?.[0]);
    assert.equal(/^swift=skipped/m.test(quick.summary) ? 'skipped' : 'run', swift);
    assert.equal(/^swift=skipped/m.test(full.summary) ? 'skipped' : 'run', swift);
    assert.equal(/^node=skipped/m.test(full.summary) ? 'skipped' : 'run', node);
  }
});

test('1217 precheck refuses malformed and failed classification before lanes', t => {
  for (const [env, reason] of [
    [{SELECT_OUTPUT: 'native=0\nagents=1\ntdd=1\nnode=maybe\napp-facing=0'}, /invalid suite selection/],
    [{SELECT_FAIL: '1'}, /cannot classify gated diff/],
    [{BAD_MAIN_TIP: '1'}, /cannot resolve main snapshot/],
  ]) {
    const f = run(t, 'pass', 2, {diff: 'docs/notes.md', env});
    assert.equal(f.result.status, 2, `${JSON.stringify(env)}: ${f.result.stderr}`);
    assert.match(f.summary, reason);
    assert.doesNotMatch(f.summary, /^PRECHECK_DONE$/m);
    assert.equal(fs.existsSync(f.marker), false);
    assert.equal(fs.existsSync(f.nodeRecords), false);
  }
});

function nodeTree(t, files) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'precheck-node-tree-'));
  t.after(() => fs.rmSync(dir, {recursive:true, force:true}));
  for (const [file, body] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, file)), {recursive:true});
    fs.writeFileSync(path.join(dir, file), body);
  }
  return dir;
}

test('1217 affected Node selection covers changed tests, references, import closure and repo scans', t => {
  const changed = '.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs';
  const dir = nodeTree(t, {
    'scripts/ci/for-where-ban.test.mjs': '',
    'scripts/name-checks/module-name.test.mjs': '',
    'scripts/perf/node-batches.test.mjs': `const copy = '${changed}';`,
    '.agents/skills/mado-delegator/scripts/changed.test.mjs': '',
    '.agents/skills/mado-delegator/scripts/indirect.test.mjs': "import './helper.mjs';",
    '.agents/skills/mado-delegator/scripts/helper.mjs': "import './owner-gates-tools.mjs';",
    '.agents/skills/mado-delegator/scripts/unrelated.test.mjs': '',
    'scripts/perf/unrelated.test.mjs': '',
    'tests/outside-lane.test.mjs': `const copy = '${changed}';`,
  });
  const result = precheckNodeFiles(dir, [changed, '.agents/skills/mado-delegator/scripts/changed.test.mjs'],
    [{file:'.agents/skills/mado-delegator/scripts/unrelated.test.mjs', reason:'reviewed exception', ticket:'#1217'}]);
  const selected = new Map(result.selected.map(item => [item.file, item.reasons]));
  assert.equal(result.total, 6);
  assert.deepEqual(selected.get('.agents/skills/mado-delegator/scripts/changed.test.mjs'), ['changed test']);
  assert.deepEqual(selected.get('.agents/skills/mado-delegator/scripts/indirect.test.mjs'), [`references ${changed}`]);
  assert.deepEqual(selected.get('scripts/perf/node-batches.test.mjs'), [`references ${changed}`]);
  assert.deepEqual(selected.get('scripts/ci/for-where-ban.test.mjs'), ['repo-wide scan']);
  assert.deepEqual(selected.get('scripts/name-checks/module-name.test.mjs'), ['repo-wide scan']);
  assert.equal(selected.has('.agents/skills/mado-delegator/scripts/unrelated.test.mjs'), false);
  assert.equal(selected.has('tests/outside-lane.test.mjs'), false);
});

test('1217 same-directory script reference selects the worktree-preconditions shape', t => {
  const dir = nodeTree(t, {
    'scripts/ci/for-where-ban.test.mjs': '',
    'scripts/name-checks/module-name.test.mjs': '',
    '.agents/skills/mado-delegator/scripts/worktree-preconditions.test.mjs': "const gates = path.join(here, 'owner-gates.sh');",
  });
  const changed = '.agents/skills/mado-delegator/scripts/owner-gates.sh';
  const result = precheckNodeFiles(dir, [changed], []);
  assert.deepEqual(result.selected.find(item => item.file.endsWith('worktree-preconditions.test.mjs'))?.reasons,
    [`references ${changed}`]);
});

test('1217 known-flakes shape selects a test that names a changed script outside its directory', t => {
  const changed = '.agents/skills/mado-delegator/scripts/owner-gates.sh';
  const dir = nodeTree(t, {
    'scripts/ci/for-where-ban.test.mjs': '',
    'scripts/name-checks/module-name.test.mjs': '',
    '.agents/skills/mado-verify/tests/known-flakes.test.mjs': `const owner = fs.readFileSync(path.join(root, '${changed}'), 'utf8');`,
  });
  const result = precheckNodeFiles(dir, [changed], []);
  assert.deepEqual(result.selected.find(item => item.file.endsWith('known-flakes.test.mjs'))?.reasons,
    [`references ${changed}`]);
});

test('1217 relative script text selects a test without an import statement', t => {
  const changed = '.agents/skills/mado-delegator/scripts/owner-gates.sh';
  const dir = nodeTree(t, {
    'scripts/ci/for-where-ban.test.mjs': '',
    'scripts/name-checks/module-name.test.mjs': '',
    '.agents/skills/mado-delegator/scripts/relative.test.mjs': "const script = new URL('./owner-gates.sh', import.meta.url);",
  });
  const result = precheckNodeFiles(dir, [changed], []);
  assert.deepEqual(result.selected.find(item => item.file.endsWith('relative.test.mjs'))?.reasons,
    [`references ${changed}`]);
});

test('1217 fix1 basename components select split paths without matching unrelated names', t => {
  const changed = '.agents/skills/mado-delegator/references/templates/brief-template.md';
  const dir = nodeTree(t, {
    'scripts/ci/for-where-ban.test.mjs': '',
    'scripts/name-checks/module-name.test.mjs': '',
    [changed]: '',
    'docs/other/brief-template.md': '',
    'scripts/agents/lifecycle-checklist-refs.test.mjs':
      "const templates = '.agents/skills/mado-delegator/references/templates';\nconst briefTemplate = `${templates}/brief-template.md`;",
    'scripts/agents/unrelated.test.mjs': "const name = 'brief-template.md'; const dir = 'docs/other';",
    'scripts/agents/longer.test.mjs': "const name = 'extra-brief-template.md'; const dir = 'templates';",
  });
  const result = precheckNodeFiles(dir, [changed], []);
  const selected = new Map(result.selected.map(item => [item.file, item.reasons]));
  assert.deepEqual(selected.get('scripts/agents/lifecycle-checklist-refs.test.mjs'), [`name match ${changed}`]);
  assert.equal(selected.has('scripts/agents/unrelated.test.mjs'), false);
  assert.equal(selected.has('scripts/agents/longer.test.mjs'), false);
});

test('1217 Node-needed selection refuses an empty candidate set or missing repo scan', t => {
  const empty = nodeTree(t, {});
  assert.throws(() => precheckNodeFiles(empty, ['scripts/new.mjs'], []), /node lane matched no test files/);
  const incomplete = nodeTree(t, {'scripts/ci/fixture.test.mjs': ''});
  assert.throws(() => precheckNodeFiles(incomplete, ['scripts/new.mjs'], []), /missing source scan/);
});

test('1217 precheck runs a partial Node lane under the lock and reports its failure without rerun', t => {
  for (const mode of ['pass', 'node-fail']) {
    const f = run(t, mode, 2, {diff: '.agents/skills/mado-delegator/scripts/owner-gates.sh',
      env: {OWNER_GATES_NODE_CONCURRENCY:'3', PROBE_COMPETITOR:'1'}});
    assert.equal(f.result.status, mode === 'pass' ? 0 : 1, f.result.stderr + f.summary);
    assert.match(f.summary, /^node-concurrency=3$/m);
    assert.match(f.summary, /^node-partial=\d+\/\d+ selected \(partial selection\)$/m);
    assert.match(f.summary, /^node-selected=scripts\/ci\/for-where-ban\.test\.mjs reason=repo-wide scan$/m);
    assert.match(f.summary, /^node-selected=scripts\/name-checks\/module-name\.test\.mjs reason=repo-wide scan$/m);
    assert.match(f.summary, new RegExp(`^node=${mode === 'pass' ? 0 : 1}$`, 'm'));
    assert.match(f.summary, /^PRECHECK_DONE$/m);
    assert.doesNotMatch(f.summary, /^node-rerun=|^node-verdict=flaky/m);
    const records = fs.readFileSync(f.nodeRecords, 'utf8').trim().split('\n').map(JSON.parse);
    assert.equal(records.length, 1);
    assert.deepEqual(records[0].argv.slice(0, 3), ['--test', '--test-concurrency=3', '--test-reporter=spec']);
    assert.deepEqual(records[0].env, {MADO_HEAVY_LOCK_HELD:'', MADO_HEAVY_CONTROL_FD:'', MADO_HEAVY_FLOCK_EXPECTED:'', MDPRO_HEAVY_LOCK_HELD:''});
    assert.equal(records[0].competitor.status, 75);
  }
});

test('1217 node=0 precheck skips Node and source scans', t => {
  const f = run(t, 'pass', 2, {diff:'App/MadoApp.swift'});
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^node=skipped \(no Node inputs\)$/m);
  assert.equal(fs.existsSync(f.nodeRecords), false);
  assert.equal(fs.existsSync(path.join(f.out, 'run-precheck-source-scans.log')), false);
});

test('1217 usage keeps its positional prefix while describing diff-scoped precheck', () => {
  const result = spawnSync('/bin/zsh', [path.join(root, '.agents/skills/mado-delegator/scripts/owner-gates.sh')],
    {encoding:'utf8'});
  assert.equal(result.status, 2);
  assert.match(result.stdout, /^usage: owner-gates\.sh \[--role implementer\|delegator\] <worktree>/);
  assert.match(result.stdout, /--precheck.*diff.*partial Node/);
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
  // #1258: both part lines of the full Package run reach the pre-check summary.
  assert.match(f.summary, /^unit-lane: part non-ui exit=0: ✔ Test run with 7 tests/m);
  assert.match(f.summary, /^unit-lane: part macui exit=0: ✔ Test run with 7 tests/m);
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
  // The row reader classifies a precheck's explicit node=skipped line as malformed; either way every row is NOT VERIFIED.
  assert.match(rows.stdout, /owner-gates summary malformed/);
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
