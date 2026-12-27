import test from 'node:test';
import { describe } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { DIFF_NAME_ARGS, failingTestInDiff, nodeLaneRequired, NODE_LANE_PREFIXES } from '../../mado-verify/scripts/gate-policy.mjs';
import { rerunPlan, selectSuites, failureFact, preflight, inspectLock, workflowNodeTests, expandPattern, readExceptions, nodeLaneFiles, uncoveredWorkflowTests, NODE_LANE_EXCEPTIONS, prClassGaps, readPending, NODE_LANE_CI_PENDING, loadThresholds, parseFacts, loadVerdict, competingHeavyProcesses } from './owner-gates-tools.mjs';
import { RULES_PATH } from '../../mado-verify/scripts/app-facing-rules.mjs';
import { buildPlan } from '../../../../scripts/perf/node-split.mjs';
import { PR_CLASSES } from './owner-gates-tools.mjs';

const fixture = name => fs.readFileSync(new URL(`./fixtures/${name}`, import.meta.url), 'utf8');
test('WI-1 skips both optional suites only for reviewed native-only paths', () => {
  assert.deepEqual(selectSuites(['App/MadoApp.swift']), {native:true, agents:false, tdd:false, node:false});
  assert.deepEqual(selectSuites(['Packages/MadoKit/Tests/Foo.swift','TestAssets/foo.png']), {native:true, agents:false, tdd:false, node:false});
  for (const file of ['.github/workflows/pr-body.yml','.github/workflows/ci.yml','.agents/skills/pr/SKILL.md',
    'docs/agents/ui-parity-contract.md','.agents/skills/ci-linux-preflight/scripts/preflight.mjs',
    '.claude/agents/auditor.md','docs/agents/interaction-lifecycle-checklist.md',
    'scripts/agents/lifecycle-checklist-refs.test.mjs','scripts/git-hooks/pre-push','scripts/design/design-check.mjs',
    '.claude/tdd-guardian/config.json','.agents/skills/mado-delegator/scripts/listen-notify.py',
    'scripts/tdd/app-lane.mjs','docs/guide.md']) {
    const selected = selectSuites([file]);
    assert.equal(selected.agents, true, file);
    assert.equal(selected.tdd, true, file);
  }
  assert.deepEqual(selectSuites(['App/MadoApp.swift','docs/guide.md']), {native:true, agents:true, tdd:true, node:false});
});

// #892 (owner 2026-11-25): an implementer runs the node lane only when the diff touches scripts/, .agents/, .github/ or
// .claude/; the delegator's owner-gates run and GitHub CI cover the rest. One rule, shared with evidence.mjs check.
test('892 WI-1 the node lane is required exactly for diffs under scripts/, .agents/, .github/ or .claude/', () => {
  for (const file of ['scripts/ci/foo.mjs', '.agents/skills/pr/SKILL.md', '.github/workflows/ci.yml', '.claude/agents/auditor.md',
    'scripts/tdd/app-lane.test.mjs', '.agents/skills/mado-verify/tests/verify.test.mjs'])
    assert.equal(nodeLaneRequired([file]), true, file);
  for (const file of ['App/MadoApp.swift', 'AppTests/FooTests.swift', 'Packages/MadoKit/Sources/MadoCore/A.swift', 'docs/guide.md',
    'design/DESIGN.md', 'project.yml', 'scriptsfoo/x.mjs', 'docs/scripts/x.md', 'TestAssets/a.png'])
    assert.equal(nodeLaneRequired([file]), false, file);
  assert.equal(nodeLaneRequired(['App/MadoApp.swift', 'scripts/ci/foo.mjs']), true, 'mixed diff');
  assert.equal(nodeLaneRequired([]), true, 'an empty or unreadable diff fails closed');
  assert.deepEqual(NODE_LANE_PREFIXES, ['scripts/', '.agents/', '.github/', '.claude/']);
  assert.equal(selectSuites(['scripts/ci/foo.mjs']).node, true);
  assert.equal(selectSuites([]).node, true);
});

// #1206 (#1205 D01): select takes the pinned range with diff.nul and prints the shared App-facing decision last. These
// repositories are built with plumbing (index entries, no checkout), so a path differing only in case stays its own path.
function rangeRepo(t, paths, baseEntries = {[RULES_PATH]: fs.readFileSync(new URL(`../../../../${RULES_PATH}`, import.meta.url), 'utf8')}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'select-range-'));
  t.after(() => fs.rmSync(dir, {recursive: true, force: true}));
  const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_')));
  const git = (args, input) => {
    const r = spawnSync('git', ['-C', dir, '-c', 'core.ignorecase=false', '-c', 'user.email=f@example.invalid', '-c', 'user.name=F',
      '-c', 'commit.gpgsign=false', ...args], {encoding: 'utf8', env, input});
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  const add = (file, body) => git(['update-index', '--add', '--cacheinfo', `100644,${git(['hash-object', '-w', '--stdin'], body)},${file}`]);
  git(['init', '-q']);
  for (const [file, body] of Object.entries(baseEntries)) add(file, body);
  const commit = (message, parent) => git(['commit-tree', git(['write-tree']), ...(parent ? ['-p', parent] : []), '-m', message]);
  const base = commit('base');
  for (const file of paths) add(file, `${file} change\n`);
  const head = commit('change', base);
  const diff = path.join(dir, 'diff.nul');
  fs.writeFileSync(diff, spawnSync('git', ['-C', dir, ...DIFF_NAME_ARGS, base, head], {env}).stdout);
  return {dir, base, head, diff};
}
const selectRange = r => spawnSync(process.execPath, [new URL('./owner-gates-tools.mjs', import.meta.url).pathname, 'select', r.diff, r.dir, r.base, r.head], {encoding: 'utf8'});

test('892 WI-1 select prints native, agents, tdd, node and the shared App-facing decision', t => {
  for (const [paths, node] of [[['App/MadoApp.swift'], 0], [['App/MadoApp.swift', 'scripts/ci/foo.mjs'], 1]]) {
    const r = selectRange(rangeRepo(t, paths));
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, new RegExp(`^native=1\\nagents=[01]\\ntdd=[01]\\nnode=${node}\\napp-facing=1\\n$`));
  }
});

test('D07 select recognizes only the complete rules path in a NUL diff', t => {
  const decide = paths => {
    const r = selectRange(rangeRepo(t, paths));
    assert.equal(r.status, 0, r.stderr);
    return r.stdout;
  };
  assert.match(decide([RULES_PATH]), /^app-facing=1$/m);
  for (const file of [`${RULES_PATH}.bak`, RULES_PATH.toUpperCase(), 'docs/x.md', 'Packages/MadoKit/Sources/MadoCore/A.swift'])
    assert.match(decide([file]), /^app-facing=0$/m, file);
  assert.match(decide(['docs/a\nApp/b.swift', RULES_PATH]), /^app-facing=1$/m);
});

test('WI-2 facts parse captured spec and heavy-lock output', () => {
  assert.equal(failureFact('node', 1, fixture('spec-failure.log'), ['scripts/agents/pre-push.test.mjs']),
    'node: failed=1 tests=documented_bootstrap_propagates_false-success in-diff=yes');
  assert.equal(failureFact('node', 1, fixture('spec-failure.log'), ['docs/guide.md']),
    'node: failed=1 tests=documented_bootstrap_propagates_false-success in-diff=no');
  assert.equal(failureFact('node', 1, 'failure with no test name', []), 'node: failed=unknown tests=unknown in-diff=unknown');
  assert.equal(failureFact('node', 1, '✔ lock wait timeout keeps exit 75\n✖ failing tests:\n✖ unrelated failure (1ms)', []),
    'node: failed=1 tests=unrelated_failure in-diff=no');
  assert.match(failureFact('swift', 75, fixture('heavy-timeout.log') + fixture('held-by.log'), []),
    /^swift: lock-timeout holder=69638 alive=(?:yes|no)$/);
  assert.equal(failureFact('apptests-hosted', 70, 'test runner hung before establishing connection', []), 'apptests-hosted: hung');
  assert.equal(failureFact('design', 1, fixture('design-prereq.log'), []), 'design: prereq=node_modules');
  assert.equal(failureFact('design', 1, 'Error at node_modules/playwright-core/lib/server.js', []), 'design: exit=1');
  assert.equal(failureFact('swift', 1, 'Executed 50 tests, with 2 failures\nTime limit reached', []), 'swift: failed=2 timelimit=unknown other=unknown');
});

test('#1258 fix1 M3 swift fact combines both Package parts and never reports failed=0 for a failing lane', () => {
  const nonUi = [
    'Executed 5 tests, with 0 failures (0 unexpected) in 0.100 (0.100) seconds',
    '✔ Test run with 7 tests in 2 suites passed after 1.000 seconds.',
    'unit-lane: part non-ui exit=0: ✔ Test run with 7 tests in 2 suites passed after 1.000 seconds.',
  ].join('\n') + '\n';
  const macUi = [
    'Executed 3 tests, with 0 failures (0 unexpected) in 0.100 (0.100) seconds',
    '✘ Test firstWindow() failed after 0.100 seconds with 1 issue.',
    '✘ Test secondWindow() failed after 0.200 seconds with 1 issue.',
    '✘ Test run with 3 tests in 1 suite failed after 1.000 seconds with 2 issues.',
    'unit-lane: part macui exit=1: ✘ Test run with 3 tests in 1 suite failed after 1.000 seconds with 2 issues.',
  ].join('\n') + '\n';
  assert.equal(failureFact('swift', 1, nonUi + macUi, []), 'swift: failed=2 parts=non-ui:0,macui:2 timelimit=unknown other=unknown');
  assert.equal(failureFact('swift', 1, nonUi + 'Executed 3 tests, with 0 failures (0 unexpected) in 0.100 (0.100) seconds\nunit-lane: part macui exit=1: no Test run line\n', []),
    'swift: failed=unknown parts=non-ui:0,macui:unknown timelimit=unknown other=unknown');
  assert.equal(failureFact('swift', 66, nonUi + 'unit-lane: part macui exit=0: no Test run line\nunit-lane: part macui ran no tests: no completed Swift Testing summary in its log\n', []),
    'swift: failed=unknown parts=non-ui:0,macui:unknown timelimit=unknown other=unknown');
  assert.equal(failureFact('swift', 124, 'unit-lane: part non-ui exit=124: no Test run line\nunit-lane: part macui not run: part non-ui exit=124\n', []),
    'swift: failed=unknown parts=non-ui:unknown,macui:not-run timelimit=unknown other=unknown');
  assert.equal(failureFact('swift', 1, 'Executed 5 tests, with 0 failures (0 unexpected) in 0.1 (0.1) seconds', []), 'swift: failed=unknown timelimit=unknown other=unknown');
});

test('WI-3 preflight fails only on missing prerequisites or an orphaned held lock', () => {
  assert.match(preflight({scriptsOwn:true, nodeModules:false, playwright:true, holder:null}), /node_modules/);
  assert.match(preflight({scriptsOwn:true, nodeModules:true, playwright:false, holder:null}), /Playwright/);
  assert.match(preflight({scriptsOwn:true, nodeModules:true, playwright:true, holder:{pid:123, orphaned:true}}), /holder=123/);
  assert.equal(preflight({scriptsOwn:true, nodeModules:true, playwright:true, holder:{pid:123, orphaned:false}}), null);
  assert.match(preflight({scriptsOwn:false, nodeModules:true, playwright:true, holder:null}), /worktree copy/);
  assert.equal(preflight({scriptsOwn:true, nodeModules:true, playwright:true, holder:null}), null);
});

test('WI-3 free lock ignores captured stale owner record', t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-lock-'));
  t.after(() => fs.rmSync(dir, {recursive:true, force:true}));
  const lock = path.join(dir, 'heavy.lock');
  fs.writeFileSync(lock, '');
  fs.writeFileSync(`${lock}.guardian-stale.owner`, fixture('guardian.owner'));
  assert.deepEqual(inspectLock(lock), {holder:null, staleRecords:1});
});

