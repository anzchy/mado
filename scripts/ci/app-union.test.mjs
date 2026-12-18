// #1140 WI-3: the App tests union verifier. Group artifacts are built from real CI evidence: the complete-run log of
// 50242022182-1 (its started lines are exactly the f3f411bf inventory plus the hosted tests), split by the real plan,
// and the pilot's cleanup and hosted process records. Each failure case changes one fact of a passing union.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { buildPlan, readSources, loadRule, labelOf, groupFilter } from './app-groups.mjs';
import { hostedTestIDs } from '../tdd/hosted-app-lane.mjs';
import { main, judgeUnion, readGroupDir, startedLabels, laneCounts, artifactName, GROUP_KIND } from './app-union.mjs';
import { reportAppEvidence } from './app-evidence.mjs';

const root = fileURLToPath(new URL('../..', import.meta.url));
const fixtures = new URL('./fixtures/', import.meta.url);
const SHA = 'f3f411bfffe3a48070d887de963766572571eae8';
const RUN_KEY = '50244684689-1';
const fullLog = readFileSync(new URL('app-union/full-run-50242022182-1.log', fixtures), 'utf8');
const realCleanup = readFileSync(new URL('app-union/cleanup-50244684689-1-group-1.json', fixtures), 'utf8');
const realHosted = JSON.parse(readFileSync(new URL('app-union/hosted-process-50244684689-1.json', fixtures), 'utf8'));
const inventory = JSON.parse(readFileSync(new URL('app-groups/inventory-f3f411bf.json', fixtures), 'utf8')).rows.map(row => row.id);
let cachedPlan;
const realPlan = () => (cachedPlan ??=
  buildPlan({ sha: SHA, inventory, hosted: hostedTestIDs, rule: loadRule(), sources: readSources(root) }));
const sha256 = text => createHash('sha256').update(text).digest('hex');
const RETRY = 'app-lane: known flaky t229Fix2RecoveryFollowsRootMovedWhileReadable (#379); retrying once';

/** The lane log one group would print: the real header, the real started lines of its members, the count line. */
function groupLog(plan, entry, { retry = false, count, failures = 0, skipped = 0, drop = [], extra = [] } = {}) {
  const lines = fullLog.trimEnd().split('\n');
  const labels = new Set([...entry.regular, ...entry.hosted].map(labelOf));
  const header = lines.filter(line => /^app-lane (quarantine|known-flaky)/.test(line));
  const started = lines.filter(line => {
    const match = /^◇ Test (.+) started\.$/.exec(line);
    return match && labels.has(match[1]) && !drop.includes(match[1]);
  });
  const hostedLabels = new Set(entry.hosted.map(labelOf));
  const unhosted = started.filter(line => !hostedLabels.has(/^◇ Test (.+) started\.$/.exec(line)[1]));
  const hosted = started.filter(line => hostedLabels.has(/^◇ Test (.+) started\.$/.exec(line)[1]));
  const body = ['◇ Test run started.', ...unhosted, ...extra.map(label => `◇ Test ${label} started.`)];
  if (retry) body.push('', 'app-lane: first-attempt failures: t229Fix2RecoveryFollowsRootMovedWhileReadable()', RETRY,
    '◇ Test run started.', ...unhosted);
  if (hosted.length) body.push('◇ Test run started.', ...hosted, lines.find(line => line.startsWith('hosted-app-lane result=')));
  const run = count ?? entry.regular.length + entry.hosted.length - drop.length + extra.length;
  return [...header, ...body, `app-lane filter=${groupFilter(plan, entry.group)}`,
    `Tests run: ${run}, Failures: ${failures}, Errors: 0, Skipped: ${skipped}`, ''].join('\n');
}

