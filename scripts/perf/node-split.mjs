import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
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
    macEnv: { MADO_HEAVY_LOCK_WAIT_SECS: process.env.MADO_HEAVY_LOCK_WAIT_SECS || '3600' },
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
  if (!text.endsWith('\n') || lines.filter(Boolean).at(-1) !== `${mark} duration_ms ${totals.duration_ms}`)
    throw new Error('test log is truncated or has content after the footer');
  if (!(totals.tests > 0 && totals.duration_ms > 0 && totals.tests === totals.pass + totals.skipped &&
      totals.fail === 0 && totals.cancelled === 0 && totals.todo === 0))
    throw new Error('test footer reports failed, skipped inconsistently, or zero tests');
  return totals;
}
// Both reporters finish a suite after its children. Reading result rows backwards
// puts the enclosing suite on the path before any of its children's results.
function caseMultiset(rows) {
  const ancestry = [], cases = new Map();
  for (const { depth, name, skip } of rows.reverse()) {
    if (!Number.isInteger(depth) || depth > ancestry.length)
      throw new Error('invalid nesting in test multiset');
    ancestry.length = depth;
    const key = JSON.stringify([ancestry, name, skip]);
    cases.set(key, (cases.get(key) ?? 0) + 1);
    ancestry.push(name);
  }
  return cases;
}
function parseSpec(text) {
  const totals = footer(text, 'ℹ');
  const rows = [];
  let skips = 0;
  for (const line of text.split(/\r?\n/)) {
    const match = /^( *)([✔✖﹣✓]) (.*) \([\d.]+ms\)(?: # (.*))?$/.exec(line);
    if (!match) continue;
    if (match[2] === '✖') throw new Error(`spec failure: ${match[3]}`);
    const skip = match[2] === '﹣' ? (match[4]?.trim() || 'SKIP') : '';
    if (skip) skips++;
    rows.push({ depth: match[1].length / 2, name: match[3], skip });
  }
  if (rows.length !== totals.tests + totals.suites || skips !== totals.skipped)
    throw new Error('spec count or skip mismatch');
  return { totals, cases: caseMultiset(rows) };
}
function parseTap(text) {
  const totals = footer(text, '#');
  const lines = text.split(/\r?\n/);
  if (lines.filter(line => line === 'TAP version 13').length !== 1) throw new Error('TAP header missing or duplicate');
  const counts = new Map();
  const rows = [];
  let finished = false, skips = 0;
  for (const line of lines) {
    const plan = /^( *)1\.\.(\d+)$/.exec(line);
    if (plan) {
      const depth = plan[1].length / 4;
      if (finished || counts.get(depth) !== Number(plan[2])) throw new Error('TAP plan count mismatch');
      counts.delete(depth);
      finished = depth === 0;
      continue;
    }
    const match = /^( *)(ok|not ok) (\d+) - (.*)$/.exec(line);
    if (!match) continue;
    if (match[2] !== 'ok') throw new Error(`TAP failure: ${match[4]}`);
    const depth = match[1].length / 4;
    const number = (counts.get(depth) ?? 0) + 1;
    if (finished || !Number.isInteger(depth) || number !== Number(match[3]) || counts.has(depth + 1))
      throw new Error('TAP numbering or nested plan mismatch');
    counts.set(depth, number);
    const title = match[4];
    const marker = title.indexOf(' # SKIP');
    const name = (marker < 0 ? title : title.slice(0, marker)).replace(/\\([\\#])/g, '$1');
    const skip = marker < 0 ? '' : (title.slice(marker + ' # SKIP'.length).trim() || 'SKIP');
    if (skip) skips++;
    rows.push({ depth, name, skip });
  }
  if (!finished || counts.size || rows.length !== totals.tests + totals.suites || skips !== totals.skipped)
    throw new Error('TAP plan, count or skip mismatch');
  return { totals, cases: caseMultiset(rows) };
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
function planFor(worktree, head) {
  if (!worktree) throw new Error('a worktree is required');
  requireHead(head);
  const root = fs.realpathSync(worktree);
  if (git(root, 'rev-parse', '--show-toplevel') !== root) throw new Error('worktree must be a Git root');
  if (git(root, 'rev-parse', 'HEAD') !== head) throw new Error('worktree HEAD differs from requested SHA');
  sameSelectionRules(root);
  if (git(root, 'status', '--porcelain', '--untracked-files=no')) throw new Error('worktree has tracked changes');
  const selection = nodeLaneFiles(root, null, readExceptions(NODE_LANE_EXCEPTIONS));
  const plan = buildPlan({ head, ...selection });
  // The selector reads the filesystem, so even ignored tests can alter the run.
  const tracked = new Set(git(root, 'ls-files', '-z', '--', ...RULES, ...plan.files, ...plan.exceptions).split('\0'));
  for (const file of [...RULES, ...plan.files, ...plan.exceptions])
    if (!tracked.has(file)) throw new Error(`untracked Node lane input: ${file}`);
  return plan;
}
function validatePlan(worktree, plan) {
  const expected = planFor(worktree, plan?.head);
  if (!isDeepStrictEqual(plan, expected)) throw new Error('plan differs from verified worktree selection, partition or commands');
}
function digest(text) {
  return createHash('sha256').update(text).digest('hex');
}
function checkDigest(actual, text, label) {
  if (actual !== digest(text)) throw new Error(`${label} SHA256 digest missing or different`);
}
function parseBatch(head, batch, summary, tap, success) {
  const label = `Linux batch ${batch.id}`;
  const required = ['mode=repro', `heads=${head}`, `command=${batch.command[4]}`, 'expect=pass'];
  if (success) required.push('outcome=MATCH', `result:${head}:exit=0`, `result:${head}:outcome=PASS`);
  completedSummary(summary, head, label + ' summary', required);
  const markers = [...tap.matchAll(/^[ \t]*head\b[^\r\n]*/gim)];
  // Git may announce a checkout before repro prints its single head marker.
  while (markers.length && /^HEAD is now at [0-9a-f]{4,40}(?: .*)?$/.test(markers[0][0])) markers.shift();
  if (markers.length !== 1 || markers[0][0] !== `head ${head}:`)
    throw new Error(`${label} TAP head/SHA mismatch`);
  if (!success) return;
  const prefix = tap.slice(0, markers[0].index);
  if (/^[ \t]*(?:TAP version\b|(?:not )?ok\b|1\.\.\d+|Bail out!|#\s*Subtest:|#\s*(?:tests|suites|pass|fail|cancelled|skipped|todo|duration_ms)\b)/im.test(prefix))
    throw new Error(`${label} unexpected TAP in preflight prefix`);
  // repro.mjs prints the marker, output.slice(0, 100000), then one newline.
  const body = tap.slice(markers[0].index + markers[0][0].length);
  if (!/^\r?\n/.test(body) || !body.endsWith('\n')) throw new Error(`${label} truncated TAP wrapper`);
  const payload = body.replace(/^\r?\n/, '').slice(0, -1);
  if (payload.length >= 100000)
    throw new Error(`${label} reached the 100000 UTF-16 code unit repro limit; possible truncation, review batch sizes`);
  return parseTap(payload);
}

function checkMacDuration(start, end, durationMs) {
  // Historical records used whole epoch seconds. New fractional clocks round to milliseconds.
  const toleranceMs = Number.isInteger(start) && Number.isInteger(end) ? 1000 : 1;
  if (end < start + (durationMs - toleranceMs) / 1000)
    throw new Error('Mac wall time is shorter than the reported spec duration');
}

export function compareEvidence({ worktree, plan, referenceSpec, referenceSummary, macSpec, macStart, macFinish, linuxRuns }) {
  validatePlan(worktree, plan);
  completedSummary(referenceSummary, plan.head, 'reference summary', ['node=0']);
  const reference = parseSpec(referenceSpec);
  const mac = parseSpec(macSpec);
  const start = fields(macStart, 'Mac start'), finish = fields(macFinish, 'Mac finish');
  if (start.head !== plan.head) throw new Error('Mac start head/SHA mismatch');
  if (start.tracked_clean !== 'yes' || start.node_suites_exact_match !== 'yes' || start.partition_disjoint_cover !== 'yes')
    throw new Error('Mac start preflight is incomplete');
  if (Number(start.path_count) !== plan.mac.length) throw new Error('Mac start path count differs from plan');
  const macStartSeconds = Number(start.start_epoch), macEndSeconds = Number(finish.end_epoch);
  if (!Number.isFinite(macStartSeconds) || !Number.isFinite(macEndSeconds) || macStartSeconds <= 0 || macEndSeconds <= macStartSeconds ||
      Number(finish.wall_seconds) !== macEndSeconds - macStartSeconds || finish.exit_code !== '0')
    throw new Error('Mac finish has invalid time or nonzero exit');
  checkMacDuration(macStartSeconds, macEndSeconds, mac.totals.duration_ms);
  if (!Array.isArray(linuxRuns) || linuxRuns.length !== plan.linuxBatches.length)
    throw new Error('Linux batch evidence count differs from plan');
  const all = new Map(mac.cases);
  const linuxTotals = { tests: 0, suites: 0, pass: 0, skipped: 0, duration_ms: 0 };
  let firstLinuxStart, lastLinuxEnd, previousEnd = -Infinity;
  for (let i = 0; i < linuxRuns.length; i++) {
    const { record, summary, tap } = linuxRuns[i] ?? {};
    const batch = plan.linuxBatches[i];
    if (!record || record.exit !== 0 || !Number.isFinite(record.start) || !Number.isFinite(record.end) ||
        record.start <= 0 || record.end <= record.start || record.start < previousEnd)
      throw new Error(`Linux batch ${i + 1} has nonzero exit, duplicate, overlap or incomplete clock`);
    exactArray(record.files, batch.files, `Linux batch ${i + 1} files`);
    exactArray(record.cmd, batch.command, `Linux batch ${i + 1} command`);
    if (record.head !== plan.head || record.id !== batch.id) throw new Error('Linux batch ID or head mismatch');
    const parsed = parseBatch(plan.head, batch, summary, tap, true);
    // Allow one millisecond for timestamp rounding, independent of gaps between batches.
    if (record.end < record.start + (parsed.totals.duration_ms - 1) / 1000)
      throw new Error(`Linux batch ${i + 1} wall time is shorter than its TAP duration`);
    for (const [key, count] of parsed.cases) all.set(key, (all.get(key) ?? 0) + count);
    for (const key of Object.keys(linuxTotals)) linuxTotals[key] += parsed.totals[key];
    firstLinuxStart ??= record.start;
    lastLinuxEnd = previousEnd = record.end;
  }
  for (const key of ['tests', 'suites', 'pass', 'skipped'])
    if (reference.totals[key] !== mac.totals[key] + linuxTotals[key])
      throw new Error(`complete ${key} count differs from reference`);
  compareCases(reference.cases, all);
  checkDigest(finish.mac_sha256, macSpec, 'Mac spec');
  checkDigest(finish.reference_sha256, referenceSpec, 'reference spec');
  checkDigest(finish.reference_summary_sha256, referenceSummary, 'reference summary');
  for (const { record, tap, summary } of linuxRuns) {
    checkDigest(record.tapSha256, tap, 'Linux TAP');
    checkDigest(record.summarySha256, summary, 'Linux summary');
  }
  if (!(firstLinuxStart < macEndSeconds && macStartSeconds < lastLinuxEnd))
    throw new Error('Mac and Linux evidence did not overlap');
  const linuxWall = lastLinuxEnd - firstLinuxStart;
  if (linuxWall < linuxTotals.duration_ms / 1000) throw new Error('negative Linux overhead; check batch clocks');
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

const USAGE = `usage: node scripts/perf/node-split.mjs <command> --worktree <root>
  plan --head <full-sha> [--out <plan.json>]
  record-mac --plan <plan.json> <Mac files> --start <epoch> --end <epoch> --exit <code>
  record-linux --plan <plan.json> --batch <id> --summary <summary> --tap <raw> --start <epoch> --end <epoch> --exit <code> --out <record.json>
  compare --plan <plan.json> <Mac files> --linux <record.json> <summary> <raw> [--linux ...] [--out <result.json>]
Mac files: --reference <spec> --reference-summary <summary> --mac-spec <spec> --mac-start <start> --mac-finish <finish>`;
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
const RULES = [
    '.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs',
    '.agents/skills/mado-delegator/scripts/node-lane-exceptions.json',
];
function sameSelectionRules(root) {
  for (const file of RULES) {
    const source = fileURLToPath(new URL(`../../${file}`, import.meta.url));
    const target = path.join(root, file);
    let equal = false;
    try { equal = fs.readFileSync(source).equals(fs.readFileSync(target)); } catch { /* missing target refuses */ }
    if (!equal) throw new Error(`target worktree ${file} differs from this tool; use that worktree's own node-split.mjs`);
  }
}
function emit(value, out) {
  const data = JSON.stringify(value, null, 2) + '\n';
  if (out) fs.writeFileSync(out, data, { flag: 'wx' });
  process.stdout.write(data);
}
// Preserve exact bytes for SHA-256, rejecting invalid UTF-8 instead of silently replacing it.
function read(file) {
  return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(fs.readFileSync(file));
}
function readJSON(file) {
  const text = read(file);
  const value = JSON.parse(text);
  // JSON.parse validates syntax but discards earlier keys. Scan the validated
  // source for object boundaries and quoted keys, ignoring braces in strings.
  const objects = [];
  for (const [token, colon] of text.matchAll(/"(?:[^"\\]|\\.)*"(\s*:)?|[{}]/g)) {
    if (token === '{') objects.push(new Set());
    else if (token === '}') objects.pop();
    else if (colon) {
      const key = JSON.parse(token.slice(0, -colon.length));
      const keys = objects.at(-1);
      if (keys.has(key)) throw new Error(`duplicate JSON key ${JSON.stringify(key)} in ${file}`);
      keys.add(key);
    }
  }
  return value;
}
function recordClock(values) {
  const start = Number(values['--start']), end = Number(values['--end']), exit = Number(values['--exit']);
  if (!Number.isFinite(start) || start <= 0 || !Number.isFinite(end) || end <= start ||
      !Number.isInteger(exit) || exit < 0 || exit > 255) throw new Error('invalid clock or exit status');
  return { start, end, exit };
}
function macInputs(values) {
  return {
    referenceSpec: read(values['--reference']), referenceSummary: read(values['--reference-summary']),
    macSpec: read(values['--mac-spec']),
  };
}
function recordMac(plan, values, { start, end, exit }) {
  const { referenceSpec, referenceSummary, macSpec } = macInputs(values);
  completedSummary(referenceSummary, plan.head, 'reference summary', ['node=0']);
  parseSpec(referenceSpec);
  if (!exit) checkMacDuration(start, end, parseSpec(macSpec).totals.duration_ms);
  const startFile = values['--mac-start'], finishFile = values['--mac-finish'];
  if (path.resolve(startFile) === path.resolve(finishFile) || fs.existsSync(startFile) || fs.existsSync(finishFile))
    throw new Error('refusing to overwrite existing Mac records');
  fs.writeFileSync(startFile, [
    `start_epoch=${start}`, `head=${plan.head}`, 'tracked_clean=yes', `path_count=${plan.mac.length}`,
    'node_suites_exact_match=yes', 'partition_disjoint_cover=yes', '',
  ].join('\n'), { flag: 'wx' });
  fs.writeFileSync(finishFile, [
    `end_epoch=${end}`, `wall_seconds=${end - start}`, `exit_code=${exit}`, `mac_sha256=${digest(macSpec)}`,
    `reference_sha256=${digest(referenceSpec)}`, `reference_summary_sha256=${digest(referenceSummary)}`, '',
  ].join('\n'), { flag: 'wx' });
}
function recordLinux(plan, values, clock) {
  const batch = plan.linuxBatches.find(item => item.id === values['--batch']);
  if (!batch) throw new Error('unknown Linux batch ID');
  const summary = read(values['--summary']), tap = read(values['--tap']);
  parseBatch(plan.head, batch, summary, tap, clock.exit === 0);
  emit({ head: plan.head, id: batch.id, files: batch.files, cmd: batch.command, ...clock,
    summarySha256: digest(summary), tapSha256: digest(tap) }, values['--out']);
}

function main([command, ...args]) {
  if (command === '--help' || command === 'help') { process.stdout.write(USAGE + '\n'); return; }
  const mac = ['--reference', '--reference-summary', '--mac-spec', '--mac-start', '--mac-finish'];
  const clock = ['--start', '--end', '--exit'];
  const options = {
    plan: ['--head'],
    compare: ['--plan', ...mac],
    'record-mac': ['--plan', ...mac, ...clock],
    'record-linux': ['--plan', '--batch', '--summary', '--tap', ...clock, '--out'],
  };
  if (!Object.hasOwn(options, command)) throw new Error(USAGE);
  const required = ['--worktree', ...options[command]];
  const allowed = new Set(required);
  if (command === 'plan' || command === 'compare') allowed.add('--out');
  const { values, linux } = readOptionMap(args, allowed, { linuxTriples: command === 'compare' });
  for (const name of required) if (!values[name]) throw new Error(`missing ${name}; ${USAGE}`);
  const worktree = values['--worktree'];
  if (command === 'plan') return emit(planFor(worktree, values['--head']), values['--out']);
  const plan = readJSON(values['--plan']);
  if (command === 'compare') {
    if (!linux.length) throw new Error(`missing --linux evidence; ${USAGE}`);
    const evidence = {
      worktree, plan, ...macInputs(values),
      macStart: read(values['--mac-start']), macFinish: read(values['--mac-finish']),
      linuxRuns: linux.map(([record, summary, tap]) => ({ record: readJSON(record), summary: read(summary), tap: read(tap) })),
    };
    return emit(compareEvidence(evidence), values['--out']);
  }
  validatePlan(worktree, plan);
  if (command === 'record-mac') recordMac(plan, values, recordClock(values));
  else recordLinux(plan, values, recordClock(values));
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try { main(process.argv.slice(2)); }
  catch (error) { process.stderr.write(`node-split: ${error.message}\n`); process.exitCode = 2; }
}