test('WI-3 live supervised holder waits instead of refusing', async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-held-'));
  t.after(() => fs.rmSync(dir, {recursive:true, force:true}));
  const lock = path.join(dir, 'heavy.lock');
  const child = spawn('/usr/bin/python3', ['-c', 'import fcntl,sys,time; f=open(sys.argv[1],"w"); fcntl.flock(f,fcntl.LOCK_EX); print("READY",flush=True); time.sleep(10)', lock], {stdio:['ignore','pipe','pipe']});
  t.after(() => child.kill());
  await once(child.stdout, 'data');
  const owner = fixture('guardian.owner').replace(/^pid=\d+$/m, `pid=${child.pid}`).replace(/^supervisor=\d+$/m, `supervisor=${process.pid}`);
  fs.writeFileSync(`${lock}.guardian-live.owner`, owner);
  assert.deepEqual(inspectLock(lock), {holder:{pid:child.pid, orphaned:false}, staleRecords:0});
  assert.equal(preflight({scriptsOwn:true, nodeModules:true, playwright:true, holder:inspectLock(lock).holder}), null);
  fs.writeFileSync(`${lock}.guardian-live.owner`, owner.replace(`supervisor=${process.pid}`, 'supervisor=999999'));
  assert.deepEqual(inspectLock(lock), {holder:{pid:child.pid, orphaned:true}, staleRecords:0});
  assert.match(preflight({scriptsOwn:true, nodeModules:true, playwright:true, holder:inspectLock(lock).holder}), /supervisor=dead/);
});

// #750: the local node lane covers every node test path the workflows run, or lists it as a reviewed exception.
const repo = new URL('../../../..', import.meta.url).pathname;
const workflowTexts = () => fs.readdirSync(path.join(repo, '.github/workflows')).filter(f => /\.ya?ml$/.test(f))
  .map(f => fs.readFileSync(path.join(repo, '.github/workflows', f), 'utf8'));

test('750 workflow parser reads node --test and node-lane commands only', () => {
  const text = [
    '      - run: node --test scripts/a/*.test.mjs scripts/b/x.test.cjs',
    '        run: |',
    '          python3 -m unittest discover -s scripts/device/tests',
    '          node --test --test-reporter=spec "scripts/c/y.test.mjs"',
    '        run: scripts/heavy-lock.sh node scripts/tdd/node-lane.mjs scripts/d/*.test.mjs > .build/out.tap 2>&1',
    '        run: node scripts/ci/cache-key.mjs spm "$MANIFEST"',
  ].join('\n');
  assert.deepEqual(workflowNodeTests(text), ['scripts/a/*.test.mjs', 'scripts/b/x.test.cjs', 'scripts/c/y.test.mjs', 'scripts/d/*.test.mjs']);
});

test('750 every node test the workflows run is in the local lane or a reviewed exception', () => {
  const exceptions = readExceptions(NODE_LANE_EXCEPTIONS);
  const ci = [...new Set(workflowTexts().flatMap(workflowNodeTests).flatMap(p => expandPattern(repo, p)))];
  assert.ok(ci.length > 60, `expanded CI node tests: ${ci.length}`);
  assert.ok(ci.includes('scripts/ci/for-where-ban.test.mjs'));
  assert.deepEqual(uncoveredWorkflowTests(repo, workflowTexts(), exceptions), []);
});

test('750 a CI test directory the lane does not know is reported', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lane-parity-'));
  try {
    for (const rel of ['scripts/ci/a.test.mjs', 'scripts/brand-new/b.test.mjs', 'scripts/ci/integration/c.test.mjs']) {
      fs.mkdirSync(path.dirname(path.join(dir, rel)), {recursive: true}); fs.writeFileSync(path.join(dir, rel), '');
    }
    const text = 'run: node --test scripts/ci/*.test.mjs scripts/brand-new/*.test.mjs\nrun: node scripts/tdd/node-lane.mjs scripts/ci/integration/*.test.mjs';
    assert.deepEqual(uncoveredWorkflowTests(dir, [text], []), ['scripts/brand-new/b.test.mjs', 'scripts/ci/integration/c.test.mjs']);
    assert.deepEqual(uncoveredWorkflowTests(dir, [text], [{file: 'scripts/ci/integration/*.test.mjs', reason: 'x'.repeat(30), ticket: '#1'}]), ['scripts/brand-new/b.test.mjs']);
  } finally { fs.rmSync(dir, {recursive: true, force: true}); }
});

test('750 the lane runs scripts/ci (for-where ban included) and the mado-verify tests on every diff', () => {
  const exceptions = readExceptions(NODE_LANE_EXCEPTIONS);
  for (const choice of [{agents: false, tdd: false}, {agents: true, tdd: true}]) {
    const {files} = nodeLaneFiles(repo, choice, exceptions);
    for (const file of ['scripts/ci/for-where-ban.test.mjs', 'scripts/ci/name-checks-ci.test.mjs', 'scripts/release/appcast.test.mjs',
      'scripts/hooks/git-add-guard.test.mjs', '.agents/skills/mado-verify/tests/verify.test.mjs',
      '.agents/skills/mado-delegator/scripts/owner-gates-tools.test.mjs']) assert.ok(files.includes(file), `${file} with ${JSON.stringify(choice)}`);
    // i760-fix1 F1: pr-body.yml runs scripts/agents and scripts/tdd on every PR, so every selection runs them locally too.
    assert.ok(files.includes('scripts/agents/pre-push.test.mjs'), `scripts/agents with ${JSON.stringify(choice)}`);
    assert.ok(files.some(f => f.startsWith('scripts/tdd/')), `scripts/tdd with ${JSON.stringify(choice)}`);
  }
});

test('fix1 parity holds for every selection owner-gates can make: native-only, tooling-only, mixed, empty', () => {
  const exceptions = readExceptions(NODE_LANE_EXCEPTIONS);
  for (const diff of [['App/New.swift'], ['Packages/MadoKit/Sources/MadoCore/Model.swift', 'TestAssets/a.png'], ['scripts/agents/tool.mjs'],
    ['App/New.swift', 'docs/notes.md'], []]) {
    const choice = selectSuites(diff);
    assert.deepEqual(uncoveredWorkflowTests(repo, workflowTexts(), exceptions, choice), [], `selection for ${JSON.stringify(diff)}`);
    const {files} = nodeLaneFiles(repo, choice, exceptions);
    assert.ok(files.includes('scripts/agents/pre-push.test.mjs') && files.some(f => f.startsWith('scripts/tdd/')), JSON.stringify(diff));
  }
});

// i760-fix1 F2 / opus M1: every command shape either is read or makes the parity check fail; none is dropped silently.
function shapeRepo(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lane-shapes-'));
  t.after(() => fs.rmSync(dir, {recursive: true, force: true}));
  for (const rel of ['scripts/newchecks/probe.test.mjs', 'scripts/newchecks/helper-check.mjs', 'scripts/deep/x/y.test.mjs', 'tools/c.test.mjs', 'pr-head/scripts/ci/z.test.mjs']) {
    fs.mkdirSync(path.dirname(path.join(dir, rel)), {recursive: true}); fs.writeFileSync(path.join(dir, rel), '');
  }
  return dir;
}

test('fix1 readable shapes: continuation, folded, flags before --test, flag values, plain file arguments', t => {
  const dir = shapeRepo(t);
  const readable = {
    continuation: 'jobs:\n  a:\n    steps:\n      - run: |\n          node --test \\\n            scripts/newchecks/*.test.mjs\n',
    folded: 'jobs:\n  a:\n    steps:\n      - run: >\n          node --test\n          scripts/newchecks/*.test.mjs\n',
    flagsBefore: '      - run: node --experimental-vm-modules --test scripts/newchecks/probe.test.mjs\n',
    flagValue: '      - run: node --test --test-reporter spec scripts/newchecks/probe.test.mjs > out.tap\n',
    plainFile: '      - run: node --test scripts/newchecks/helper-check.mjs\n',
  };
  const expected = {plainFile: ['scripts/newchecks/helper-check.mjs']};
  for (const [shape, text] of Object.entries(readable)) {
    assert.deepEqual(uncoveredWorkflowTests(dir, [text], []), expected[shape] ?? ['scripts/newchecks/probe.test.mjs'], shape);
  }
  assert.deepEqual(workflowNodeTests(readable.continuation), ['scripts/newchecks/*.test.mjs']);
  assert.deepEqual(workflowNodeTests(readable.flagValue), ['scripts/newchecks/probe.test.mjs']);
  // A checkout's working directory is the repository root; comments and step names are not commands.
  const checkout = '      - uses: actions/checkout@v4\n        with:\n          path: pr-head\n      - working-directory: pr-head\n        run: node --test scripts/newchecks/probe.test.mjs\n';
  assert.deepEqual(uncoveredWorkflowTests(dir, [checkout], []), ['scripts/newchecks/probe.test.mjs']);
  assert.deepEqual(uncoveredWorkflowTests(dir, ['      # node --test scripts/gone/*.test.mjs\n      - name: node --test scripts/gone/*.test.mjs\n        run: echo hi\n'], []), []);
});

test('fix1 unreadable shapes and empty patterns fail the parity check', t => {
  const dir = shapeRepo(t);
  const unreadable = {
    globstar: "      - run: node --test 'scripts/deep/**/*.test.mjs'\n",
    variable: '      - run: node --test "$T"\n',
    matrix: '      - run: node --test scripts/${{ matrix.s }}/*.test.mjs\n',
    directory: '      - run: node --test scripts/newchecks/\n',
    directoryNoSlash: '      - run: node --test scripts/newchecks\n',
    cd: '      - run: cd tools && node --test c.test.mjs\n',
    cdEarlierLine: '      - run: |\n          cd tools\n          node --test c.test.mjs\n',
    workingDirectory: '      - working-directory: tools\n        run: node --test c.test.mjs\n',
    noPath: '      - run: node --test\n',
    nodeLaneNoPath: '      - run: scripts/heavy-lock.sh node scripts/tdd/node-lane.mjs > out.tap\n',
    emptyPattern: '      - run: node --test scripts/gone/*.test.mjs\n',
    missingFile: '      - run: node --test scripts/gone/a.test.mjs\n',
  };
  for (const [shape, text] of Object.entries(unreadable)) {
    const problems = uncoveredWorkflowTests(dir, [text], []);
    assert.ok(problems.length > 0 && problems.every(p => /^(unreadable|no path|no files): /.test(p)), `${shape}: ${JSON.stringify(problems)}`);
  }
});