/** A passing two-group download, then `change(ctx)` breaks one fact; returns the CLI verdict and outputs. */
function union(change = () => {}, { mode = 'two-group', groupJob = 'success' } = {}) {
  const plan = mode === 'single'
    ? buildPlan({ sha: SHA, mode, inventory, hosted: hostedTestIDs, rule: loadRule(), sources: readSources(root) })
    : realPlan();
  const dir = mkdtempSync(path.join(tmpdir(), 'app-union-'));
  const planText = JSON.stringify(plan, null, 1) + '\n';
  writeFileSync(path.join(dir, 'plan.json'), planText);
  const groupsDir = path.join(dir, 'groups');
  const ctx = { plan, dir, groupsDir, planSha256: sha256(planText), groupJob, groupDirs: {} };
  for (const entry of plan.groups) {
    const groupDir = path.join(groupsDir, artifactName(entry.group, RUN_KEY));
    mkdirSync(groupDir, { recursive: true });
    ctx.groupDirs[entry.group] = groupDir;
    const single = mode === 'single';
    const write = (name, value) => writeFileSync(path.join(groupDir, name), typeof value === 'string' ? value : JSON.stringify(value) + '\n');
    write('group.json', { version: 1, kind: GROUP_KIND, group: entry.group, sha: SHA, runKey: RUN_KEY, planSha256: ctx.planSha256,
      restore: 'verified', runStep: 'success' });
    write('app-result.json', { version: 1, runId: single ? RUN_KEY : `${RUN_KEY}-group-${entry.group}`, complete: true, attempts: 1,
      status: 0, filter: single ? null : groupFilter(plan, entry.group), retryEnabled: true, defaultQuarantine: true,
      groups: { ...(entry.regular.length ? { unhosted: 0 } : {}), ...(entry.hosted.length ? { hosted: 0 } : {}) } });
    write('app-tests.log', single ? fullLog : groupLog(plan, entry));
    write(`app-heavy-cleanup-${RUN_KEY}-group-${entry.group}.json`, realCleanup);
    if (entry.hosted.length) {
      mkdirSync(path.join(groupDir, 'hosted-zJb85Q'));
      write('hosted-zJb85Q/process.json', realHosted);
    }
  }
  const edit = (group, name, update) => {
    const file = path.join(ctx.groupDirs[group], name);
    writeFileSync(file, JSON.stringify(update(JSON.parse(readFileSync(file, 'utf8')))) + '\n');
  };
  const log = (group, options) => writeFileSync(path.join(ctx.groupDirs[group], 'app-tests.log'),
    groupLog(plan, plan.groups[group - 1], options));
  change({ ...ctx, edit, log, set: (key, value) => { ctx[key] = value; } });
  const out = path.join(dir, 'out');
  let stdout = '';
  const status = main(['--plan', path.join(dir, 'plan.json'), '--plan-sha256', ctx.planSha256, '--groups-dir', groupsDir,
    '--run-key', RUN_KEY, '--group-job', ctx.groupJob, '--out', out], { stdout: text => { stdout += text; } });
  const read = name => existsSync(path.join(out, name)) ? readFileSync(path.join(out, name), 'utf8') : undefined;
  return { status, stdout, out, log: read('app-tests.log'), result: read('app-result.json') && JSON.parse(read('app-result.json')),
    union: read('app-union.json') && JSON.parse(read('app-union.json')) };
}

const refuses = (verdict, pattern) => {
  assert.equal(verdict.status, 1, verdict.stdout);
  assert.match(verdict.stdout, pattern);
  assert.match(verdict.stdout, /^app-union: FAIL \(\d+ executed, 1191 enumerated in the built bundle\)$/m);
  assert.equal(verdict.union.ok, false);
  assert.notEqual(verdict.result.status, 0);
};

