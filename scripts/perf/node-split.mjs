import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { nodeLaneFiles, readExceptions, NODE_LANE_EXCEPTIONS } from '../../.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs';

// Stage-2 R2's 39 successful Linux paths. This list is deliberately explicit:
// a newly discovered test remains on Mac until separately reviewed and added.
export const VERIFIED_LINUX_FILES = Object.freeze([
  'scripts/ledger/build.test.mjs',
  'scripts/ledger/garden-gate.test.mjs',
  'scripts/perf/issue637-parse.test.mjs',
  'scripts/perf/p308-parse.test.mjs',
  'scripts/perf/p308.test.mjs',
  'scripts/hooks/git-add-guard.test.mjs',
  'scripts/hooks/heavy-lock-guard.test.mjs',
  'scripts/hooks/ledger-pair-guard.test.mjs',
  'scripts/hooks/sync-main-after-merge.test.mjs',
  'scripts/hooks/ui-design-pointer.test.mjs',
  'scripts/device/tests/device.test.cjs',
  'scripts/device/tests/platform_split.test.cjs',
  'scripts/agents/ci-linux-preflight.test.mjs',
  'scripts/agents/gates-rows.test.mjs',
  'scripts/agents/lifecycle-checklist-refs.test.mjs',
  'scripts/agents/local-pr-lint.test.mjs',
  'scripts/agents/pr-kind-lint.test.mjs',
  'scripts/agents/pre-push.test.mjs',
  'scripts/agents/setup-secrets-wizard.test.mjs',
  'scripts/agents/shared-locks.test.mjs',
  'scripts/agents/signing-environment.test.mjs',
  'scripts/agents/task-worktree-lint.test.mjs',
  'scripts/agents/ui-parity-pr-body-lint.test.mjs',
  'scripts/tdd/app-lane.test.mjs',
  'scripts/tdd/app-red-lane.test.mjs',
  'scripts/tdd/archive-receipts.test.mjs',
  'scripts/tdd/escalation.test.mjs',
  'scripts/tdd/fixture-env.test.mjs',
  'scripts/tdd/fixture-pid.test.mjs',
  'scripts/tdd/heavy-lock-compat.test.mjs',
  'scripts/tdd/heavy-lock-exit-query.test.mjs',
  'scripts/tdd/heavy-lock.test.mjs',
  'scripts/tdd/host-unknown-fix1.test.mjs',
  'scripts/tdd/hosted-owner-certainty.test.mjs',
  'scripts/tdd/red-receipt-trailer.test.mjs',
  'scripts/tdd/trash-lane.test.mjs',
  'scripts/tdd/unit-lane.test.mjs',
  'scripts/tdd/unit-startup.test.mjs',
  '.agents/skills/mado-delegator/scripts/agy-audit-dispatch.test.mjs',
]);

const SHA = /^[a-f0-9]{40}$/;
const SAFE_FILE = /^(?:[A-Za-z0-9._-]+\/)*[A-Za-z0-9._-]+$/;
const LOCAL_LOCK_ENV = ['MADO_HEAVY_LOCK_HELD', 'MADO_HEAVY_CONTROL_FD', 'MADO_HEAVY_FLOCK_EXPECTED', 'MDPRO_HEAVY_LOCK_HELD'];

function requireHead(head) {
  if (typeof head !== 'string' || !SHA.test(head)) throw new Error('head must be a full 40-character SHA');
}
function checkedPaths(paths, label) {
  if (!Array.isArray(paths)) throw new Error(`${label} must be an array`);
  const seen = new Set();
  for (const file of paths) {
    if (typeof file !== 'string' || !SAFE_FILE.test(file) || file.split('/').some(part => part === '.' || part === '..'))
      throw new Error(`unsafe ${label} path: ${String(file)}`);
    if (seen.has(file)) throw new Error(`duplicate ${label} path: ${file}`);
    seen.add(file);
  }
  return seen;
}
function linuxGroup(file) {
  if (file.startsWith('scripts/tdd/')) return 'tdd';
  if ((file.startsWith('scripts/agents/') || file.startsWith('scripts/device/')) &&
      !file.endsWith('ui-parity-pr-body-lint.test.mjs')) return 'agents-device';
  return 'other';
}
function preflightCommand(head, files) {
  return ['.agents/skills/ci-linux-preflight/scripts/preflight.sh', 'repro', head, '--cmd',
    `node --test ${files.join(' ')}`, '--expect', 'pass', '--step-timeout', '900', '--deadline', '1150'];
}