test('750 every exception names a reason and a ticket, matches a CI test, and is not also run', () => {
  const exceptions = readExceptions(NODE_LANE_EXCEPTIONS);
  const ci = [...new Set(workflowTexts().flatMap(workflowNodeTests).flatMap(p => expandPattern(repo, p)))];
  const {files, excepted} = nodeLaneFiles(repo, {agents: true, tdd: true}, exceptions);
  for (const entry of exceptions) {
    assert.match(entry.ticket, /^#[1-9]\d*$/, entry.file);
    assert.ok(entry.reason.length >= 20, entry.file);
    const matched = expandPattern(repo, entry.file);
    assert.ok(matched.length && matched.every(f => ci.includes(f)), `${entry.file} matches no CI test`);
    for (const file of matched) { assert.ok(!files.includes(file), file); assert.ok(excepted.includes(file), file); }
  }
  for (const bad of [[{file: 'scripts/ci/a.test.mjs', reason: 'x'.repeat(30)}], [{file: 'scripts/ci/a.test.mjs', ticket: '#1'}], [{file: '', reason: 'x'.repeat(30), ticket: '#1'}]]) {
    const file = path.join(os.tmpdir(), `lane-exceptions-${process.pid}.json`);
    fs.writeFileSync(file, JSON.stringify({exceptions: bad}));
    try { assert.throws(() => readExceptions(file), /exception/); } finally { fs.rmSync(file, {force: true}); }
  }
});

// #760: load and memory preflight. Injected facts: under, over (each threshold, and a configured one), unreadable.
test('760 preflight verdict: under, over each threshold, configured threshold, unreadable', () => {
  const defaults = loadThresholds({});
  assert.deepEqual([defaults.maxLoad.value, defaults.minMemFree.value, defaults.maxPressure.value], [6, 25, 1]);
  const under = loadVerdict({load: 4.2, memFree: 55, pressure: 1}, defaults);
  assert.deepEqual(under, {line: 'load=4.2 mem_free=55% pressure=1', notes: [], refuse: null});
  assert.match(loadVerdict({load: 7, memFree: 55, pressure: 1}, defaults).refuse, /^load 7 over OWNER_GATES_MAX_LOAD=6$/);
  assert.match(loadVerdict({load: 4.2, memFree: 24, pressure: 1}, defaults).refuse, /^mem_free 24% under OWNER_GATES_MIN_MEM_FREE=25$/);
  assert.match(loadVerdict({load: 4.2, memFree: 55, pressure: 2}, defaults).refuse, /^pressure 2 over OWNER_GATES_MAX_PRESSURE=1$/);
  assert.equal(loadVerdict({load: 6, memFree: 25, pressure: 1}, defaults).refuse, null, 'the thresholds themselves pass');
  const configured = loadThresholds({OWNER_GATES_MAX_LOAD: '4', OWNER_GATES_MIN_MEM_FREE: '60'});
  assert.equal(loadVerdict({load: 4.2, memFree: 55, pressure: 1}, configured).refuse,
    'load 4.2 over OWNER_GATES_MAX_LOAD=4; mem_free 55% under OWNER_GATES_MIN_MEM_FREE=60');
  assert.throws(() => loadThresholds({OWNER_GATES_MAX_LOAD: 'high'}), /OWNER_GATES_MAX_LOAD=high/);
  const unreadable = loadVerdict(parseFacts({loadavg: null, level: '', pressure: 'n/a'}), defaults);
  assert.equal(unreadable.line, 'load=unknown mem_free=unknown pressure=unknown');
  assert.equal(unreadable.refuse, null);
  assert.equal(unreadable.notes.length, 3);
  for (const note of unreadable.notes) assert.match(note, /^preflight-note: .+ unreadable; no refusal on it$/);
  assert.deepEqual(parseFacts({loadavg: '{ 5.30 3.88 3.81 }', level: '56\n', pressure: '1'}), {load: 5.3, memFree: 56, pressure: 1});
});

test('735 competing heavy processes list only names and PIDs', () => {
  const rows='101 /usr/bin/swift-frontend swift-frontend -frontend -primary-file secret.swift\n102 /bin/sleep sleep 20\n103 /usr/bin/python3 python3 scripts/tdd/heavy-lock.py --guardian 5 8\n104 /usr/bin/node node scripts/tdd/unit-lane.mjs\n';
  assert.deepEqual(competingHeavyProcesses(rows, 999), ['101:swift-frontend', '103:python3', '104:node']);
  assert.equal(competingHeavyProcesses('bad process output', 999), null);
});

test('760 fix1 TERM-resistant probes expire as unknown within the hard deadline', {timeout:40000}, t => {
  const dir=fs.mkdtempSync(path.join(os.tmpdir(),'gate-probe-'));
  const probePids=path.join(dir,'probe-pids');
  t.after(()=>{
    if(fs.existsSync(probePids)) for(const pid of fs.readFileSync(probePids,'utf8').trim().split('\n').map(Number)){
      if(Number.isSafeInteger(pid) && pid>0) { try { process.kill(pid,'SIGKILL'); } catch(error) { if(error.code!=='ESRCH') throw error; } }
    }
    fs.rmSync(dir,{recursive:true,force:true});
  });
  const sysctl=path.join(dir,'sysctl'), ps=path.join(dir,'ps');
  const healthySysctl=path.join(dir,'healthy-sysctl'), healthyPs=path.join(dir,'healthy-ps');
  const healthyMarker=path.join(dir,'healthy-sysctl-hit');
  fs.writeFileSync(sysctl,`#!${process.execPath}\nif(process.argv[3]==='vm.loadavg'){require('node:fs').appendFileSync(${JSON.stringify(probePids)},process.pid+'\\n');process.on('SIGTERM',()=>{});setInterval(()=>{},1000);}else console.log(process.argv[3]==='kern.memorystatus_level'?'55':'1');\n`,{mode:0o755});
  fs.writeFileSync(ps,`#!${process.execPath}\nrequire('node:fs').appendFileSync(${JSON.stringify(probePids)},process.pid+'\\n');process.on('SIGTERM',()=>{});setInterval(()=>{},1000);\n`,{mode:0o755});
  fs.writeFileSync(healthySysctl,`#!${process.execPath}\nrequire('node:fs').appendFileSync(${JSON.stringify(healthyMarker)},'hit\\n');console.log(process.argv[3]==='vm.loadavg'?'{ 1.00 1.00 1.00 }':process.argv[3]==='kern.memorystatus_level'?'55':'1');\n`,{mode:0o755});
  fs.writeFileSync(healthyPs,`#!${process.execPath}\nconsole.log('102 /bin/sleep sleep 20');\n`,{mode:0o755});
  const tool=new URL('./owner-gates-tools.mjs',import.meta.url).pathname;
  for(const [env,expected] of [[{OWNER_GATES_SYSCTL:sysctl,OWNER_GATES_PS:healthyPs},'preflight-note: load average unreadable'],
    [{OWNER_GATES_SYSCTL:healthySysctl,OWNER_GATES_PS:ps},'preflight-note: competing heavy process query unreadable']]){
    const run=spawnSync(process.execPath,[tool,'load-preflight'],{env:{...process.env,...env,
      OWNER_GATES_MAX_LOAD:'1000',OWNER_GATES_MIN_MEM_FREE:'0',OWNER_GATES_MAX_PRESSURE:'9',MADO_GATES_PREFLIGHT:''},
      encoding:'utf8',timeout:15000,killSignal:'SIGKILL'});
    assert.ifError(run.error);
    assert.equal(run.status,0,run.stderr);
    assert.match(run.stdout,new RegExp(expected));
    if(expected.includes('competing heavy')) assert.ok(fs.existsSync(healthyMarker),'case 2 must use the fake sysctl');
  }
  for(const pid of fs.readFileSync(probePids,'utf8').trim().split('\n').map(Number)) {
    assert.throws(()=>process.kill(pid,0), {code:'ESRCH'}, `probe ${pid} must be gone`);
  }
});

// #892 WI-2: the spec reporter's failing block, as node 22 prints it: `test at <file>:<line>:<col>` before each `✖ <name> (<ms>ms)`.
const failingBlock = tests => `ℹ fail ${tests.length}\n\n✖ failing tests:\n\n` +
  tests.map(([file, name]) => `${file === null ? '' : `test at ${file}:12:3\n`}✖ ${name} (12.5ms)\n  AssertionError [ERR_ASSERTION]: boom\n`).join('\n');
test('892 WI-2 rerun plan: out-of-diff failures rerun their files once; the exact names are kept', () => {
  const out = failingBlock([['scripts/tdd/b.test.mjs', 'b times out, first exec'], ['scripts/agents/a.test.mjs', 'a, with comma'],
    ['scripts/tdd/b.test.mjs', 'b second']]);
  assert.deepEqual(rerunPlan(out, ['docs/guide.md', 'App/MadoApp.swift'], '/wt'), {rerun: true, reason: null,
    files: ['scripts/agents/a.test.mjs', 'scripts/tdd/b.test.mjs'],
    tests: [{file: 'scripts/tdd/b.test.mjs', name: 'b times out, first exec'}, {file: 'scripts/agents/a.test.mjs', name: 'a, with comma'},
      {file: 'scripts/tdd/b.test.mjs', name: 'b second'}]});
});

test('892 WI-2 rerun plan: an in-diff failure never reruns (file, sibling source, name, absolute and file:// paths)', () => {
  const one = (file, name = 'x fails') => failingBlock([[file, name]]);
  for (const [out, diff] of [
    [one('scripts/tdd/b.test.mjs'), ['scripts/tdd/b.test.mjs']],
    [one('scripts/tdd/b.test.mjs'), ['scripts/tdd/heavy-lock.py']],
    [one('scripts/ci/x.test.mjs', 'pre-push keeps the hook'), ['scripts/agents/pre-push.test.mjs']],
    [one('/wt/scripts/tdd/b.test.mjs'), ['scripts/tdd/b.test.mjs']],
    [one('file:///wt/scripts/tdd/b.test.mjs'), ['scripts/tdd/b.test.mjs']],
    [failingBlock([['scripts/agents/a.test.mjs', 'a'], ['scripts/tdd/b.test.mjs', 'b']]), ['scripts/tdd/b.test.mjs']]]) {
    const plan = rerunPlan(out, diff, '/wt');
    assert.equal(plan.rerun, false, `${diff} ${out}`);
    assert.equal(plan.reason, 'in-diff=yes', `${diff}`);
  }
  // The same absolute path outside the diff reruns, as a repository-relative file.
  assert.deepEqual(rerunPlan(one('/wt/scripts/tdd/b.test.mjs'), ['docs/x.md'], '/wt').files, ['scripts/tdd/b.test.mjs']);
});

test('892 WI-2 rerun plan: unknown failing tests or files never rerun', () => {
  assert.deepEqual(rerunPlan('crashed before the reporter ran', [], '/wt'), {rerun: false, reason: 'failing tests unknown', files: [], tests: []});
  assert.equal(rerunPlan(failingBlock([[null, 'no location']]), ['docs/x.md'], '/wt').reason, 'failed files unknown');
  assert.equal(rerunPlan(failingBlock([['scripts/agents/a.test.mjs', 'a'], [null, 'no location']]), ['docs/x.md'], '/wt').reason, 'failed files unknown');
  assert.equal(rerunPlan(failingBlock([['/elsewhere/scripts/tdd/b.test.mjs', 'b']]), ['docs/x.md'], '/wt').reason, 'failed files unknown');
});

test('892 review rerun plan: a failing block that does not account for every failure never reruns', () => {
  const two = failingBlock([['scripts/tdd/b.test.mjs', 'b'], ['scripts/agents/a.test.mjs', 'a']]);
  // One failure the parser cannot read (another duration format) must not let the readable one turn into a flake.
  const partial = two.replace('✖ a (12.5ms)', '✖ a (1.2s)');
  assert.deepEqual(rerunPlan(partial, ['docs/x.md'], '/wt'), {rerun: false, reason: 'failing tests incomplete', files: [], tests: []});
  assert.equal(rerunPlan(two.replace('ℹ fail 2', 'ℹ fail 3'), ['docs/x.md'], '/wt').reason, 'failing tests incomplete');
  assert.equal(rerunPlan(two.replace('ℹ fail 2\n', ''), ['docs/x.md'], '/wt').reason, 'failing tests incomplete');
  assert.equal(rerunPlan(two, ['docs/x.md'], '/wt').rerun, true);
});

// #892 fix1 WI-1 (gpt F1 / opus M1): owner-gates lists the diff with the shared NUL-delimited arguments, and every
// owner-gates-tools command reads that file with the shared parser. Real git, core.quotePath at its default.
const tools = new URL('./owner-gates-tools.mjs', import.meta.url).pathname;
const runGit = (cwd, ...args) => { const r = spawnSync('git', args, {cwd, encoding: 'utf8'}); assert.equal(r.status, 0, r.stderr); return r.stdout; };
test('892 fix1 WI-1 owner-gates.sh lists the gated diff with the shared NUL-delimited arguments', () => {
  const owner = fs.readFileSync(new URL('./owner-gates.sh', import.meta.url), 'utf8');
  assert.ok(owner.includes(`git ${DIFF_NAME_ARGS.join(' ')} "$mb" HEAD > "$diff_file"`), 'owner-gates.sh uses DIFF_NAME_ARGS');
  assert.doesNotMatch(owner, /git diff --name-only(?! -z)/, 'no display-form listing left');
});

test('892 fix1 WI-1 select and rerun-plan read real git -z output: a non-ASCII tooling path selects node', t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'select-z-'));
  t.after(() => fs.rmSync(dir, {recursive: true, force: true}));
  runGit(dir, 'init', '-q'); runGit(dir, 'config', 'user.email', 'f@example.invalid'); runGit(dir, 'config', 'user.name', 'F');
  runGit(dir, 'config', 'core.quotePath', 'true');
  fs.writeFileSync(path.join(dir, 'README'), 'x\n'); runGit(dir, 'add', '-A'); runGit(dir, 'commit', '-qm', 'base');
  fs.mkdirSync(path.join(dir, 'App')); fs.mkdirSync(path.join(dir, 'scripts'));
  fs.writeFileSync(path.join(dir, 'App/视图.swift'), 'x\n'); fs.writeFileSync(path.join(dir, 'scripts/测试.test.mjs'), 'x\n');
  runGit(dir, 'add', '-A'); runGit(dir, 'commit', '-qm', 'change');
  const diff = path.join(dir, 'diff.nul');
  fs.writeFileSync(diff, runGit(dir, ...DIFF_NAME_ARGS, 'HEAD~1', 'HEAD'));
  const [base, head] = ['HEAD~1', 'HEAD'].map(rev => runGit(dir, 'rev-parse', rev).trim());
  const sel = spawnSync(process.execPath, [tools, 'select', diff, dir, base, head], {encoding: 'utf8'});
  assert.equal(sel.status, 0, sel.stderr);
  assert.match(sel.stdout, /^node=1$/m);
  // rerun-plan: a test beside a changed helper is in the diff; the old newline split read one NUL-joined string.
  const log = path.join(dir, 'node.log');
  fs.writeFileSync(log, failingBlock([['scripts/tdd/b.test.mjs', 'b']]));
  fs.writeFileSync(diff, 'App/x.swift\0scripts/tdd/helper.mjs\0');
  const plan = spawnSync(process.execPath, [tools, 'rerun-plan', log, diff, dir], {encoding: 'utf8'});
  assert.equal(plan.status, 0, plan.stderr);
  assert.equal(plan.stdout, 'skip in-diff=yes\n');
});

