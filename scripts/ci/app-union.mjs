#!/usr/bin/env node
// #1140: the App tests aggregator. It judges the App group results against the build's own plan and fails closed:
// a missing, duplicate, unknown or unexecuted test ID, a failed, cancelled or timed-out group, a missing group result,
// an executed count that differs from the enumerated count, a retry the lane did not allow, or incomplete cleanup all
// refuse. On a verified union it writes the combined .build/app-result.json (filter null: the union covers the whole
// enumerated bundle) and .build/app-tests.log that app-evidence.mjs and hosted-preaudit.mjs already read.
//
//   app-union.mjs --plan <plan.json> --plan-sha256 <hex> --groups-dir <dir> --run-key <run>-<attempt>
//                 --group-job <needs.app-group.result> [--out <dir>]
// Single-group (diagnostic dispatch) plans pass the group's own result and log through unchanged and say the run is
// not a formal two-group run.
import { createHash } from 'node:crypto';
import { existsSync, readdirSync, readFileSync, writeFileSync, mkdirSync, statSync, realpathSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { validatePlan, groupFilter, labelOf } from './app-groups.mjs';

export const GROUP_KIND = 'mado-app-group-result';
const sha256 = text => createHash('sha256').update(text).digest('hex');
const clean = text => text.replace(/\x1b\[[0-9;]*m/g, '').replace(/\r/g, '');
export const artifactName = (group, runKey) => `app-group-${group}-${runKey}`;

/** Labels the run log shows as started: Swift Testing `◇ Test <label> started.` and XCTest `Test Case '-[…]' started.` */
export function startedLabels(log) {
  const labels = [];
  for (const line of clean(log).split('\n')) {
    const swift = /^◇ Test (?!run started\.|case passing )(.+) started\.$/.exec(line);
    if (swift) labels.push(swift[1]);
    const xct = /^Test Case '-\[([^\]\s]+) ([A-Za-z_]\w*)\]' started\.$/.exec(line);
    if (xct) labels.push(`${xct[1].slice(xct[1].lastIndexOf('.') + 1)}/${xct[2]}`);
  }
  return labels;
}

/** The last lane count line, or null. */
export function laneCounts(log) {
  const last = [...clean(log).matchAll(/^Tests run: (\d+), Failures: (\d+), Errors: (\d+), Skipped: (\d+)$/gm)].at(-1);
  return last ? { run: Number(last[1]), failed: Number(last[2]), errors: Number(last[3]), skipped: Number(last[4]) } : null;
}

const readJson = file => { try { return JSON.parse(readFileSync(file, 'utf8')); } catch { return undefined; } };
const readText = file => { try { return readFileSync(file, 'utf8'); } catch { return undefined; } };
const subdirs = dir => { try { return readdirSync(dir).filter(name => statSync(path.join(dir, name)).isDirectory()).sort(); } catch { return []; } };

/** Read one downloaded group artifact directory. */
export function readGroupDir(dir) {
  const cleanup = (() => { try { return readdirSync(dir).filter(name => /^app-heavy-cleanup-.+\.json$/.test(name)); } catch { return []; } })();
  const hosted = subdirs(dir).filter(name => name.startsWith('hosted-'));
  return { meta: readJson(path.join(dir, 'group.json')), result: readJson(path.join(dir, 'app-result.json')),
    log: readText(path.join(dir, 'app-tests.log')), cleanup: cleanup.map(name => readJson(path.join(dir, name))),
    hostedProcesses: hosted.map(name => readJson(path.join(dir, name, 'process.json'))) };
}

function judgeGroup(plan, planSha256, runKey, entry, data) {
  const problems = [], name = `group ${entry.group}`;
  const say = text => problems.push(`${name}: ${text}`);
  const quarantined = new Set(plan.quarantined);
  const expectedIDs = [...entry.regular.filter(id => !quarantined.has(id)), ...entry.hosted];
  const expectedLabels = expectedIDs.map(labelOf);
  const { meta, result, log, cleanup, hostedProcesses } = data;
  if (!meta || meta.version !== 1 || meta.kind !== GROUP_KIND) say('group.json missing or invalid');
  else {
    if (meta.group !== entry.group) say(`group.json names group ${meta.group}`);
    if (meta.sha !== plan.sha) say(`ran ${meta.sha}, plan is for ${plan.sha}`);
    if (meta.planSha256 !== planSha256) say('ran a different plan');
    if (meta.runKey !== runKey) say(`result is from run ${meta.runKey}, not ${runKey}`);
    if (meta.restore !== 'verified') say('sealed products were not verified before the run');
    if (meta.runStep !== 'success') say(`run step ${meta.runStep ?? 'missing'}`);
  }
  let attempts = null, status = null;
  if (!result || typeof result !== 'object') say('app-result.json missing');
  else {
    attempts = result.attempts; status = result.status;
    if (result.version !== 1 || result.runId !== `${runKey}-group-${entry.group}` || result.complete !== true)
      say('app-result.json is not this run\'s complete group record');
    if (result.status !== 0) say(`lane status ${result.status}`);
    if (![1, 2].includes(result.attempts)) say(`attempts ${result.attempts}`);
    if (result.retryEnabled !== true || result.defaultQuarantine !== true) say('lane ran without the formal retry or quarantine policy');
    if (result.attempts === 2 && result.retryEnabled !== true) say('retried although retry was disabled');
    if (result.filter !== groupFilter(plan, entry.group)) say('lane filter is not the plan\'s exact membership');
    const want = { ...(entry.regular.length ? { unhosted: 0 } : {}), ...(entry.hosted.length ? { hosted: 0 } : {}) };
    if (JSON.stringify(result.groups ?? null) !== JSON.stringify(want)) say(`lane parts ${JSON.stringify(result.groups ?? null)}, expected ${JSON.stringify(want)}`);
  }
  let counts = null;
  if (typeof log !== 'string') say('app-tests.log missing');
  else {
    counts = laneCounts(log);
    if (!counts) say('no lane count line');
    else {
      if (counts.run !== expectedIDs.length) say(`executed ${counts.run} tests, enumerated ${expectedIDs.length}`);
      if (counts.failed || counts.errors || counts.skipped) say(`counts ${counts.run}/${counts.failed} errors ${counts.errors} skipped ${counts.skipped}`);
    }
    const started = startedLabels(log);
    const startedSet = new Set(started), expectedSet = new Set(expectedLabels);
    const missing = expectedLabels.filter(label => !startedSet.has(label));
    const unknown = [...startedSet].filter(label => !expectedSet.has(label));
    if (missing.length) say(`${missing.length} enumerated tests never started: ${missing.slice(0, 5).join(', ')}`);
    if (unknown.length) say(`${unknown.length} tests outside the group started: ${unknown.slice(0, 5).join(', ')}`);
    if (started.length !== startedSet.size && attempts !== 2) say('a test started twice without a retry');
    const retried = /^app-lane: known flaky .+; retrying once$/m.test(clean(log));
    if (retried !== (attempts === 2)) say('retry evidence in the log does not match the recorded attempts');
  }
  if (cleanup.length !== 1) say(`${cleanup.length} heavy-lock cleanup records`);
  else if (cleanup[0]?.cleanup !== 'complete' || cleanup[0].timedOut !== false || cleanup[0].drainExpired !== false || cleanup[0].commandExit !== 0)
    say(`cleanup ${JSON.stringify(cleanup[0] ?? null)}`);
  if (entry.hosted.length) {
    const names = entry.hosted.map(labelOf);
    if (hostedProcesses.length !== 1) say(`${hostedProcesses.length} hosted runs`);
    else {
      const proc = hostedProcesses[0];
      if (proc?.status !== 0 || proc.hostCleanup !== 'complete') say(`hosted run status ${proc?.status} cleanup ${proc?.hostCleanup}`);
      if (JSON.stringify([...(proc?.selected ?? [])].sort()) !== JSON.stringify([...names].sort())) say('hosted run selected a different set');
    }
  } else if (hostedProcesses.length) say('ran hosted tests outside the hosted group');
  const firstFailures = typeof log === 'string'
    ? [...clean(log).matchAll(/^app-lane: first-attempt failures: (.+)$/gm)].map(match => match[1]) : [];
  return { problems, attempts, status, counts, expected: expectedIDs.length, firstFailures };
}

/** Pure judgment of the downloaded results. `groupDirs` maps artifact directory names to readGroupDir() data. */
export function judgeUnion({ plan, planText, planSha256, runKey, groupJob, groupDirs }) {
  const problems = [];
  if (sha256(planText) !== planSha256) problems.push('plan digest differs from the build job output');
  validatePlan(plan);
  if (groupJob !== 'success') problems.push(`App group jobs: ${groupJob || 'missing'}`);
  const expectedNames = plan.groups.map(entry => artifactName(entry.group, runKey));
  for (const name of Object.keys(groupDirs)) if (!expectedNames.includes(name)) problems.push(`unknown group result ${name}`);
  const groups = plan.groups.map(entry => {
    const name = artifactName(entry.group, runKey);
    if (!Object.hasOwn(groupDirs, name)) {
      problems.push(`group ${entry.group}: result artifact ${name} missing`);
      return { group: entry.group, problems: [], attempts: null, status: null, counts: null, expected: 0, firstFailures: [] };
    }
    return { group: entry.group, ...judgeGroup(plan, planSha256, runKey, entry, groupDirs[name]) };
  });
  for (const group of groups) problems.push(...group.problems);
  const quarantined = new Set(plan.quarantined);
  const enumerated = plan.inventory.filter(id => !quarantined.has(id)).length + plan.hosted.length;
  const executed = groups.reduce((sum, group) => sum + (group.counts?.run ?? 0), 0);
  if (groups.every(group => group.counts) && executed !== enumerated) problems.push(`executed ${executed} tests in all groups, enumerated ${enumerated}`);
  return { ok: problems.length === 0, problems, groups, enumerated, executed };
}

function writeOutputs(out, judged, runKey, groupDirs, plan) {
  const ok = judged.ok;
  const testFailure = judged.groups.some(group => group.status === 1);
  const attempts = Math.max(1, ...judged.groups.map(group => group.attempts === 2 ? 2 : 1));
  const record = { version: 1, runId: runKey, complete: true, attempts, status: ok ? 0 : testFailure ? 1 : 70,
    filter: null, retryEnabled: true, defaultQuarantine: true, mode: 'two-group',
    appGroups: judged.groups.map(group => ({ group: group.group, attempts: group.attempts, status: group.status, executed: group.counts?.run ?? null, enumerated: group.expected })) };
  const lines = [];
  for (const entry of plan.groups) {
    const log = groupDirs[artifactName(entry.group, runKey)]?.log;
    lines.push(`==== App group ${entry.group} log ====`);
    if (typeof log === 'string') lines.push(...clean(log).replace(/\n$/, '').split('\n').map(line => `[group ${entry.group}] ${line}`));
    else lines.push(`[group ${entry.group}] (missing)`);
  }
  const facts = new Set();
  for (const entry of plan.groups) {
    const log = groupDirs[artifactName(entry.group, runKey)]?.log;
    if (typeof log !== 'string') continue;
    for (const line of clean(log).split('\n'))
      if (/^app-lane(?: quarantine | known-flaky |: (?:known flaky |first-attempt failures:))/.test(line)) facts.add(line);
  }
  lines.push('==== App tests union ====', ...facts, ...summaryLines(judged));
  const failed = judged.groups.reduce((sum, group) => sum + (group.counts?.failed ?? 0), 0);
  // A count line only for a verified union or a union that failed on test assertions alone (the lane's own rule).
  if (judged.groups.every(group => group.counts) && (ok || testFailure))
    lines.push(`Tests run: ${judged.executed}, Failures: ${failed}, Errors: 0, Skipped: 0`);
  mkdirSync(out, { recursive: true });
  writeFileSync(path.join(out, 'app-result.json'), JSON.stringify(record) + '\n');
  writeFileSync(path.join(out, 'app-tests.log'), lines.join('\n') + '\n');
  writeFileSync(path.join(out, 'app-union.json'), JSON.stringify({ ok, problems: judged.problems, enumerated: judged.enumerated,
    executed: judged.executed, groups: judged.groups }, null, 1) + '\n');
}

export function summaryLines(judged) {
  const lines = judged.groups.map(group => `app-union: group ${group.group}: ${group.counts ? `${group.counts.run}/${group.expected} executed` : 'no result'}` +
    `, ${group.attempts === 2 ? 'passed after the one automatic retry' : group.attempts === 1 && group.status === 0 ? 'passed on the first attempt' : `status ${group.status ?? 'unknown'}`}` +
    (group.firstFailures.length ? `; first-attempt failures: ${group.firstFailures.join(', ')}` : ''));
  lines.push(...judged.problems.map(problem => `app-union: FAIL ${problem}`));
  lines.push(`app-union: ${judged.ok ? 'PASS' : 'FAIL'} (${judged.executed} executed, ${judged.enumerated} enumerated in the built bundle)`);
  return lines;
}

function option(args, name, required = true) {
  const index = args.indexOf(name);
  if (index < 0 || index + 1 >= args.length) { if (required) throw new Error(`app-union: missing ${name}`); return undefined; }
  return args[index + 1];
}

/**
 * The group job's own record (group.json), written on every outcome. `restore` and `runStep` are the step outcomes;
 * only a successful restore step (digests, manifest and plan checked) counts as `verified`.
 */
export function groupRecord({ group, sha, runKey, planSha256, restore, runStep }) {
  const number = Number(group);
  if (!Number.isSafeInteger(number) || number < 1) throw new Error(`app-union: record needs a group number, got ${group}`);
  return { version: 1, kind: GROUP_KIND, group: number, sha: String(sha ?? ''), runKey: String(runKey ?? ''),
    planSha256: String(planSha256 ?? ''), restore: restore === 'success' ? 'verified' : restore || 'missing', runStep: runStep || 'missing' };
}

export function main(argv = process.argv.slice(2), { stdout = text => process.stdout.write(text) } = {}) {
  if (argv[0] === 'record') {
    const args = argv.slice(1);
    const record = groupRecord({ group: option(args, '--group'), sha: option(args, '--sha'), runKey: option(args, '--run-key'),
      planSha256: option(args, '--plan-sha256', false), restore: option(args, '--restore', false), runStep: option(args, '--run-step', false) });
    const out = option(args, '--out');
    mkdirSync(path.dirname(out), { recursive: true });
    writeFileSync(out, JSON.stringify(record) + '\n');
    stdout(`app-union: recorded group ${record.group}: restore ${record.restore}, run step ${record.runStep}\n`);
    return 0;
  }
  const planFile = option(argv, '--plan'), planSha256 = option(argv, '--plan-sha256'), groupsDir = option(argv, '--groups-dir');
  const runKey = option(argv, '--run-key'), groupJob = option(argv, '--group-job', false) ?? '', out = option(argv, '--out', false) ?? '.build';
  const planText = readText(planFile);
  if (planText === undefined) { stdout(`app-union: FAIL plan ${planFile} missing\n`); return 1; }
  const plan = JSON.parse(planText);
  const groupDirs = Object.fromEntries(subdirs(groupsDir).map(name => [name, readGroupDir(path.join(groupsDir, name))]));
  if (plan.mode === 'single') {
    validatePlan(plan);
    const name = artifactName(1, runKey);
    const data = groupDirs[name];
    const problems = [];
    if (sha256(planText) !== planSha256) problems.push('plan digest differs from the build job output');
    if (Object.keys(groupDirs).some(dir => dir !== name)) problems.push('unknown group result');
    if (!data?.meta || data.meta.kind !== GROUP_KIND || data.meta.sha !== plan.sha || data.meta.runKey !== runKey || data.meta.restore !== 'verified')
      problems.push('group 1 result missing or not from this run');
    mkdirSync(out, { recursive: true });
    if (data?.log !== undefined) writeFileSync(path.join(out, 'app-tests.log'), data.log);
    if (data?.result !== undefined) writeFileSync(path.join(out, 'app-result.json'), JSON.stringify(data.result) + '\n');
    stdout('app-union: single-group diagnostic run; NOT a formal two-group run\n');
    for (const problem of problems) stdout(`app-union: FAIL ${problem}\n`);
    const ok = !problems.length && groupJob === 'success' && data.meta.runStep === 'success';
    stdout(`app-union: ${ok ? 'PASS' : 'FAIL'} (group job ${groupJob || 'missing'}, run step ${data?.meta?.runStep ?? 'missing'})\n`);
    return ok ? 0 : 1;
  }
  const judged = judgeUnion({ plan, planText, planSha256, runKey, groupJob, groupDirs });
  writeOutputs(out, judged, runKey, groupDirs, plan);
  stdout(summaryLines(judged).join('\n') + '\n');
  return judged.ok ? 0 : 1;
}

// Real paths on both sides: run through a symlinked checkout, the CLI must still run rather than exit 0 silently.
const invokedDirectly = () => { try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } };
if (process.argv[1] && invokedDirectly()) {
  try { process.exitCode = main(); } catch (error) { process.stdout.write(`app-union: FAIL ${error.message}\n`); process.exitCode = 1; }
}