export function buildPlan({ head, files, excepted, linuxAllowlist = VERIFIED_LINUX_FILES }) {
  requireHead(head);
  const selected = checkedPaths(files, 'Node lane');
  const excluded = checkedPaths(excepted, 'exception');
  const reviewed = checkedPaths(linuxAllowlist, 'Linux allowlist');
  if (!selected.size) throw new Error('Node lane selected no files');
  for (const file of excluded) if (selected.has(file)) throw new Error(`exception also selected: ${file}`);
  for (const file of reviewed) if (!selected.has(file)) throw new Error(`Linux allowlist file missing from Node lane: ${file}`);
  const mac = files.filter(file => !reviewed.has(file));
  const linux = files.filter(file => reviewed.has(file));
  const linuxBatches = ['agents-device', 'other', 'tdd'].map(id => {
    const batchFiles = linux.filter(file => linuxGroup(file) === id);
    return { id, files: batchFiles, command: preflightCommand(head, batchFiles) };
  }).filter(batch => batch.files.length);
  return {
    schemaVersion: 1, kind: 'supplementary-node-split', head, files: [...files], exceptions: [...excepted], mac, linux,
    linuxBatches,
    commands: { mac: ['scripts/heavy-lock.sh', 'env', ...LOCAL_LOCK_ENV.flatMap(name => ['-u', name]),
      'node', '--test', '--test-concurrency=1', '--test-reporter=spec', ...mac] },
  };
}