// #892 fix1 WI-2 (gpt F2 / opus M2): a node test's inputs outside its directory are not proven (imports, copied fixtures,
// spawned scripts), so any changed tooling path counts as in the diff for every failing node test: no rerun, stays red.
test('892 fix1 WI-2 a changed tooling file anywhere makes every node failure in-diff (this repo\'s cross-directory inputs)', () => {
  for (const [file, changed] of [
    // owner-gates-tools.test.mjs imports mado-verify's gate-policy.mjs.
    ['.agents/skills/mado-delegator/scripts/owner-gates-tools.test.mjs', '.agents/skills/mado-verify/scripts/gate-policy.mjs'],
    // The owner-gates test family copies and runs these into its fixture (owner-gates.helpers.mjs).
    ['.agents/skills/mado-delegator/scripts/owner-gates.test.mjs', 'scripts/heavy-lock.sh'],
    ['.agents/skills/mado-delegator/scripts/owner-gates.test.mjs', 'scripts/tdd/heavy-lock.py'],
    ['.agents/skills/mado-delegator/scripts/owner-gates.test.mjs', 'scripts/ci/native-inputs.mjs'],
    ['scripts/tdd/b.test.mjs', '.github/workflows/ci.yml'], ['scripts/tdd/b.test.mjs', '.claude/tdd-guardian/config.json']]) {
    assert.equal(failingTestInDiff({file, name: 'x'}, ['App/MadoApp.swift', changed]), true, `${file} <- ${changed}`);
    assert.deepEqual(rerunPlan(failingBlock([[file, 'x']]), [changed], '/wt'), {rerun: false, reason: 'in-diff=yes', files: [], tests: []}, changed);
  }
  // A product-only diff still allows the one rerun.
  assert.equal(failingTestInDiff({file: 'scripts/tdd/b.test.mjs', name: 'x'}, ['App/MadoApp.swift', 'docs/guide.md', 'Packages/MadoKit/Sources/MadoCore/A.swift']), false);
});

test('892 fix1 WI-2 owner-gates.sh and SKILL.md no longer claim a product-only diff cannot change a tooling test', () => {
  const owner = fs.readFileSync(new URL('./owner-gates.sh', import.meta.url), 'utf8');
  const skill = fs.readFileSync(new URL('../../mado-verify/SKILL.md', import.meta.url), 'utf8');
  assert.doesNotMatch(owner, /cannot change a tooling test/);
  assert.match(owner, /node tests also read product files/);
  assert.match(skill, /node tests also read product files/);
  assert.match(skill, /any changed path under `scripts\/`, `\.agents\/`, `\.github\/` or `\.claude\/` puts every failing node test in the diff/);
});

// #892 fix1 L1 (opus L1): a failing subtest inside a parent. Real node v22.22.3 spec output (fixtures/spec-subtest-failure.log,
// paths rewritten): `ℹ fail 2` counts the child and its parent, but the failing block lists only the child, so the plan is
// incomplete and there is no rerun. This fails closed: such a failure stays red.
test('892 fix1 L1 a failing subtest inside a parent is never rerun: the block does not account for the parent', () => {
  const out = fixture('spec-subtest-failure.log');
  assert.match(out, /^ℹ fail 2$/m);
  assert.equal((out.split(/^✖ failing tests:\s*$/m)[1].match(/^✖ /gm) ?? []).length, 1);
  assert.deepEqual(rerunPlan(out, ['docs/guide.md'], '/wt'), {rerun: false, reason: 'failing tests incomplete', files: [], tests: []});
});

// #892 fix1 review (tdd-reviewer L2): an empty (or unreadable) diff fails closed here too, as in nodeLaneRequired.
test('892 fix1 review an empty diff puts every node failure in the diff', () => {
  assert.equal(failingTestInDiff({file: 'scripts/tdd/b.test.mjs', name: 'b'}, []), true);
  assert.equal(rerunPlan(failingBlock([['scripts/tdd/b.test.mjs', 'b']]), [], '/wt').reason, 'in-diff=yes');
});

// #916 WI-4: the Swift-source scans an implementer run keeps when it skips the node lane. Each is a real node-lane file
// (so the delegator's run covers it too), not excepted, and the CLI lists them in order or fails on a missing one.
import * as gateTools from './owner-gates-tools.mjs';
test('916 WI-4 SOURCE_SCANS are node-lane files that scan the Swift sources, and the CLI fails closed on a missing one', () => {
  assert.deepEqual(gateTools.SOURCE_SCANS, ['scripts/ci/for-where-ban.test.mjs', 'scripts/name-checks/module-name.test.mjs']);
  const {files} = nodeLaneFiles(repo, null, readExceptions(NODE_LANE_EXCEPTIONS));
  for (const file of gateTools.SOURCE_SCANS) assert.ok(files.includes(file), `${file} runs in the delegator's node lane`);
  const tool = new URL('./owner-gates-tools.mjs', import.meta.url).pathname;
  const ok = spawnSync(process.execPath, [tool, 'source-scans', repo], {encoding: 'utf8'});
  assert.equal(ok.status, 0, ok.stderr);
  assert.deepEqual(ok.stdout.trim().split('\n'), gateTools.SOURCE_SCANS);
  const empty = fs.mkdtempSync(path.join(os.tmpdir(), 'source-scans-'));
  try {
    const missing = spawnSync(process.execPath, [tool, 'source-scans', empty], {encoding: 'utf8'});
    assert.equal(missing.status, 2);
    assert.match(missing.stderr, /missing source scan: scripts\/ci\/for-where-ban\.test\.mjs/);
  } finally { fs.rmSync(empty, {recursive: true, force: true}); }
});

// Exercise the selector contract with controlled inputs, independent of the optional reviewed list.
test('1123 selector partition keeps newly selected files on the locked serial Mac command', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-selector-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const reviewed = 'scripts/ci/known.test.mjs';
  const fresh = 'scripts/ci/new.test.mjs';
  const excluded = 'scripts/ci/integration/excepted.test.mjs';
  fs.mkdirSync(path.join(root, 'scripts/ci/integration'), { recursive: true });
  for (const file of [fresh, excluded, reviewed]) fs.writeFileSync(path.join(root, file), '');
  const selection = nodeLaneFiles(root, null, readExceptions(NODE_LANE_EXCEPTIONS));
  const plan = buildPlan({ head: 'a'.repeat(40), ...selection, linuxAllowlist: [reviewed] });
  assert.deepEqual(plan.files, [reviewed, fresh]);
  assert.deepEqual(plan.mac, [fresh]);
  assert.deepEqual(plan.linux, [reviewed]);
  assert.deepEqual(plan.exceptions, [excluded]);
  assert.equal(plan.commands.mac.slice(0, 2).join(' '), 'scripts/heavy-lock.sh env');
  assert.deepEqual(plan.commands.mac.slice(-5), ['node', '--test', '--test-concurrency=1', '--test-reporter=spec', fresh]);
  assert.deepEqual(plan.macEnv, { MADO_HEAVY_LOCK_WAIT_SECS: process.env.MADO_HEAVY_LOCK_WAIT_SECS || '3600' });
});

test('1123 duplicate mac fields cannot hide a selector result in a saved plan', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'selector-evidence-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, 'scripts/ci'), { recursive: true });
  fs.writeFileSync(path.join(root, 'scripts/ci/selected.test.mjs'), '');
  const selection = nodeLaneFiles(root, null, readExceptions(NODE_LANE_EXCEPTIONS));
  const plan = buildPlan({ head: 'a'.repeat(40), ...selection, linuxAllowlist: [] });
  assert.deepEqual(plan.mac, ['scripts/ci/selected.test.mjs']);
  const filename = path.join(root, 'plan.json'), out = path.join(root, 'result.json');
  fs.writeFileSync(filename, JSON.stringify(plan).replace('{', '{"mac":[],'));
  const cli = new URL('../../../../scripts/perf/node-split.mjs', import.meta.url).pathname;
  const result = spawnSync(process.execPath, [cli, 'record-linux', '--worktree', root, '--plan', filename,
    '--batch', 'other', '--summary', 'unused.txt', '--tap', 'unused.log',
    '--start', '1', '--end', '2', '--exit', '0', '--out', out], { encoding: 'utf8' });
  assert.equal(result.status, 2);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /duplicate.*mac/i);
  assert.equal(fs.existsSync(out), false);
});

// #1148 (#1145 1a): the reverse, condition-aware parity check. Every local node lane file runs in CI on every PR class.
const A = 'scripts/ci/a.test.mjs';
function gapTree(t, files = {[A]: ''}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pr-class-'));
  t.after(() => fs.rmSync(dir, {recursive: true, force: true}));
  for (const [rel, body] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, rel)), {recursive: true}); fs.writeFileSync(path.join(dir, rel), body);
  }
  return dir;
}
const onPr = 'on:\n  pull_request:\n';
function jobYaml(id, {needs = 'changes', iff, runsOn = 'ubuntu-latest', steps} = {}) {
  const head = [`  ${id}:`, needs ? `    needs: ${Array.isArray(needs) ? `[${needs.join(', ')}]` : needs}` : null,
    iff ? `    if: ${iff}` : null, `    runs-on: ${runsOn}`, '    steps:'];
  const body = (steps ?? [{run: 'node --test scripts/ci/*.test.mjs'}]).flatMap(s =>
    ['      - name: step', s.iff ? `        if: ${s.iff}` : null, `        run: ${s.run}`]);
  return [...head, ...body].filter(line => line !== null).join('\n') + '\n';
}
const changesJob = jobYaml('changes', {needs: null, steps: [{run: 'echo classify'}]});
const wf = (jobs, on = onPr) => `name: T\n${on}jobs:\n${changesJob}${jobs.join('')}`;
const gate = iff => wf([jobYaml('t', {iff})]);
const isGapLine = line => /^(docs-only|agents-only|native): /.test(line);
const classesOf = lines => [...new Set(lines.filter(isGapLine).map(line => line.split(':')[0]))].sort();
const problemsOf = lines => lines.filter(line => !isGapLine(line) && !line.startsWith('stale pending: '));
const ALL = ['agents-only', 'docs-only', 'native'];
// #1149: fixture text built at run time, so this file's own source has no darwin-skip marker and ci-gaps lets it run on Linux.
const DARWIN = 'darwin';
const NOT_NATIVE = ['agents-only', 'docs-only'];

test('1148 WI-1 AC-1: a test only in a native-gated job is uncovered on docs-only and agents-only PRs', t => {
  const dir = gapTree(t);
  assert.deepEqual(Object.keys(PR_CLASSES).sort(), ALL);
  assert.deepEqual(prClassGaps(dir, [gate("needs.changes.outputs.native == 'true'")], [], []),
    ['agents-only: scripts/ci/a.test.mjs', 'docs-only: scripts/ci/a.test.mjs']);
  assert.deepEqual(prClassGaps(dir, [gate('')], [], []), []);
  assert.deepEqual(prClassGaps(dir, [gate("${{ needs.changes.outputs.native == 'true' }}")], [], []),
    ['agents-only: scripts/ci/a.test.mjs', 'docs-only: scripts/ci/a.test.mjs']);
  assert.deepEqual(prClassGaps(dir, [gate('${{ always() }}')], [], []), []);
  assert.deepEqual(prClassGaps(dir, [], [], []), ALL.map(c => `${c}: ${A}`), 'no workflow runs nothing');
});