test('the real split of a complete run passes and leaves the evidence today\'s readers expect', () => {
  const verdict = union();
  assert.equal(verdict.status, 0, verdict.stdout);
  assert.match(verdict.stdout, /^app-union: group 1: 541\/541 executed, passed on the first attempt$/m);
  assert.match(verdict.stdout, /^app-union: group 2: 650\/650 executed, passed on the first attempt$/m);
  assert.match(verdict.stdout, /^app-union: PASS \(1191 executed, 1191 enumerated in the built bundle\)$/m);
  assert.deepEqual(verdict.union.problems, []);
  assert.equal(verdict.union.enumerated, 1191);
  // The combined record is a complete, unfiltered, formal record under today's run ID.
  assert.deepEqual({ ...verdict.result, appGroups: undefined }, { version: 1, runId: RUN_KEY, complete: true, attempts: 1, status: 0,
    filter: null, retryEnabled: true, defaultQuarantine: true, mode: 'two-group', appGroups: undefined });
  assert.deepEqual(verdict.result.appGroups.map(group => [group.group, group.executed, group.enumerated]), [[1, 541, 541], [2, 650, 650]]);
  // The combined log ends with exactly one unprefixed count line, the union's.
  const counts = verdict.log.match(/^Tests run: .*$/gm);
  assert.deepEqual(counts, ['Tests run: 1191, Failures: 0, Errors: 0, Skipped: 0']);
  assert.match(verdict.log, /^\[group 2\] ◇ Test zoomItemsDisabledInGrid\(\) started\.$/m);
  assert.match(verdict.log, /^app-lane known-flaky test=t229Fix2RecoveryFollowsRootMovedWhileReadable issue=#379$/m);
  const evidence = reportAppEvidence({ APP_RESULT_PATH: path.join(verdict.out, 'app-result.json'), APP_RESULT_ID: RUN_KEY,
    EVENT_NAME: 'pull_request', APP_TEST_STEP: 'success' });
  assert.deepEqual(evidence, { known: true, retried: 'false', formal: true, diagnostic: false, status: 'passed directly' });
});

test('a group that passed on the lane\'s one allowed retry passes and reports the retry', () => {
  const verdict = union(({ edit, log }) => {
    log(2, { retry: true });
    edit(2, 'app-result.json', record => ({ ...record, attempts: 2 }));
  });
  assert.equal(verdict.status, 0, verdict.stdout);
  assert.match(verdict.stdout, /group 2: 650\/650 executed, passed after the one automatic retry; first-attempt failures: t229Fix2/);
  assert.equal(verdict.result.attempts, 2);
  assert.match(verdict.log, /^app-lane: known flaky t229Fix2RecoveryFollowsRootMovedWhileReadable \(#379\); retrying once$/m);
  const evidence = reportAppEvidence({ APP_RESULT_PATH: path.join(verdict.out, 'app-result.json'), APP_RESULT_ID: RUN_KEY,
    EVENT_NAME: 'push', APP_TEST_STEP: 'success' });
  assert.equal(evidence.retried, 'true');
  assert.equal(evidence.formal, true);
});

test('a retry the lane forbids, or retry evidence that disagrees with the record, fails', () => {
  refuses(union(({ edit, log }) => { log(2, { retry: true }); edit(2, 'app-result.json', r => ({ ...r, attempts: 2, retryEnabled: false })); }),
    /group 2: lane ran without the formal retry or quarantine policy/);
  refuses(union(({ edit }) => edit(2, 'app-result.json', r => ({ ...r, attempts: 2 }))), /group 2: retry evidence in the log does not match/);
  refuses(union(({ log }) => log(1, { retry: true })), /group 1: (a test started twice without a retry|retry evidence)/);
  refuses(union(({ edit }) => edit(1, 'app-result.json', r => ({ ...r, attempts: 3 }))), /group 1: attempts 3/);
  refuses(union(({ edit }) => edit(1, 'app-result.json', r => ({ ...r, defaultQuarantine: false }))), /group 1: lane ran without the formal/);
});

test('a missing, duplicated or unknown test ID fails', () => {
  refuses(union(({ log }) => log(2, { drop: ['zoomItemsDisabledInGrid()'] })),
    /group 2: 1 enumerated tests never started: zoomItemsDisabledInGrid\(\)/);
  const fromGroupOne = labelOf(realPlan().groups[0].regular[0]);
  refuses(union(({ log }) => log(2, { extra: [fromGroupOne] })), /group 2: 1 tests outside the group started/);
  refuses(union(({ log }) => log(2, { extra: ['zoomItemsDisabledInGrid()'] })), /group 2: a test started twice without a retry/);
  refuses(union(({ log }) => log(2, { extra: ['notInTheBundle()'] })), /group 2: 1 tests outside the group started: notInTheBundle\(\)/);
});

test('an executed count that differs from the enumerated count fails, per group and for the union', () => {
  const verdict = union(({ log }) => log(2, { count: 649 }));
  refuses(verdict, /group 2: executed 649 tests, enumerated 650/);
  assert.match(verdict.stdout, /executed 1190 tests in all groups, enumerated 1191/);
  refuses(union(({ log }) => log(1, { skipped: 1 })), /group 1: counts 541\/0 errors 0 skipped 1/);
  refuses(union(({ groupDirs }) => writeFileSync(path.join(groupDirs[2], 'app-tests.log'), 'no counts\n')), /group 2: no lane count line/);
  refuses(union(({ groupDirs }) => rmSync(path.join(groupDirs[2], 'app-tests.log'))), /group 2: app-tests.log missing/);
});

test('a failed, cancelled or timed-out group fails, and test failures keep the lane\'s status 1', () => {
  refuses(union(({ set }) => set('groupJob', 'failure')), /App group jobs: failure/);
  refuses(union(({ set }) => set('groupJob', 'cancelled')), /App group jobs: cancelled/);
  refuses(union(({ set }) => set('groupJob', '')), /App group jobs: missing/);
  refuses(union(({ edit }) => edit(2, 'group.json', meta => ({ ...meta, runStep: 'cancelled' }))), /group 2: run step cancelled/);
  const failed = union(({ edit, log, set }) => {
    set('groupJob', 'failure');
    log(2, { failures: 1 });
    edit(2, 'group.json', meta => ({ ...meta, runStep: 'failure' }));
    edit(2, 'app-result.json', record => ({ ...record, status: 1 }));
  });
  refuses(failed, /group 2: lane status 1/);
  assert.equal(failed.result.status, 1);
  assert.deepEqual(failed.log.match(/^Tests run: .*$/gm), ['Tests run: 1191, Failures: 1, Errors: 0, Skipped: 0']);
  const broken = union(({ edit }) => edit(1, 'app-result.json', record => ({ ...record, status: 70 })));
  refuses(broken, /group 1: lane status 70/);
  assert.equal(broken.result.status, 70);
  assert.equal(broken.log.match(/^Tests run: .*$/gm), null, 'no count line for an environment failure');
  refuses(union(({ groupDirs }) => rmSync(path.join(groupDirs[1], 'app-result.json'))), /group 1: app-result.json missing/);
});

test('a missing, foreign or unknown group result fails', () => {
  refuses(union(({ groupDirs }) => rmSync(groupDirs[2], { recursive: true })),
    /group 2: result artifact app-group-2-50244684689-1 missing/);
  refuses(union(({ groupsDir }) => mkdirSync(path.join(groupsDir, 'app-group-3-50244684689-1'))), /unknown group result app-group-3-50244684689-1/);
  refuses(union(({ edit }) => edit(2, 'group.json', meta => ({ ...meta, runKey: '50244684689-2' }))), /group 2: result is from run 50244684689-2/);
  refuses(union(({ edit }) => edit(2, 'group.json', meta => ({ ...meta, group: 1 }))), /group 2: group.json names group 1/);
  refuses(union(({ groupDirs }) => rmSync(path.join(groupDirs[1], 'group.json'))), /group 1: group.json missing or invalid/);
  refuses(union(({ edit }) => edit(1, 'app-result.json', r => ({ ...r, runId: `${RUN_KEY}-group-2` }))), /group 1: app-result.json is not this run's/);
});

test('a group that ran other products, another plan or another membership fails', () => {
  refuses(union(({ edit }) => edit(1, 'group.json', meta => ({ ...meta, restore: 'skipped' }))), /group 1: sealed products were not verified/);
  refuses(union(({ edit }) => edit(1, 'group.json', meta => ({ ...meta, sha: '0'.repeat(40) }))), /group 1: ran 0{40}, plan is for f3f411bf/);
  refuses(union(({ edit }) => edit(1, 'group.json', meta => ({ ...meta, planSha256: '0'.repeat(64) }))), /group 1: ran a different plan/);
  refuses(union(({ set }) => set('planSha256', '0'.repeat(64))), /plan digest differs from the build job output/);
  refuses(union(({ edit }) => edit(2, 'app-result.json', r => ({ ...r, filter: '^MadoAppTests\\.' }))), /group 2: lane filter is not the plan's exact membership/);
  refuses(union(({ edit }) => edit(2, 'app-result.json', r => ({ ...r, groups: { unhosted: 0, hosted: 0 } }))), /group 2: lane parts/);
});

test('incomplete cleanup or a wrong hosted run fails', () => {
  refuses(union(({ edit }) => edit(1, `app-heavy-cleanup-${RUN_KEY}-group-1.json`, c => ({ ...c, timedOut: true }))), /group 1: cleanup /);
  refuses(union(({ edit }) => edit(2, `app-heavy-cleanup-${RUN_KEY}-group-2.json`, c => ({ ...c, cleanup: 'incomplete' }))), /group 2: cleanup /);
  refuses(union(({ groupDirs }) => rmSync(path.join(groupDirs[2], `app-heavy-cleanup-${RUN_KEY}-group-2.json`))), /group 2: 0 heavy-lock cleanup records/);
  refuses(union(({ groupDirs }) => writeFileSync(path.join(groupDirs[2], 'app-heavy-cleanup-other.json'), realCleanup)), /group 2: 2 heavy-lock cleanup records/);
  refuses(union(({ groupDirs }) => rmSync(path.join(groupDirs[1], 'hosted-zJb85Q'), { recursive: true })), /group 1: 0 hosted runs/);
  refuses(union(({ edit }) => edit(1, 'hosted-zJb85Q/process.json', p => ({ ...p, selected: p.selected.slice(1) }))), /group 1: hosted run selected a different set/);
  refuses(union(({ edit }) => edit(1, 'hosted-zJb85Q/process.json', p => ({ ...p, hostCleanup: 'incomplete' }))), /group 1: hosted run status 0 cleanup incomplete/);
  refuses(union(({ groupDirs }) => {
    mkdirSync(path.join(groupDirs[2], 'hosted-x'));
    writeFileSync(path.join(groupDirs[2], 'hosted-x/process.json'), JSON.stringify(realHosted));
  }), /group 2: ran hosted tests outside the hosted group/);
});

test('a tampered plan is refused before any group is judged', () => {
  const plan = structuredClone(realPlan());
  plan.groups[1].regular.pop();
  const planText = JSON.stringify(plan);
  assert.throws(() => judgeUnion({ plan, planText, planSha256: sha256(planText), runKey: RUN_KEY, groupJob: 'success', groupDirs: {} }),
    /partition the inventory/);
  const dir = mkdtempSync(path.join(tmpdir(), 'app-union-cli-'));
  writeFileSync(path.join(dir, 'plan.json'), planText);
  const cli = spawnSync(process.execPath, [fileURLToPath(new URL('./app-union.mjs', import.meta.url)), '--plan', path.join(dir, 'plan.json'),
    '--plan-sha256', sha256(planText), '--groups-dir', path.join(dir, 'none'), '--run-key', RUN_KEY, '--group-job', 'success',
    '--out', path.join(dir, 'out')], { encoding: 'utf8' });
  assert.equal(cli.status, 1);
  assert.match(cli.stdout, /^app-union: FAIL .*partition the inventory/m);
  const missing = spawnSync(process.execPath, [fileURLToPath(new URL('./app-union.mjs', import.meta.url)), '--plan', path.join(dir, 'nope.json'),
    '--plan-sha256', 'x', '--groups-dir', dir, '--run-key', RUN_KEY], { encoding: 'utf8' });
  assert.equal(missing.status, 1);
  assert.match(missing.stdout, /app-union: FAIL plan .* missing/);
});

test('a single-group diagnostic plan passes the lane\'s own result through and says it is not formal', () => {
  const verdict = union(() => {}, { mode: 'single' });
  assert.equal(verdict.status, 0, verdict.stdout);
  assert.match(verdict.stdout, /^app-union: single-group diagnostic run; NOT a formal two-group run$/m);
  assert.equal(verdict.log, fullLog);
  assert.equal(verdict.result.runId, RUN_KEY);
  assert.equal(verdict.result.filter, null);
  const failed = union(({ set }) => set('groupJob', 'failure'), { mode: 'single' });
  assert.equal(failed.status, 1);
  assert.match(failed.stdout, /^app-union: FAIL \(group job failure, run step success\)$/m);
  const foreign = union(({ edit }) => edit(1, 'group.json', meta => ({ ...meta, runKey: 'old-1' })), { mode: 'single' });
  assert.equal(foreign.status, 1);
  assert.match(foreign.stdout, /group 1 result missing or not from this run/);
  const gone = union(({ groupDirs }) => rmSync(groupDirs[1], { recursive: true }), { mode: 'single' });
  assert.equal(gone.status, 1);
});

test('log readers: started labels for Swift Testing and XCTest, and the last count line', () => {
  assert.deepEqual(startedLabels([
    '◇ Test run started.',
    '\x1b[1m◇ Test zoomItemsDisabledInGrid() started.\x1b[0m',
    '◇ Test runsOnlyWithExplicitLaunchArgument() started.',
    "Test Case '-[MadoAppTests.Legacy testOld]' started.",
    "Test Case '-[MadoAppTests.Legacy testOld]' passed (0.001 seconds).",
    '✔ Test zoomItemsDisabledInGrid() passed after 0.001 seconds.',
  ].join('\r\n')), ['zoomItemsDisabledInGrid()', 'runsOnlyWithExplicitLaunchArgument()', 'Legacy/testOld']);
  assert.equal(labelOf('MadoAppTests.Legacy/testOld'), 'Legacy/testOld');
  assert.equal(startedLabels(fullLog).length, 1191);
  assert.deepEqual(laneCounts('Tests run: 5, Failures: 0, Errors: 0, Skipped: 0\nTests run: 7, Failures: 1, Errors: 0, Skipped: 2\n'),
    { run: 7, failed: 1, errors: 0, skipped: 2 });
  assert.equal(laneCounts('[group 1] Tests run: 5, Failures: 0, Errors: 0, Skipped: 0\n'), null);
  assert.equal(artifactName(2, RUN_KEY), 'app-group-2-50244684689-1');
  const dir = mkdtempSync(path.join(tmpdir(), 'app-union-read-'));
  assert.deepEqual(readGroupDir(dir), { meta: undefined, result: undefined, log: undefined, cleanup: [], hostedProcesses: [] });
});

// #1140 fix1: hosted run 50346652523-1. The lane's own lines split one started line of App group 2's log. The verifier
// must keep reading that as a missing start (fail closed) and never stitch split lines together by guessing.
test('a started line split by the lane\'s own lines (real run 50346652523-1) is still a missing start', () => {
  const fragment = readFileSync(new URL('app-union/interleaved-50346652523-1-group-2.log', fixtures), 'utf8');
  const lines = fragment.split('\n');
  const cut = lines.findIndex(line => line.startsWith('◇ Test captureHelperWindowsDefaultO') && !line.endsWith('started.'));
  assert.ok(cut > 0, 'the fragment holds the split started line');
  const injection = lines.slice(cut, lines.findIndex(line => line === 'thersUnchanged() started.') + 1).join('\n');
  const verdict = union(({ plan, groupDirs }) => {
    const group = plan.groups.find(entry => entry.regular.some(id => labelOf(id) === 'captureHelperWindowsDefaultOthersUnchanged()'));
    const file = path.join(groupDirs[group.group], 'app-tests.log');
    const log = readFileSync(file, 'utf8');
    const whole = '◇ Test captureHelperWindowsDefaultOthersUnchanged() started.';
    assert.equal(log.split(whole).length, 2);
    writeFileSync(file, log.replace(whole, injection));
  });
  refuses(verdict, /^app-union: FAIL group \d: 1 enumerated tests never started: captureHelperWindowsDefaultOthersUnchanged\(\)$/m);
});