const FOOTER_KEYS = ['tests', 'suites', 'pass', 'fail', 'cancelled', 'skipped', 'todo', 'duration_ms'];
function footer(text, mark) {
  if (typeof text !== 'string') throw new Error('test log must be text');
  const lines = text.split(/\r?\n/);
  const totals = {};
  for (const key of FOOTER_KEYS) {
    const matches = lines.filter(line => line.startsWith(`${mark} ${key} `));
    if (matches.length !== 1) throw new Error(`incomplete or duplicate ${mark} ${key} footer`);
    const value = matches[0].slice(`${mark} ${key} `.length);
    if (!/^(?:0|[1-9]\d*)(?:\.\d+)?$/.test(value) || (key !== 'duration_ms' && value.includes('.')))
      throw new Error(`invalid ${mark} ${key} footer`);
    totals[key] = Number(value);
  }
  if (lines.filter(Boolean).at(-1) !== `${mark} duration_ms ${totals.duration_ms}`)
    throw new Error('test log is truncated or has content after the footer');
  if (!(totals.tests > 0 && totals.duration_ms > 0 && totals.tests === totals.pass + totals.skipped &&
      totals.fail === 0 && totals.cancelled === 0 && totals.todo === 0))
    throw new Error('test footer reports failed, skipped inconsistently, or zero tests');
  return totals;
}
function caseKey(nested, name, skip) { return JSON.stringify([nested, name, skip]); }
function addCase(cases, key) { cases.set(key, (cases.get(key) ?? 0) + 1); }
function parseSpec(text) {
  const totals = footer(text, 'ℹ');
  const cases = new Map();
  let entries = 0, skips = 0;
  for (const line of text.split(/\r?\n/)) {
    const match = /^( *)([✔✖﹣✓]) (.*) \([\d.]+ms\)(?: # (.*))?$/.exec(line);
    if (!match) continue;
    if (match[2] === '✖') throw new Error(`spec failure: ${match[3]}`);
    const skip = match[2] === '﹣' ? (match[4]?.trim() || 'SKIP') : '';
    if (skip) skips++;
    addCase(cases, caseKey(Boolean(match[1]), match[3], skip));
    entries++;
  }
  if (entries !== totals.tests + totals.suites || skips !== totals.skipped)
    throw new Error('spec count or skip mismatch');
  return { totals, cases };
}
function parseTap(text) {
  const totals = footer(text, '#');
  const lines = text.split(/\r?\n/);
  if (lines.filter(line => line === 'TAP version 13').length !== 1) throw new Error('TAP header missing or duplicate');
  const plans = lines.filter(line => /^1\.\.\d+$/.test(line));
  if (plans.length !== 1) throw new Error('TAP final plan missing or duplicate');
  const cases = new Map();
  let entries = 0, topLevel = 0, skips = 0;
  for (const line of lines) {
    const match = /^( *)(ok|not ok) \d+ - (.*)$/.exec(line);
    if (!match) continue;
    if (match[2] !== 'ok') throw new Error(`TAP failure: ${match[3]}`);
    const marker = match[3].indexOf(' # SKIP');
    const name = (marker < 0 ? match[3] : match[3].slice(0, marker)).replace(/\\([\\#])/g, '$1');
    const skip = marker < 0 ? '' : (match[3].slice(marker + ' # SKIP'.length).trim() || 'SKIP');
    if (!match[1]) topLevel++;
    if (skip) skips++;
    addCase(cases, caseKey(Boolean(match[1]), name, skip));
    entries++;
  }
  if (Number(plans[0].slice(3)) !== topLevel || entries !== totals.tests + totals.suites || skips !== totals.skipped)
    throw new Error('TAP plan, count or skip mismatch');
  return { totals, cases };
}
function requireLine(lines, line, label) {
  if (lines.filter(item => item === line).length !== 1) throw new Error(`${label} missing or duplicate: ${line}`);
}
function requireUniqueField(lines, expected, label) {
  const resultField = /^result:[a-f0-9]{40}:(exit|outcome)=/.exec(expected);
  const key = resultField ? new RegExp(`^result:[a-f0-9]{40}:${resultField[1]}=`) : expected.slice(0, expected.indexOf('=') + 1);
  const matches = lines.filter(line => resultField ? key.test(line) : line.startsWith(key));
  if (matches.length !== 1 || matches[0] !== expected)
    throw new Error(`${label} conflicting or missing field: ${expected}`);
}
function completedSummary(text, head, label, required) {
  if (typeof text !== 'string' || !text.endsWith('DONE\n')) throw new Error(`${label} missing final DONE`);
  const lines = text.split(/\r?\n/);
  requireUniqueField(lines, `head=${head}`, `${label} head/SHA`);
  requireLine(lines, 'DONE', label);
  for (const line of required) requireUniqueField(lines, line, label);
}
function fields(text, label) {
  if (typeof text !== 'string') throw new Error(`${label} must be text`);
  const result = {};
  for (const line of text.split(/\r?\n/)) {
    if (!line.includes('=')) continue;
    const i = line.indexOf('='), key = line.slice(0, i);
    if (Object.hasOwn(result, key)) throw new Error(`${label} duplicate field ${key}`);
    result[key] = line.slice(i + 1);
  }
  return result;
}
function exactArray(actual, expected, label) {
  if (!Array.isArray(actual) || actual.length !== expected.length || actual.some((item, i) => item !== expected[i]))
    throw new Error(`${label} differs from plan`);
}
function compareCases(expected, actual) {
  const missing = [], unexpected = [];
  for (const [key, count] of expected) if (count !== (actual.get(key) ?? 0)) {
    if (count > (actual.get(key) ?? 0)) missing.push([JSON.parse(key), count - (actual.get(key) ?? 0)]);
  }
  for (const [key, count] of actual) if (count > (expected.get(key) ?? 0)) unexpected.push([JSON.parse(key), count - (expected.get(key) ?? 0)]);
  if (missing.length || unexpected.length)
    throw new Error(`test multiset mismatch: missing ${JSON.stringify(missing.slice(0, 6))}; unexpected ${JSON.stringify(unexpected.slice(0, 6))}`);
}
function validatePlan(plan) {
  if (!plan || plan.schemaVersion !== 1) throw new Error('unsupported plan schema');
  requireHead(plan.head);
  const selected = checkedPaths(plan.files, 'plan files');
  const mac = checkedPaths(plan.mac, 'Mac');
  const linux = checkedPaths(plan.linux, 'Linux');
  const excepted = checkedPaths(plan.exceptions, 'exception');
  if (selected.size !== mac.size + linux.size || [...selected].some(file => !mac.has(file) && !linux.has(file)) ||
      [...mac].some(file => linux.has(file)) || [...excepted].some(file => selected.has(file)))
    throw new Error('plan has missing, duplicate or overlapping files');
  if (!Array.isArray(plan.linuxBatches) || !plan.linuxBatches.length) throw new Error('plan has no Linux batches');
  const batched = [];
  for (const batch of plan.linuxBatches) {
    if (!batch || !['agents-device', 'other', 'tdd'].includes(batch.id)) throw new Error('unknown Linux batch');
    checkedPaths(batch.files, 'Linux batch');
    if (!batch.files.length) throw new Error('empty Linux batch');
    exactArray(batch.command, preflightCommand(plan.head, batch.files), `Linux batch ${batch.id} command`);
    batched.push(...batch.files);
  }
  if (new Set(plan.linuxBatches.map(batch => batch.id)).size !== plan.linuxBatches.length)
    throw new Error('duplicate Linux batch');
  if (batched.length !== linux.size || new Set(batched).size !== linux.size || batched.some(file => !linux.has(file)))
    throw new Error('Linux batches have duplicate or missing files');
}

export function compareEvidence({ plan, referenceSpec, referenceSummary, macSpec, macStart, macFinish, linuxRuns }) {
  validatePlan(plan);
  completedSummary(referenceSummary, plan.head, 'reference summary', ['node=0']);
  const reference = parseSpec(referenceSpec);
  const mac = parseSpec(macSpec);
  const start = fields(macStart, 'Mac start'), finish = fields(macFinish, 'Mac finish');
  if (start.head !== plan.head) throw new Error('Mac start head/SHA mismatch');
  if (start.tracked_clean !== 'yes' || start.node_suites_exact_match !== 'yes' || start.partition_disjoint_cover !== 'yes')
    throw new Error('Mac start preflight is incomplete');
  if (Number(start.path_count) !== plan.mac.length) throw new Error('Mac start path count differs from plan');
  const macStartSeconds = Number(start.start_epoch), macEndSeconds = Number(finish.end_epoch);
  if (!Number.isInteger(macStartSeconds) || !Number.isInteger(macEndSeconds) || macEndSeconds <= macStartSeconds ||
      Number(finish.wall_seconds) !== macEndSeconds - macStartSeconds || finish.exit_code !== '0')
    throw new Error('Mac finish has invalid time or nonzero exit');
  if (!Array.isArray(linuxRuns) || linuxRuns.length !== plan.linuxBatches.length)
    throw new Error('Linux batch evidence count differs from plan');
  const all = new Map(mac.cases);
  const linuxTotals = { tests: 0, suites: 0, pass: 0, skipped: 0, duration_ms: 0 };
  let firstLinuxStart, lastLinuxEnd, previousEnd = -Infinity;
  for (let i = 0; i < linuxRuns.length; i++) {
    const { record, summary, tap } = linuxRuns[i] ?? {};
    const batch = plan.linuxBatches[i];
    if (!record || record.exit !== 0 || !Number.isFinite(record.start) || !Number.isFinite(record.end) ||
        record.end <= record.start || record.start < previousEnd)
      throw new Error(`Linux batch ${i + 1} has nonzero exit, duplicate, overlap or incomplete clock`);
    exactArray(record.files, batch.files, `Linux batch ${i + 1} files`);
    exactArray(record.cmd, batch.command, `Linux batch ${i + 1} command`);
    completedSummary(summary, plan.head, `Linux batch ${i + 1} summary`, [
      'mode=repro', `heads=${plan.head}`, `command=node --test ${batch.files.join(' ')}`, 'expect=pass',
      'outcome=MATCH', `result:${plan.head}:exit=0`, `result:${plan.head}:outcome=PASS`,
    ]);
    const tapHeads = typeof tap === 'string' ? tap.split(/\r?\n/).filter(line => /^head [a-f0-9]{40}:/.test(line)) : [];
    if (tapHeads.length !== 1 || !tapHeads[0].startsWith(`head ${plan.head}:`))
      throw new Error(`Linux batch ${i + 1} TAP head/SHA mismatch`);
    const parsed = parseTap(tap);
    for (const [key, count] of parsed.cases) all.set(key, (all.get(key) ?? 0) + count);
    for (const key of Object.keys(linuxTotals)) linuxTotals[key] += parsed.totals[key];
    firstLinuxStart ??= record.start;
    lastLinuxEnd = previousEnd = record.end;
  }
  for (const key of ['tests', 'suites', 'pass', 'skipped'])
    if (reference.totals[key] !== mac.totals[key] + linuxTotals[key])
      throw new Error(`complete ${key} count differs from reference`);
  compareCases(reference.cases, all);
  if (!(firstLinuxStart < macEndSeconds && macStartSeconds < lastLinuxEnd))
    throw new Error('Mac and Linux evidence did not overlap');
  const linuxWall = lastLinuxEnd - firstLinuxStart;
  const combinedWall = Math.max(macEndSeconds, lastLinuxEnd) - Math.min(macStartSeconds, firstLinuxStart);
  return {
    status: 'MATCH', head: plan.head,
    reference: { ...reference.totals, seconds: reference.totals.duration_ms / 1000 },
    mac: { ...mac.totals, wallSeconds: macEndSeconds - macStartSeconds },
    linux: { ...linuxTotals, wallSeconds: linuxWall, overheadSeconds: linuxWall - linuxTotals.duration_ms / 1000 },
    combinedWallSeconds: combinedWall, observedSavedSeconds: reference.totals.duration_ms / 1000 - combinedWall,
    note: 'Supplementary comparison only; full owner-gates and GitHub CI remain binding.',
  };
}

const USAGE = 'usage: node scripts/perf/node-split.mjs plan --worktree <root> --head <full-sha> [--out <plan.json>] | compare --plan <plan.json> --reference <node-spec.log> --reference-summary <owner-summary.txt> --mac-spec <mac.log> --mac-start <start.txt> --mac-finish <finish.txt> --linux <record.json> <repro-summary.txt> <raw-tap.log> [--linux ...] [--out <result.json>]';
function readOptionMap(args, names, { linuxTriples = false } = {}) {
  const values = {}, linux = [];
  for (let i = 0; i < args.length; i++) {
    const name = args[i];
    if (linuxTriples && name === '--linux') {
      if (i + 3 >= args.length || args.slice(i + 1, i + 4).some(value => value.startsWith('--')))
        throw new Error('missing --linux record, summary or TAP path');
      linux.push(args.slice(i + 1, i + 4));
      i += 3;
    } else if (names.has(name)) {
      if (Object.hasOwn(values, name) || i + 1 >= args.length || args[i + 1].startsWith('--'))
        throw new Error(`missing or duplicate ${name} value`);
      values[name] = args[++i];
    } else throw new Error(`unknown option ${name}; ${USAGE}`);
  }
  return { values, linux };
}
function git(root, ...args) {
  const result = spawnSync('git', ['-C', root, ...args], { encoding: 'utf8', timeout: 5000 });
  if (result.status !== 0) throw new Error(`git ${args.join(' ')} failed: ${result.stderr.trim()}`);
  return result.stdout.trim();
}
function sameSelectionRules(root) {
  for (const file of [
    '.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs',
    '.agents/skills/mado-delegator/scripts/node-lane-exceptions.json',
  ]) {
    const source = fileURLToPath(new URL(`../../${file}`, import.meta.url));
    const target = path.join(root, file);
    let equal = false;
    try { equal = fs.readFileSync(source).equals(fs.readFileSync(target)); } catch { /* missing target refuses */ }
    if (!equal) throw new Error(`target worktree ${file} differs from this tool; use that worktree's own node-split.mjs`);
  }
}
function emit(value, out) {
  const data = JSON.stringify(value, null, 2) + '\n';
  if (out) fs.writeFileSync(out, data);
  process.stdout.write(data);
}
function read(file) { return fs.readFileSync(file, 'utf8'); }
function main(args) {
  const [command, ...rest] = args;
  if (command === '--help' || command === 'help') { process.stdout.write(USAGE + '\n'); return; }
  if (command === 'plan') {
    const { values } = readOptionMap(rest, new Set(['--worktree', '--head', '--out']));
    if (!values['--worktree'] || !values['--head']) throw new Error(USAGE);
    requireHead(values['--head']);
    const root = fs.realpathSync(values['--worktree']);
    if (git(root, 'rev-parse', '--show-toplevel') !== root) throw new Error('worktree must be a Git root');
    if (git(root, 'rev-parse', 'HEAD') !== values['--head']) throw new Error('worktree HEAD differs from requested SHA');
    if (git(root, 'status', '--porcelain', '--untracked-files=no')) throw new Error('worktree has tracked changes');
    sameSelectionRules(root);
    const { files, excepted } = nodeLaneFiles(root, null, readExceptions(NODE_LANE_EXCEPTIONS));
    emit(buildPlan({ head: values['--head'], files, excepted }), values['--out']);
  } else if (command === 'compare') {
    const { values, linux } = readOptionMap(rest, new Set(['--plan', '--reference', '--reference-summary', '--mac-spec', '--mac-start', '--mac-finish', '--out']), { linuxTriples: true });
    for (const name of ['--plan', '--reference', '--reference-summary', '--mac-spec', '--mac-start', '--mac-finish'])
      if (!values[name]) throw new Error(`missing ${name}; ${USAGE}`);
    if (!linux.length) throw new Error(`missing --linux evidence; ${USAGE}`);
    const evidence = {
      plan: JSON.parse(read(values['--plan'])), referenceSpec: read(values['--reference']),
      referenceSummary: read(values['--reference-summary']), macSpec: read(values['--mac-spec']),
      macStart: read(values['--mac-start']), macFinish: read(values['--mac-finish']),
      linuxRuns: linux.map(([record, summary, tap]) => ({ record: JSON.parse(read(record)), summary: read(summary), tap: read(tap) })),
    };
    emit(compareEvidence(evidence), values['--out']);
  } else throw new Error(USAGE);
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try { main(process.argv.slice(2)); }
  catch (error) { process.stderr.write(`node-split: ${error.message}\n`); process.exitCode = 2; }
}