test('1148 WI-1 trigger filters decide which PR classes run the workflow', t => {
  const dir = gapTree(t);
  const cases = [
    ["on:\n  pull_request:\n    paths:\n      - 'docs/**'\n", ['agents-only', 'native']],
    ["on:\n  pull_request:\n    paths-ignore: ['docs/**']\n", ['docs-only']],
    ['on:\n  pull_request:\n    branches: [main]\n', []],
    ['on:\n  pull_request:\n    types: [opened, synchronize]\n', []],
    ['on: [pull_request, push]\n', []],
    ['on: pull_request\n', []],
    ['on:\n  push:\n    branches: [main]\n', ALL],
    ['on:\n  workflow_dispatch:\n', ALL],
  ];
  for (const [on, expected] of cases) {
    const lines = prClassGaps(dir, [wf([jobYaml('t', {})], on)], [], []);
    assert.deepEqual(classesOf(lines), expected, on);
    assert.deepEqual(problemsOf(lines), [], on);
  }
  const bogus = prClassGaps(dir, [wf([jobYaml('t', {})], 'on:\n  pull_request:\n    bogus: x\n')], [], []);
  assert.deepEqual(classesOf(bogus), ALL);
  assert.equal(problemsOf(bogus).length, 1);
  assert.match(problemsOf(bogus)[0], /bogus/);
});

test('1148 WI-1 expression evaluator: operators, references and status functions per PR class', t => {
  const dir = gapTree(t);
  const rows = [
    ["github.event_name == 'pull_request'", []],
    ["github.event_name != 'pull_request'", ALL],
    ["github.event_name == 'PULL_REQUEST'", []],
    ["needs.changes.outputs.native != 'true'", ['native']],
    ["!(needs.changes.outputs.native == 'true')", ['native']],
    ["needs.changes.outputs.native == 'true' || github.event_name == 'pull_request'", []],
    ["needs.changes.outputs.native == 'true' && github.event_name == 'pull_request'", NOT_NATIVE],
    ["(needs.changes.outputs.native == 'false' || github.event_name == 'push') && always()", ['native']],
    ["needs.changes.outputs.site == 'true'", ALL],
    ["needs.changes.outputs.site != 'true'", []],
    ["inputs.app_tests == ''", []],
    ['inputs.app_tests', ALL],
    ['!inputs.cold', []],
    ["needs.changes.result == 'success'", []],
    ['!cancelled()', []],
    ['failure()', ALL],
    ['success()', []],
    ["github.event_name == 'pull_request' && needs.changes.outputs.site == 'true'", ALL],
  ];
  for (const [iff, expected] of rows) {
    const lines = prClassGaps(dir, [gate(iff)], [], []);
    assert.deepEqual(classesOf(lines), expected, iff);
    assert.deepEqual(problemsOf(lines), [], iff);
  }
  const reuse = wf([jobYaml('tooling-decision', {needs: null, steps: [{run: 'echo decide'}]}),
    jobYaml('t', {needs: 'tooling-decision', iff: "needs.tooling-decision.result == 'success' && needs.tooling-decision.outputs.run == 'true'"})]);
  assert.deepEqual(prClassGaps(dir, [reuse], [], []), [], 'a reused Agent tooling run counts as a run (#1135 owns the reuse proof)');
});

test('1148 WI-1 a skipped need skips the job unless its condition has a status function', t => {
  const dir = gapTree(t);
  const a = jobYaml('a', {iff: "needs.changes.outputs.native == 'true'", steps: [{run: 'echo native'}]});
  const variants = [
    [[a, jobYaml('b', {needs: 'a'})], NOT_NATIVE],
    [[a, jobYaml('b', {needs: 'a', iff: 'always()'})], []],
    [[a, jobYaml('b', {needs: 'a', iff: '${{ !cancelled() }}'})], []],
    [[a, jobYaml('b', {needs: 'a', steps: [{run: 'echo b'}]}), jobYaml('c', {needs: 'b'})], NOT_NATIVE],
    [[a, jobYaml('b', {needs: ['a', 'changes'], iff: 'success()'})], NOT_NATIVE],
    [[a, jobYaml('b', {needs: ['changes', 'a'], iff: "always() && needs.a.result == 'skipped'"})], ['native']],
    [[a, jobYaml('b', {needs: 'a', iff: "github.event_name == 'pull_request'"})], NOT_NATIVE],
  ];
  for (const [jobs, expected] of variants) {
    const lines = prClassGaps(dir, [wf(jobs)], [], []);
    assert.deepEqual(classesOf(lines), expected, jobs.join(''));
    assert.deepEqual(problemsOf(lines), [], jobs.join(''));
  }
});

test('1148 WI-1 an unknown reference, function or a broken expression fails closed with one problem line', t => {
  const dir = gapTree(t);
  for (const [iff, token] of [["needs.changes.outputs.mystery == 'true'", 'mystery'], ["(needs.changes.outputs.native == 'true'", '('],
    ["contains(github.head_ref, 'x')", 'contains'], ["github.ref == 'refs/heads/main'", 'github.ref'], ["needs.other.result == 'success'", 'needs.other']]) {
    const lines = prClassGaps(dir, [gate(iff)], [], []);
    assert.deepEqual(classesOf(lines), ALL, iff);
    const problems = problemsOf(lines);
    assert.equal(problems.length, 1, `${iff}: ${JSON.stringify(problems)}`);
    assert.ok(problems[0].includes(token), `${iff}: ${problems[0]}`);
  }
  const unknownNeed = prClassGaps(dir, [wf([jobYaml('t', {needs: 'ghost'})])], [], []);
  assert.deepEqual(classesOf(unknownNeed), ALL);
  assert.ok(problemsOf(unknownNeed).some(p => p.includes('ghost')), JSON.stringify(unknownNeed));
});

test('1148 WI-1 conditions off the test path are not evaluated; on the path they are', t => {
  const dir = gapTree(t);
  const others = [jobYaml('release', {iff: "needs.changes.outputs.release_contents != 'false'", steps: [{run: 'echo r'}]}),
    jobYaml('deploy', {iff: "github.ref == 'refs/heads/main'", steps: [{run: 'echo d'}]}),
    jobYaml('broken', {iff: '((', steps: [{run: 'echo b'}]})];
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {}), ...others])], [], []), []);
  const onPath = prClassGaps(dir, [wf([jobYaml('t', {needs: ['changes', 'deploy']}), ...others])], [], []);
  assert.deepEqual(classesOf(onPath), ALL);
  assert.equal(problemsOf(onPath).length, 1);
  assert.match(problemsOf(onPath)[0], /github\.ref/);
});

test('1148 WI-1 a step condition gates only its own step', t => {
  const dir = gapTree(t);
  const run = 'node --test scripts/ci/*.test.mjs';
  for (const [steps, expected] of [
    [[{iff: "github.event_name == 'push'", run}], ALL],
    [[{iff: 'always()', run}], []],
    [[{iff: "needs.changes.outputs.native == 'true'", run}], NOT_NATIVE],
    [[{iff: "github.ref == 'x'", run: 'echo hi'}, {run}], []],
    [[{iff: "github.event_name == 'push'", run}, {run: 'node --test scripts/ci/a.test.mjs'}], []],
  ]) {
    const lines = prClassGaps(dir, [wf([jobYaml('t', {steps})])], [], []);
    assert.deepEqual(classesOf(lines), expected, JSON.stringify(steps));
    assert.deepEqual(problemsOf(lines), [], JSON.stringify(steps));
  }
});

test('1148 WI-1 a test named macos or skipping off darwin must run in a macOS job', t => {
  const dir = gapTree(t, {[A]: '', 'scripts/ci/b-macos.test.mjs': '',
    'scripts/ci/c.test.mjs': `test('x', { skip: process.platform !== '${DARWIN}' }, () => {});\n`,
    'scripts/ci/d.test.mjs': `const real = process.platform!=="${DARWIN}" ? "needs macOS" : false;\n`});
  const mac = ['scripts/ci/b-macos.test.mjs', 'scripts/ci/c.test.mjs', 'scripts/ci/d.test.mjs'];
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {})])], [], []), ALL.flatMap(c => mac.map(f => `${c}: ${f}`)).sort());
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {runsOn: 'macos-26'})])], [], []), []);
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {}), jobYaml('m', {runsOn: 'macos-26', steps: [{run: `node --test ${mac.join(' ')}`}]})])], [], []), []);
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {runsOn: 'macos-26', iff: "needs.changes.outputs.native == 'true'"}), jobYaml('l', {})])], [], []),
    NOT_NATIVE.flatMap(c => mac.map(f => `${c}: ${f}`)).sort(), 'a Linux run does not cover a macOS-only file');
});

test('1148 WI-1 exceptions drop a file; pending removes its gaps and is stale once it removes none', t => {
  const dir = gapTree(t, {[A]: '', 'scripts/ci/b.test.mjs': ''});
  const native = gate("needs.changes.outputs.native == 'true'");
  assert.deepEqual(prClassGaps(dir, [native], [{file: 'scripts/ci/*.test.mjs', reason: 'x'.repeat(30), ticket: '#1'}], []), []);
  const entry = file => ({file, reason: 'x'.repeat(30), ticket: '#1149'});
  assert.deepEqual(prClassGaps(dir, [native], [], [entry(A), entry('scripts/gone/*.test.mjs')]),
    ['agents-only: scripts/ci/b.test.mjs', 'docs-only: scripts/ci/b.test.mjs', 'stale pending: scripts/gone/*.test.mjs']);
  assert.deepEqual(prClassGaps(dir, [gate('')], [], [entry(A)]), [`stale pending: ${A}`], 'an existing but covered file is stale');
});

test('1148 WI-1 readPending accepts reviewed entries and rejects every malformed list', t => {
  const dir = gapTree(t, {});
  const write = (name, body) => { const file = path.join(dir, name); fs.writeFileSync(file, body); return file; };
  const good = {file: '.agents/skills/mado-delegator/scripts/*.test.mjs', reason: 'no CI job runs these yet; 1b adds it', ticket: '#1149'};
  assert.deepEqual(readPending(write('good.json', JSON.stringify({pending: [good]}))), [good]);
  assert.deepEqual(readPending(write('empty.json', JSON.stringify({pending: []}))), []);
  for (const [name, body] of [['object', {pending: {}}], ['missing', {}], ['noReason', {pending: [{file: 'a', ticket: '#1'}]}],
    ['shortReason', {pending: [{file: 'a', reason: 'too short', ticket: '#1'}]}], ['badTicket', {pending: [{...good, ticket: '1149'}]}],
    ['emptyFile', {pending: [{...good, file: ''}]}]]) {
    assert.throws(() => readPending(write(`${name}.json`, JSON.stringify(body))), /pending/, name);
  }
  assert.throws(() => readPending(write('bad.json', 'not json')));
  assert.throws(() => readPending(path.join(dir, 'missing.json')));
});

test('1148 WI-1 ci-gaps prints each gap and exits 1', t => {
  const dir = gapTree(t);
  fs.mkdirSync(path.join(dir, '.github/workflows'), {recursive: true});
  fs.writeFileSync(path.join(dir, '.github/workflows/ci.yml'), gate("needs.changes.outputs.native == 'true'"));
  const result = spawnSync(process.execPath, [new URL('./owner-gates-tools.mjs', import.meta.url).pathname, 'ci-gaps', dir], {encoding: 'utf8'});
  assert.equal(result.status, 1, result.stderr);
  const lines = result.stdout.trim().split('\n');
  assert.ok(lines.includes(`docs-only: ${A}`) && lines.includes(`agents-only: ${A}`), result.stdout);
  assert.ok(!lines.includes(`native: ${A}`), result.stdout);
});

// Seeded generator for the properties (no property library in this repo): mulberry32, fixed seeds, failures name the seed.
function rng(seed) {
  return () => { seed |= 0; seed = seed + 0x6D2B79F5 | 0; let x = Math.imul(seed ^ seed >>> 15, 1 | seed);
    x = x + Math.imul(x ^ x >>> 7, 61 | x) ^ x; return ((x ^ x >>> 14) >>> 0) / 4294967296; };
}
const pick = (r, list) => list[Math.floor(r() * list.length)];
const ATOMS = ["needs.changes.outputs.native == 'true'", "needs.changes.outputs.native != 'true'", "github.event_name == 'pull_request'",
  "needs.changes.outputs.site == 'true'", "github.event_name == 'push'"];
const STATUS = ['always()', 'success()', '!cancelled()'];
function genWorkflow(r) {
  const n = 1 + Math.floor(r() * 4), ids = Array.from({length: n}, (_, i) => `j${i}`), jobs = [];
  const runs = ['node --test scripts/ci/*.test.mjs', 'node --test scripts/ci/a.test.mjs', 'node --test scripts/site/*.test.mjs', 'echo x'];
  for (const [i, id] of ids.entries()) {
    const needs = ['changes', ...ids.slice(0, i).filter(() => r() < 0.4)];
    const roll = r();
    const iff = roll < 0.25 ? '' : roll < 0.6 ? pick(r, ATOMS) : roll < 0.75 ? pick(r, STATUS)
      : `${pick(r, ATOMS)} ${r() < 0.5 ? '&&' : '||'} ${pick(r, [...ATOMS, ...STATUS])}`;
    jobs.push({id, needs, iff, runsOn: r() < 0.3 ? 'macos-26' : 'ubuntu-latest', steps: [{run: pick(r, runs)}, ...(r() < 0.5 ? [{run: pick(r, runs), iff: r() < 0.3 ? pick(r, ATOMS) : ''}] : [])]});
  }
  return jobs;
}
const render = jobs => wf(jobs.map(j => jobYaml(j.id, j)));
const propTree = t => gapTree(t, {[A]: '', 'scripts/ci/b.test.mjs': '', 'scripts/ci/c-macos.test.mjs': '', 'scripts/site/s.test.mjs': ''});

test('1148 WI-1 P1 monotonicity: a stricter condition never removes a gap; an ungated macOS run of everything removes all', t => {
  const dir = propTree(t);
  for (let seed = 1; seed <= 150; seed++) {
    const r = rng(seed), jobs = genWorkflow(r);
    const before = prClassGaps(dir, [render(jobs)], [], []);
    const victim = pick(r, jobs), atom = pick(r, ATOMS);
    const stricter = jobs.map(j => j !== victim ? j : {...j, iff: j.iff ? `(${j.iff}) && ${atom}` : atom});
    const after = new Set(prClassGaps(dir, [render(stricter)], [], []));
    for (const line of before.filter(isGapLine)) assert.ok(after.has(line), `seed ${seed}: ${line} vanished\n${render(stricter)}`);
    const all = [...jobs, {id: 'all', needs: 'changes', runsOn: 'macos-26', steps: [{run: 'node --test scripts/ci/*.test.mjs scripts/site/*.test.mjs'}]}];
    assert.deepEqual(prClassGaps(dir, [render(all)], [], []).filter(isGapLine), [], `seed ${seed}`);
  }
});

test('1148 WI-1 P2 pending conservation: pending removes exactly the matching gaps and reports globs that remove none', t => {
  const dir = propTree(t);
  const globs = [A, 'scripts/ci/*.test.mjs', 'scripts/site/*.test.mjs', 'scripts/none/*.test.mjs'];
  for (let seed = 1; seed <= 100; seed++) {
    const r = rng(seed), text = render(genWorkflow(r));
    const chosen = globs.filter(() => r() < 0.5);
    const base = prClassGaps(dir, [text], [], []);
    const files = glob => expandPattern(dir, glob);
    const removedBy = glob => base.filter(l => isGapLine(l) && files(glob).includes(l.slice(l.indexOf(': ') + 2)));
    const expected = [...base.filter(l => !chosen.some(g => removedBy(g).includes(l))),
      ...chosen.filter(g => !removedBy(g).length).map(g => `stale pending: ${g}`)].sort();
    assert.deepEqual(prClassGaps(dir, [text], [], chosen.map(file => ({file, reason: 'x'.repeat(30), ticket: '#1149'}))), expected, `seed ${seed}`);
  }
});

test('1148 WI-1 P3 determinism: order, repetition and duplicates do not change the sorted unique result', t => {
  const dir = propTree(t);
  for (let seed = 1; seed <= 80; seed++) {
    const r = rng(seed), texts = [render(genWorkflow(r)), render(genWorkflow(r)).replace('name: T', 'name: U')];
    const once = prClassGaps(dir, texts, [], []);
    assert.deepEqual(once, [...new Set(once)].sort(), `seed ${seed}`);
    assert.deepEqual(prClassGaps(dir, [...texts].reverse(), [], []), once, `seed ${seed}`);
    assert.deepEqual(prClassGaps(dir, [...texts, texts[0]], [], []), once, `seed ${seed}`);
  }
});

// Spec adversary (2026-12-18) gaps 1-3: the macOS run must be of the same file on the same class; the real darwin markers
// are recognised; a step condition never revives a skipped job.
test('1148 WI-1 adversary: a macOS job covers only the macOS files it runs, on the classes it runs', t => {
  const dir = gapTree(t, {[A]: '', 'scripts/ci/b-macos.test.mjs': '', 'scripts/ci/c.test.mjs': `test('x', { skip: process.platform !== '${DARWIN}' }, () => {});\n`});
  const mac = ['scripts/ci/b-macos.test.mjs', 'scripts/ci/c.test.mjs'];
  const linux = jobYaml('t', {});
  assert.deepEqual(prClassGaps(dir, [wf([linux, jobYaml('m', {runsOn: 'macos-26', steps: [{run: `node --test ${A}`}]})])], [], []),
    ALL.flatMap(c => mac.map(f => `${c}: ${f}`)).sort());
  assert.deepEqual(prClassGaps(dir, [wf([linux, jobYaml('m', {runsOn: 'macos-26', iff: "needs.changes.outputs.native == 'true'",
    steps: [{run: `node --test ${mac.join(' ')}`}]})])], [], []), NOT_NATIVE.flatMap(c => mac.map(f => `${c}: ${f}`)).sort());
});

test('1148 WI-1 adversary: the real darwin-only files need macOS, a file without the marker does not', () => {
  const text = wf([jobYaml('t', {steps: [{run: 'node --test scripts/ci/*.test.mjs scripts/release/*.test.mjs'}]})]);
  const lines = prClassGaps(repo, [text], readExceptions(NODE_LANE_EXCEPTIONS), []);
  for (const c of ALL) {
    for (const file of ['scripts/ci/cache-key.test.mjs', 'scripts/ci/test-watchdog.test.mjs', 'scripts/release/release-build.test.mjs'])
      assert.ok(lines.includes(`${c}: ${file}`), `${c}: ${file}`);
    assert.ok(!lines.includes(`${c}: scripts/ci/name-checks-ci.test.mjs`), c);
    assert.ok(!lines.includes(`${c}: scripts/ci/for-where-ban.test.mjs`), c);
  }
});

test('1148 WI-1 adversary: a step always() inside a skipped job does not run', t => {
  const dir = gapTree(t);
  for (const stepIf of ['always()', '${{ !cancelled() }}']) {
    const text = wf([jobYaml('t', {iff: "needs.changes.outputs.native == 'true'", steps: [{iff: stepIf, run: 'node --test scripts/ci/*.test.mjs'}]})]);
    assert.deepEqual(prClassGaps(dir, [text], [], []), ['agents-only: scripts/ci/a.test.mjs', 'docs-only: scripts/ci/a.test.mjs'], stepIf);
  }
});

// #1148 WI-3 (ticket AC-2), replaced by #1149 (#1145 1b) as it asked: on this repository every local node lane file runs
// in CI on docs-only, agents-only and native PRs and on a CI dispatch, the 1b pending list is empty, and ci-gaps prints
// nothing. CI runs this file (Agent skill tests), so a new scripts/ci test in no CI list fails a pull request (#1148 M2).
test('1149 WI-1 every lane file runs in CI on every PR class with an empty 1b pending list; ci-gaps prints nothing', () => {
  const exceptions = readExceptions(NODE_LANE_EXCEPTIONS);
  assert.deepEqual(readPending(NODE_LANE_CI_PENDING), []);
  assert.deepEqual(prClassGaps(repo, workflowTexts(), exceptions, []), []);
  const cli = spawnSync(process.execPath, [new URL('./owner-gates-tools.mjs', import.meta.url).pathname, 'ci-gaps', repo], {encoding: 'utf8'});
  assert.equal(cli.status, 0, cli.stdout + cli.stderr);
  assert.equal(cli.stdout, '');
});

// #1149 WI-1: the .agents files run in one Linux job of CI that no condition skips, serially as in the local node lane.
test('1149 WI-1 CI runs both .agents test globs serially in an ungated ubuntu job', () => {
  const ci = fs.readFileSync(path.join(repo, '.github/workflows/ci.yml'), 'utf8');
  const job = /\n  agents-tests:\n([\s\S]*?)(?=\n  [A-Za-z0-9_-]+:\n|$)/.exec(ci)?.[1];
  assert.ok(job, 'ci.yml has an agents-tests job');
  assert.match(job, /^    name: Agent skill tests$/m);
  assert.match(job, /^    runs-on: ubuntu-latest$/m);
  assert.match(job, /^    timeout-minutes: \d+$/m);
  assert.doesNotMatch(job, /^    (if|needs):/m, 'no job condition or need can skip it');
  const run = job.split('\n').find(line => /node --test /.test(line)) ?? '';
  assert.match(run, /--test-concurrency=1\b/);
  for (const glob of ['.agents/skills/mado-delegator/scripts/*.test.mjs', '.agents/skills/mado-verify/tests/*.test.mjs'])
    assert.ok(run.split(/\s+/).includes(glob), glob);
  for (const step of job.split(/\n      - /).slice(1)) assert.doesNotMatch(step, /^ {8}if:/m, `no step condition: ${step.split('\n')[0]}`);
  // #1149 fix1 (amended): the ubuntu runner sets no TMPDIR, so os.tmpdir() is /tmp, which the fixtures refuse on purpose
  // (#941). A step after the zsh install and before the tests makes a TMPDIR under $RUNNER_TEMP, refuses /tmp, and
  // exports it through $GITHUB_ENV. No step env and no ${{ in it; the test step keeps its single-line run and no env.
  const steps = job.split(/\n      - /).slice(1);
  const names = steps.map(step => /^name: (.*)$/m.exec(step)?.[1]);
  const at = name => names.indexOf(name);
  assert.ok(at(TMPDIR_STEP) > at('Install zsh for the skill scripts') && at('Install zsh for the skill scripts') >= 0, names.join(' | '));
  assert.equal(at('Test .agents skill scripts'), at(TMPDIR_STEP) + 1, names.join(' | '));
  const scratch = steps[at(TMPDIR_STEP)];
  assert.doesNotMatch(scratch, /^ {8}(env|if|shell|working-directory):/m);
  assert.ok(!scratch.includes('${{'), 'no expression in the scratch step');
  const script = tmpdirStepScript(job);
  assert.match(script, /mktemp -d "\$RUNNER_TEMP\//);
  assert.match(script, /realpath /);
  assert.match(script, /\/private\/tmp/, 'refuses the macOS spelling too');
  assert.match(script, /^echo "TMPDIR=\$real" >> "\$GITHUB_ENV"$/m);
  const testStep = steps[at('Test .agents skill scripts')];
  assert.doesNotMatch(testStep, /^ {8}env:/m, 'the test step has no env');
  assert.match(testStep, /^ {8}run: node --test /m, 'the test step keeps its single-line run');
});

const TMPDIR_STEP = 'Make a TMPDIR outside /tmp';
function tmpdirStepScript(job) {
  const step = job.split(/\n      - /).find(s => s.startsWith(`name: ${TMPDIR_STEP}\n`)) ?? '';
  const block = /^ {8}run: \|\n((?: {10}.*\n?|\n)+)/m.exec(step)?.[1] ?? '';
  return block.split('\n').map(line => line.slice(10)).join('\n');
}

// #1149 fix1 (amended): run the step's own script with bash -eo pipefail as GitHub does. Stand-in realpath/mktemp
// let it see real paths that cannot be created here; the /tmp comparison is by path component, so /tmp-x passes.
test('1149 WI-6 the TMPDIR step exports a writable dir under RUNNER_TEMP and refuses /tmp by path component', t => {
  const ci = fs.readFileSync(path.join(repo, '.github/workflows/ci.yml'), 'utf8');
  const job = /\n  agents-tests:\n([\s\S]*?)(?=\n  [A-Za-z0-9_-]+:\n|$)/.exec(ci)?.[1] ?? '';
  const script = tmpdirStepScript(job);
  assert.ok(script.trim(), `ci.yml agents-tests has a "${TMPDIR_STEP}" step with a run block`);
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1149-tmpdir-')));
  t.after(() => { spawnSync('chmod', ['-R', 'u+w', dir]); fs.rmSync(dir, { recursive: true, force: true }); });
  const fakes = path.join(dir, 'fakes');
  fs.mkdirSync(fakes);
  fs.writeFileSync(path.join(fakes, 'realpath'), '#!/bin/sh\nprintf "%s\\n" "$FAKE_REAL"\n', { mode: 0o755 });
  fs.writeFileSync(path.join(fakes, 'mktemp'), '#!/bin/sh\nprintf "%s\\n" "$FAKE_MKTEMP"\n', { mode: 0o755 });
  let n = 0;
  const run = (env, { fakeReal, fakeMktemp } = {}) => {
    const runnerTemp = path.join(dir, `rt-${++n}`);
    fs.mkdirSync(runnerTemp);
    const ghEnv = path.join(dir, `github-env-${n}`);
    fs.writeFileSync(ghEnv, '');
    const fake = fakeReal !== undefined || fakeMktemp !== undefined;
    const r = spawnSync('bash', ['--noprofile', '--norc', '-eo', 'pipefail', '-c', script], {
      encoding: 'utf8',
      env: { PATH: fake ? `${fakes}:${process.env.PATH}` : process.env.PATH, RUNNER_TEMP: runnerTemp, GITHUB_ENV: ghEnv,
        FAKE_REAL: fakeReal ?? '', FAKE_MKTEMP: fakeMktemp ?? path.join(runnerTemp, 'made'), ...env },
    });
    if (fake && fakeMktemp === undefined) fs.mkdirSync(path.join(runnerTemp, 'made'), { recursive: true });
    return { ...r, runnerTemp, exported: fs.readFileSync(ghEnv, 'utf8') };
  };

  // Real tools: a fresh agent-skill-tests.* directory directly under RUNNER_TEMP, exported by its real path.
  const ok = run({});
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  const m = /^TMPDIR=(.+)\n$/.exec(ok.exported);
  assert.ok(m, `one TMPDIR line in GITHUB_ENV: ${JSON.stringify(ok.exported)}`);
  assert.equal(path.dirname(m[1]), fs.realpathSync(ok.runnerTemp));
  assert.match(path.basename(m[1]), /^agent-skill-tests\./);
  assert.ok(fs.statSync(m[1]).isDirectory());
  assert.equal(run({}).exported === ok.exported, false, 'each run makes its own directory');

  // RUNNER_TEMP unset: refused, nothing exported.
  const unset = run({ RUNNER_TEMP: '' });
  assert.notEqual(unset.status, 0);
  assert.equal(unset.exported, '');

  // A real path that is /tmp or /private/tmp, or inside them, is refused and nothing is exported.
  for (const real of ['/tmp', '/tmp/', '/tmp/x', '/tmp/a/b', '/private/tmp', '/private/tmp/x']) {
    const made = path.join(dir, `made-${++n}`);
    fs.mkdirSync(made);
    const r = run({}, { fakeReal: real, fakeMktemp: made });
    assert.notEqual(r.status, 0, real);
    assert.match(r.stdout + r.stderr, /under \/tmp/, real);
    assert.equal(r.exported, '', real);
  }
  // Other names that only start like /tmp pass.
  for (const real of ['/tmp-x/s', '/tmpx', '/private/tmpx/s', '/var/tmp/s', '/home/runner/work/_temp/agent-skill-tests.ab12']) {
    const made = path.join(dir, `made-${++n}`);
    fs.mkdirSync(made);
    const r = run({}, { fakeReal: real, fakeMktemp: made });
    assert.equal(r.status, 0, `${real}: ${r.stdout}${r.stderr}`);
    assert.equal(r.exported, `TMPDIR=${real}\n`, real);
  }
  // Not a directory, or not writable: refused.
  const file = path.join(dir, 'a-file');
  fs.writeFileSync(file, '');
  const notDir = run({}, { fakeReal: '/home/runner/x', fakeMktemp: file });
  assert.notEqual(notDir.status, 0);
  assert.equal(notDir.exported, '');
  if (process.getuid?.() !== 0) {
    const ro = path.join(dir, 'read-only');
    fs.mkdirSync(ro, { mode: 0o555 });
    const r = run({}, { fakeReal: '/home/runner/y', fakeMktemp: ro });
    assert.notEqual(r.status, 0);
    assert.equal(r.exported, '');
  }
});

// #1149 WI-2 (#1148 M1): a workflow that a manual dispatch can start must run, on a dispatch, every lane file it runs on a
// native PR (native=true and site unset there, as the CI classifier and help-site step give). Gap lines: `dispatch: <file>`.
const onPrAndDispatch = 'on:\n  pull_request:\n  workflow_dispatch:\n    inputs:\n      x:\n        default: \'\'\n';
const NOT_ON_DISPATCH = "github.event_name != 'workflow_dispatch'";
test('1149 WI-2 a file run on native PRs but skipped on dispatch is a dispatch gap (job or step condition)', t => {
  const dir = gapTree(t);
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {iff: NOT_ON_DISPATCH})], onPrAndDispatch)], [], []), [`dispatch: ${A}`]);
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {steps: [{run: `node --test ${A}`, iff: NOT_ON_DISPATCH}]})], onPrAndDispatch)], [], []),
    [`dispatch: ${A}`]);
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {})], onPrAndDispatch)], [], []), [], 'an ungated job runs on dispatch');
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {iff: "github.event_name == 'workflow_dispatch' || github.event_name == 'pull_request'"})], onPrAndDispatch)], [], []), []);
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {iff: NOT_ON_DISPATCH})])], [], []), [], 'no workflow_dispatch trigger: no dispatch requirement');
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {iff: NOT_ON_DISPATCH})], 'on: [pull_request, workflow_dispatch]\n')], [], []), [`dispatch: ${A}`]);
});

test('1149 WI-2 dispatch sets native=true and leaves site unset; a dispatch-only job counts', t => {
  const dir = gapTree(t);
  const native = wf([jobYaml('t', {iff: "needs.changes.outputs.native == 'true'"})], onPrAndDispatch);
  assert.deepEqual(prClassGaps(dir, [native], [], []), NOT_NATIVE.map(c => `${c}: ${A}`), 'a native-gated job runs on dispatch');
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {iff: "needs.changes.outputs.site != 'true'"})], onPrAndDispatch)], [], []), []);
  assert.deepEqual(prClassGaps(dir, [wf([jobYaml('t', {iff: "needs.changes.outputs.site == 'false'"})], onPrAndDispatch)], [], []),
    [`dispatch: ${A}`], 'site is empty on dispatch, never false');
  const split = wf([jobYaml('pr', {iff: NOT_ON_DISPATCH}), jobYaml('manual', {iff: "github.event_name == 'workflow_dispatch'"})], onPrAndDispatch);
  assert.deepEqual(prClassGaps(dir, [split], [], []), []);
});

test('1149 WI-2 a macOS-only file needs a macOS job on dispatch too; only dispatchable workflows are required', t => {
  const mac = 'scripts/ci/c-macos.test.mjs';
  const dir = gapTree(t, {[A]: '', [mac]: ''});
  const m = (iff, on = onPrAndDispatch) => wf([jobYaml('l', {}), jobYaml('m', {runsOn: 'macos-26', iff, steps: [{run: `node --test ${mac}`}]})], on);
  assert.deepEqual(prClassGaps(dir, [m('')], [], []), []);
  assert.deepEqual(prClassGaps(dir, [m(NOT_ON_DISPATCH)], [], []), [`dispatch: ${mac}`]);
  const linuxOnDispatch = wf([jobYaml('l', {}), jobYaml('m', {runsOn: 'macos-26', iff: NOT_ON_DISPATCH, steps: [{run: `node --test ${mac}`}]}),
    jobYaml('x', {iff: "github.event_name == 'workflow_dispatch'", steps: [{run: `node --test ${mac}`}]})], onPrAndDispatch);
  assert.deepEqual(prClassGaps(dir, [linuxOnDispatch], [], []), [`dispatch: ${mac}`], 'a Linux run of a macOS file is no dispatch coverage');
  const prOnly = wf([jobYaml('p', {steps: [{run: `node --test ${A}`}]})]);
  assert.deepEqual(prClassGaps(dir, [prOnly, m(NOT_ON_DISPATCH)], [], []).filter(l => l.startsWith('dispatch: ')), [`dispatch: ${mac}`],
    'a file only a PR-only workflow runs is not required on dispatch');
});

test('1149 WI-2 ci-gaps on this repository: CI runs on dispatch every file it runs on a native PR', () => {
  const ci = fs.readFileSync(path.join(repo, '.github/workflows/ci.yml'), 'utf8');
  assert.deepEqual(prClassGaps(repo, [ci], readExceptions(NODE_LANE_EXCEPTIONS), []).filter(l => l.startsWith('dispatch: ')), []);
  const before = ci.replace(/(\n  design-check:\n    name: Design check\n)/, `$1    if: ${NOT_ON_DISPATCH}\n`);
  assert.notEqual(before, ci, 'the #1148 job-level dispatch skip is gone');
  const gaps = prClassGaps(repo, [before], readExceptions(NODE_LANE_EXCEPTIONS), []).filter(l => l.startsWith('dispatch: '));
  assert.ok(gaps.includes('dispatch: scripts/ci/walking-skeleton.test.mjs') && gaps.includes('dispatch: scripts/site/check.test.mjs'), gaps.join('\n'));
});

// #1151 (#1145 1d): one Node version source. `.nvmrc` holds the major; every actions/setup-node step in
// .github/workflows names that major (node-version) or reads .nvmrc itself (node-version-file: .nvmrc). Text scan, no
// YAML parser, like runBlocks: a step is the `- ` item that holds the `uses:` line; its `with:` block is read whole.
const SETUP_NODE = /^(\s*)(?:-\s+)?uses:\s*['"]?actions\/setup-node@/;
const scalar = value => value.replace(/\s+#.*$/, '').trim().replace(/^(['"])(.*)\1$/, '$2');
function setupNodeSteps(text, file) {
  const lines = text.split('\n');
  const steps = [];
  lines.forEach((line, i) => {
    if (!SETUP_NODE.test(line)) return;
    const keyCol = line.indexOf('uses:');
    const dashCol = keyCol - 2;
    let start = i;
    while (start > 0 && !(lines[start].indexOf('-') === dashCol && /^\s*-\s/.test(lines[start]))) start--;
    let end = start + 1;
    while (end < lines.length && (!lines[end].trim() || /^\s*#/.test(lines[end]) || lines[end].search(/\S/) > dashCol)) end++;
    const body = lines.slice(start, end).map(l => (l.indexOf('-') === dashCol && l.slice(0, dashCol).trim() === '' && /^\s*-\s/.test(l)) ? ' '.repeat(keyCol) + l.slice(keyCol) : l);
    const step = { file, line: i + 1, nodeVersion: undefined, nodeVersionFile: undefined };
    const withAt = body.findIndex(l => l.search(/\S/) === keyCol && /^\s*with:\s*$/.test(l));
    if (withAt >= 0) {
      for (const l of body.slice(withAt + 1)) {
        if (!l.trim() || /^\s*#/.test(l)) continue;
        if (l.search(/\S/) <= keyCol) break;
        const m = /^\s*(node-version|node-version-file):\s*(.*)$/.exec(l);
        if (m) step[m[1] === 'node-version' ? 'nodeVersion' : 'nodeVersionFile'] = scalar(m[2]);
      }
    }
    steps.push(step);
  });
  return steps;
}
const declaredMajor = text => /^v?(\d+)(?:\.\d+){0,2}$/.exec(String(text).trim())?.[1];
function setupNodeProblems(steps, nvmrcText) {
  const major = declaredMajor(nvmrcText ?? '');
  if (major === undefined) return [`.nvmrc is missing or names no Node version: ${JSON.stringify(nvmrcText ?? null)}`];
  if (steps.length === 0) return ['no actions/setup-node step found in .github/workflows (broken scan?)'];
  const problems = [];
  for (const s of steps) {
    const at = `${s.file}:${s.line}`;
    if (s.nodeVersionFile !== undefined) {
      if (s.nodeVersionFile !== '.nvmrc') problems.push(`${at}: node-version-file ${s.nodeVersionFile} is not .nvmrc`);
      if (s.nodeVersion !== undefined) problems.push(`${at}: both node-version and node-version-file`);
    } else if (s.nodeVersion === undefined) problems.push(`${at}: neither node-version nor node-version-file: .nvmrc`);
    else if (declaredMajor(s.nodeVersion.replace(/\.x$/, '')) !== major) problems.push(`${at}: node-version ${s.nodeVersion} is not .nvmrc major ${major}`);
  }
  return problems;
}
function checkNodeVersionSource(root) {
  const dir = path.join(root, '.github/workflows');
  const files = fs.existsSync(dir) ? fs.readdirSync(dir).filter(f => /\.ya?ml$/.test(f)).sort() : [];
  const steps = files.flatMap(f => setupNodeSteps(fs.readFileSync(path.join(dir, f), 'utf8'), `.github/workflows/${f}`));
  const nvmrc = path.join(root, '.nvmrc');
  const nvmrcText = fs.existsSync(nvmrc) ? fs.readFileSync(nvmrc, 'utf8') : undefined;
  return { steps, problems: setupNodeProblems(steps, nvmrcText) };
}
const underTmp1151 = p => ['/tmp', '/private/tmp'].some(t => p === t || p.startsWith(t + '/'));
function nodeSourceFixture(t, nvmrc, workflows) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1151-node-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  assert.ok(!underTmp1151(dir), `fixture dir ${dir} is under /tmp; set TMPDIR to a directory outside /tmp`);
  fs.mkdirSync(path.join(dir, '.github/workflows'), { recursive: true });
  if (nvmrc !== undefined) fs.writeFileSync(path.join(dir, '.nvmrc'), nvmrc);
  for (const [name, text] of Object.entries(workflows)) fs.writeFileSync(path.join(dir, '.github/workflows', name), text);
  return dir;
}
const job1151 = withLines => `jobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n      - name: Set up Node\n        uses: actions/setup-node@49933ea5288caeca8642d1e84afbd3f7d6820020 # v4.4.0\n${withLines}      - run: node --version\n`;

describe('Node version source (#1151)', () => {
  test('1151 WI-1 the repository: .nvmrc holds a major and every setup-node step agrees with it', t => {
    const nvmrc = path.join(repo, '.nvmrc');
    assert.ok(fs.existsSync(nvmrc), 'the repository has a .nvmrc (#1151: one Node version source)');
    assert.match(fs.readFileSync(nvmrc, 'utf8'), /^\d+\n?$/, '.nvmrc holds the major only (#1151 OQ-1)');
    const { steps, problems } = checkNodeVersionSource(repo);
    t.diagnostic(`setup-node steps checked: ${steps.length}`);
    for (const s of steps) t.diagnostic(`${s.file}:${s.line} ${s.nodeVersionFile !== undefined ? `node-version-file=${s.nodeVersionFile}` : `node-version=${s.nodeVersion}`}`);
    assert.deepEqual(problems, []);
    assert.ok(steps.length > 0);
    // AC-2: the scan finds every non-comment workflow line that names setup-node, so a step the scanner misses fails here.
    const named = fs.readdirSync(path.join(repo, '.github/workflows')).filter(f => /\.ya?ml$/.test(f)).sort().flatMap(f =>
      fs.readFileSync(path.join(repo, '.github/workflows', f), 'utf8').split('\n').flatMap((l, i) => /setup-node/.test(l) && !/^\s*#/.test(l) ? [`.github/workflows/${f}:${i + 1}`] : []));
    assert.deepEqual(steps.map(s => `${s.file}:${s.line}`), named);
  });

  test('1151 WI-1 a step whose node-version differs from .nvmrc fails, named by file and line', t => {
    const dir = nodeSourceFixture(t, '22\n', { 'a.yml': job1151('        with:\n          node-version: 24\n'), 'b.yaml': job1151('        with:\n          node-version: 22\n') });
    const { steps, problems } = checkNodeVersionSource(dir);
    assert.equal(steps.length, 2);
    assert.deepEqual(problems, ['.github/workflows/a.yml:7: node-version 24 is not .nvmrc major 22']);
  });

  test('1151 WI-1 a step with neither node-version nor node-version-file fails, with or without a with: block', t => {
    const dir = nodeSourceFixture(t, '22\n', { 'a.yml': job1151('        with:\n          cache: npm\n'), 'b.yml': job1151('') });
    assert.deepEqual(checkNodeVersionSource(dir).problems, [
      '.github/workflows/a.yml:7: neither node-version nor node-version-file: .nvmrc',
      '.github/workflows/b.yml:7: neither node-version nor node-version-file: .nvmrc']);
  });

  test('1151 WI-1 node-version-file must name .nvmrc; node-version-file: .nvmrc is accepted', t => {
    const dir = nodeSourceFixture(t, '22\n', {
      'a.yml': job1151('        with:\n          node-version-file: package.json\n'),
      'b.yml': job1151("        with:\n          node-version-file: '.nvmrc'\n"),
      'c.yml': job1151('        with:\n          node-version: "22" # pinned\n          cache: npm\n') });
    const { steps, problems } = checkNodeVersionSource(dir);
    assert.equal(steps.length, 3);
    assert.deepEqual(problems, ['.github/workflows/a.yml:7: node-version-file package.json is not .nvmrc']);
  });

  test('1151 WI-1 zero setup-node steps fail: a broken scan is not a pass', t => {
    const dir = nodeSourceFixture(t, '22\n', { 'a.yml': 'jobs:\n  a:\n    steps:\n      - run: echo uses-nothing\n' });
    assert.deepEqual(checkNodeVersionSource(dir).problems, ['no actions/setup-node step found in .github/workflows (broken scan?)']);
  });

  test('1151 WI-1 a missing or unreadable .nvmrc fails before any step is compared', t => {
    for (const nvmrc of [undefined, '', 'lts/*\n']) {
      const dir = nodeSourceFixture(t, nvmrc, { 'a.yml': job1151('        with:\n          node-version: 22\n') });
      assert.match(checkNodeVersionSource(dir).problems.join('\n'), /^\.nvmrc is missing or names no Node version/, String(nvmrc));
    }
  });

  test('1151 WI-1 the step is found when uses: is the first key and with: comes before uses:', t => {
    const text = 'jobs:\n  a:\n    steps:\n      - uses: actions/setup-node@v4\n        with:\n          node-version: 20\n' +
      '      - with:\n          node-version: 22\n        uses: actions/setup-node@v4\n      - run: true\n';
    const dir = nodeSourceFixture(t, '22\n', { 'a.yml': text });
    assert.deepEqual(checkNodeVersionSource(dir).problems, ['.github/workflows/a.yml:4: node-version 20 is not .nvmrc major 22']);
  });
});

// #1151 WI-2: owner-gates.sh records the node on PATH and the worktree's .nvmrc major (node-version=, node-declared=)
// and adds node-version-warning= when the majors differ, or when either is unreadable. Warn only: the function returns
// 0 in every case, so neither the node lane's status nor any other summary line changes. The test runs the function's
// own text from owner-gates.sh under zsh with a stub node on PATH.
const ownerGatesText = () => fs.readFileSync(new URL('./owner-gates.sh', import.meta.url), 'utf8');
function runNodeVersionLines(t, { version, nvmrc }) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1151-gates-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  assert.ok(!underTmp1151(dir), `fixture dir ${dir} is under /tmp; set TMPDIR to a directory outside /tmp`);
  const fn = /^node_version_lines\(\) \{\n[\s\S]*?^\}\n/m.exec(ownerGatesText())?.[0];
  assert.ok(fn, 'owner-gates.sh defines node_version_lines() { … }');
  const bin = path.join(dir, 'bin'), wt = path.join(dir, 'wt');
  fs.mkdirSync(bin); fs.mkdirSync(wt);
  // version null: no node on PATH at all.
  if (version !== null) fs.writeFileSync(path.join(bin, 'node'), `#!/bin/sh\n[ "$1" = --version ] && { printf '%s\\n' '${version}'; exit 0; }\nexit 99\n`, { mode: 0o755 });
  if (nvmrc !== undefined) fs.writeFileSync(path.join(wt, '.nvmrc'), nvmrc);
  const r = spawnSync('/bin/zsh', ['-fc', `${fn}node_version_lines "$1"\nprint -r -- "status=$?"`, 'zsh', wt],
    { env: { PATH: `${bin}:/usr/bin:/bin`, HOME: dir }, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stderr, '');
  return r.stdout.split('\n').filter(Boolean);
}

describe('owner-gates Node version lines (#1151)', () => {
  test('1151 WI-2 a node major that differs from .nvmrc adds a warning line; the status stays 0', t => {
    const lines = runNodeVersionLines(t, { version: 'v24.15.0', nvmrc: '22\n' });
    assert.deepEqual(lines.slice(0, 2), ['node-version=v24.15.0', 'node-declared=22']);
    assert.equal(lines.length, 4, lines.join('\n'));
    assert.match(lines[2], /^node-version-warning=\S.*$/);
    assert.match(lines[2], /v24\.15\.0/);
    assert.match(lines[2], /\b22\b/);
    assert.equal(lines[3], 'status=0');
  });

  test('1151 WI-2 a node whose major matches .nvmrc adds no warning; the status stays 0', t => {
    for (const [version, nvmrc] of [['v22.22.3', '22\n'], ['v22.0.0', 'v22.11.0\n'], ['v22.1.0', ' 22 \n']])
      assert.deepEqual(runNodeVersionLines(t, { version, nvmrc }), [`node-version=${version}`, 'node-declared=22', 'status=0'], `${version} ${nvmrc}`);
  });

  test('1151 WI-2 a missing node or a missing or unreadable .nvmrc is recorded as missing with a warning, never a refusal', t => {
    for (const [args, first] of [
      [{ version: null, nvmrc: '22\n' }, ['node-version=missing', 'node-declared=22']],
      [{ version: 'garbage', nvmrc: '22\n' }, ['node-version=missing', 'node-declared=22']],
      [{ version: 'v24.15.0', nvmrc: undefined }, ['node-version=v24.15.0', 'node-declared=missing']],
      [{ version: 'v24.15.0', nvmrc: 'lts/*\n' }, ['node-version=v24.15.0', 'node-declared=missing']]]) {
      const lines = runNodeVersionLines(t, args);
      assert.deepEqual(lines.slice(0, 2), first, JSON.stringify(args));
      assert.match(lines[2] ?? '', /^node-version-warning=\S/, JSON.stringify(args));
      assert.deepEqual(lines.slice(3), ['status=0'], JSON.stringify(args));
    }
  });

  test('1151 WI-2 owner-gates appends the lines once, before the node lane, and the node lane itself is unchanged', () => {
    const text = ownerGatesText();
    const calls = text.split("\n").filter(l => /^\s*node_version_lines\b(?!\(\))/.test(l));
    assert.deepEqual(calls, ['node_version_lines "$PWD" >> "$s" || summary_error']);
    const at = text.indexOf(calls[0]);
    assert.ok(at > text.indexOf('echo "head=$(git rev-parse HEAD)" >| $s'), 'after the summary is created');
    assert.ok(at < text.indexOf('if [[ $role == implementer ]] && (( ! node_selected )); then'), 'before the node lane');
    assert.match(text, /^  node_code=\$\?\n  lane_result node \$node_code$/m);
  });

  test('1151 WI-2 gates-rows.mjs still reads a summary that carries the version lines and the warning', t => {
    const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1151-rows-')));
    t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
    const summary = path.join(dir, 'summary.txt');
    const head = 'a'.repeat(40);
    fs.writeFileSync(summary, [`head=${head}`, 'role=implementer', 'swift=0', 'lcov=0', 'xcodebuild=0',
      'node-version=v24.15.0', 'node-declared=22', 'node-version-warning=node v24.15.0 is major 24; .nvmrc declares 22',
      'node-tooling=1 files', 'node=0', 'ledger=0', 'diffcheck=0', 'design=0', 'DONE', ''].join('\n'));
    const r = spawnSync(process.execPath, [path.join(repo, 'scripts/agents/gates-rows.mjs'), summary], { encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, new RegExp(`^\\| node-tooling \\| PASS \\| ${head} \\| owner-gates node=0 \\|$`, 'm'));
    assert.doesNotMatch(r.stdout, /NOT VERIFIED|malformed|ambiguous/);
  });
});
