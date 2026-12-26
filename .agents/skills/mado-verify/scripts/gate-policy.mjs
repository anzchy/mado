import { spawnSync } from 'node:child_process';

// The completion ladder is shared by the evidence writer and the manual `evidence.mjs check`.
export const MANDATORY_GATES = Object.freeze(['diffcheck', 'swift', 'lcov', 'xcodegen', 'xcodebuild', 'apptests', 'node', 'ledger', 'design', 'source-scans']);

// Codex sandboxed panes cannot get a key window, so hosted App focus tests cannot run there. Such a run is recorded as
// NOT VERIFIED with a reason; the delegator's owner-gates run in the desktop session is the binding App test result.
// Only the environment-failure exit (70: no hosted result / no key window) qualifies; a test failure (1) or any other
// non-zero exit stays a failure whatever the reason says.
export const NOT_VERIFIABLE = Object.freeze(['apptests']);
export const ENVIRONMENT_EXIT = 70;

const notVerifiedEscape = g => NOT_VERIFIABLE.includes(g.name) && g.exitCode === ENVIRONMENT_EXIT && typeof g.notVerified === 'string' && g.notVerified.trim() !== '';

export function notVerifiedGates(gates) {
  return Array.isArray(gates) ? gates.filter(g => g && notVerifiedEscape(g)) : [];
}

export function gateVerdict(gates, { today, requireSourceScans = false } = {}) {
  const problems = [];
  if (!Array.isArray(gates)) return { complete: false, problems: ['missing gate list'] };
  const byName = new Map();
  for (const gate of gates) {
    if (!gate || typeof gate.name !== 'string' || !Number.isInteger(gate.exitCode)) {
      problems.push('invalid gate entry'); continue;
    }
    if (byName.has(gate.name)) problems.push(`duplicate ${gate.name}`);
    byName.set(gate.name, gate);
  }
  const node = byName.get('node');
  for (const name of MANDATORY_GATES) {
    if (name === 'source-scans' && !requireSourceScans) continue;
    const gate = byName.get(name);
    const kind = name === 'source-scans' ? ' for product-only diff' : '';
    if (!gate) problems.push(`missing ${name}${kind}`);
    else if (name === 'source-scans' && (gate.scopeSkip !== undefined || gate.notVerified !== undefined ||
      sourceScansTextSaysLaneSkipped(gate.keyLine ?? '') || sourceScansTextSaysLaneSkipped(gate.command ?? '')))
      problems.push(`source-scans must be executed${kind}`);
    else if (name === 'source-scans' && gate.exitCode !== 0) problems.push(`failed ${name}: ${gate.exitCode}${kind}`);
    else if (gate.exitCode !== 0 && !notVerifiedEscape(gate) && !gate.disposition) problems.push(`failed ${name}: ${gate.exitCode}${kind}`);
  }
  // #892 fix1 review M1: a skipped node lane is recorded only as a scopeSkip, which evidence.mjs check judges (role and diff);
  // a skip copied into keyLine or command would bypass that check.
  if (node && !node.scopeSkip && nodeTextSaysLaneSkipped(`${node.keyLine ?? ''} ${node.command ?? ''}`))
    problems.push('node: a skipped node lane must be recorded as scopeSkip (evidence.mjs check judges it)');
  // #892: a flake disposition is checked wherever it appears; only a valid one on a failed node gate counts.
  for (const gate of byName.values()) if (gate.disposition !== undefined) problems.push(...flakeDispositionProblems(gate, today));
  return { complete: problems.length === 0, problems };
}

// The gate name already identifies the lane. An unqualified skip in either field is a lane skip unless it is a test count.
const sourceScansTextSaysLaneSkipped = text => uncountedSkip(text);

// #916 added the separate scan on 2026-11-27 14:25:20 UTC. Its earlier records have no scan entry.
// Keep that narrow historical shape valid when rechecking or linking; current records cannot claim it.
export function sourceScansRequired(files, record) {
  const legacy = record?.role === 'implementer' && record.gates?.some(g => g.name === 'node' && g.scopeSkip) &&
    !record.gates?.some(g => g.name === 'source-scans') &&
    typeof record.recordedAt === 'string' && !Number.isNaN(Date.parse(record.recordedAt)) &&
    Date.parse(record.recordedAt) < Date.parse('2026-11-27T14:25:20Z');
  return (files === null || productOnlyDiff(files)) && !legacy;
}

export function productOnlyDiff(files) {
  return Array.isArray(files) && files.length > 0 && !nodeLaneRequired(files);
}


// #892 fix2 H1 (opus confirm H1 / gpt L1): node's spec reporter prints its own skipped-test count (`ℹ skipped 3`), so a
// passing keyLine such as "tests 1879, pass 1876, fail 0, skipped 3" is not a skipped lane. The lane-level form owner-gates
// writes (`node=skipped (…)`, also `node: skip`) always counts; otherwise a count next to the word is removed first, and
// any "skip"/"skipped" left (for example "skipped (" or "node lane skipped") counts.
const LANE_SKIP = /\bnode\s*[=:]\s*skip(?:ped)?\b/i;
const SKIP_COUNT = /\bskip(?:ped)?\s*[:=]?\s*\d+\b|\b\d+\s+skip(?:ped)?\b(?!\s*\()/gi;
const uncountedSkip = text => /\bskip(?:ped)?\b/i.test(text.replace(SKIP_COUNT, ' '));
export function nodeTextSaysLaneSkipped(text) {
  return LANE_SKIP.test(text) || uncountedSkip(text);
}

// #892 (owner 2026-11-25): an implementer runs the node lane only when the diff touches one of these prefixes; the
// delegator's owner-gates run and GitHub CI cover the rest. owner-gates-tools.mjs `select` and evidence.mjs check share it.
// An empty (or unreadable) diff requires the lane: fail closed.
export const NODE_LANE_PREFIXES = Object.freeze(['scripts/', '.agents/', '.github/', '.claude/']);
export function nodeLaneRequired(files) {
  return !files.length || files.some(file => NODE_LANE_PREFIXES.some(prefix => file.startsWith(prefix)));
}

// #892 fix1 (gpt F1 / opus M1): diff paths are read from `git diff --name-only -z`. Git's display form quotes non-ASCII
// and control characters ("scripts/\346\265\213…"), which matched no prefix. owner-gates.sh runs `git <DIFF_NAME_ARGS>` (a
// test checks the text); evidence.mjs check uses listDiffPaths. --no-renames lists a rename as its old and new path.
// #1206 fix1 (gpt F1): settings that can hide a changed path are pinned here. --ignore-submodules=none overrides
// diff.ignoreSubmodules and submodule.<name>.ignore (config, GIT_CONFIG_*, a committed .gitmodules), so a gitlink stays
// listed; --no-replace-objects stops refs/replace/* from swapping the commits or trees read. listDiffPaths and the
// App-facing decision also drop inherited GIT_* variables (gitEnv), as tdd-separation.mjs does.
export const DIFF_NAME_ARGS = Object.freeze(['--no-replace-objects', 'diff', '--name-only', '-z', '--no-renames', '--ignore-submodules=none']);
// #1206 fix2: replace refs and grafts also change ancestry (a replaced or grafted main tip moves the merge-base past an App
// commit), so gitEnv turns both off: GIT_GRAFT_FILE names a path that cannot exist, which also hides .git/info/grafts.
export const NO_HISTORY_REWRITES = Object.freeze({ GIT_NO_REPLACE_OBJECTS: '1', GIT_GRAFT_FILE: '/dev/null/no-grafts' });
export const gitEnv = () => ({ ...Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_'))), ...NO_HISTORY_REWRITES });
export function parseNulPaths(text) {
  return text.split('\0').filter(file => file !== '');
}
// null when Git cannot list the diff (bad base, not a repository): the caller fails closed.
export function listDiffPaths(cwd, base, head) {
  const r = spawnSync('git', [...DIFF_NAME_ARGS, base, head], { cwd, env: gitEnv(), encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  return r.status === 0 ? parseNulPaths(r.stdout) : null;
}

// #892: is a failing node test "in the diff"? Its file is in the diff, the diff touches its directory (the source it
// tests usually sits beside it), or its name contains the base name of a test file in the diff (the failureFact rule).
// #892 fix1 (gpt F2 / opus M2): fail closed. A node test's inputs outside its directory are not proven (owner-gates.helpers.mjs
// copies and runs scripts/heavy-lock.sh, scripts/tdd/heavy-lock.py, scripts/ci/native-inputs.mjs and gate-policy.mjs;
// owner-gates-tools.test.mjs imports gate-policy.mjs), so any changed path under a NODE_LANE_PREFIXES directory puts every
// failing node test in the diff: no rerun, no disposition. Product files the tests read are the reviewer's check (SKILL.md).
export function failingTestInDiff({ file, name }, diffFiles) {
  // An empty (or unreadable) diff fails closed, as in nodeLaneRequired (review L2).
  if (!diffFiles.length) return true;
  if (diffFiles.some(changed => NODE_LANE_PREFIXES.some(prefix => changed.startsWith(prefix)))) return true;
  const dir = file.includes('/') ? file.slice(0, file.lastIndexOf('/') + 1) : '';
  // A test directory named tests/ tests its parent's tree (for example mado-verify/tests and mado-verify/scripts).
  const tree = /(?:^|\/)tests\/$/.test(dir) ? dir.replace(/tests\/$/, '') : null;
  return diffFiles.some(changed => changed === file || (dir && changed.startsWith(dir) && !changed.slice(dir.length).includes('/')) ||
    (tree !== null && tree !== '' && changed.startsWith(tree)) ||
    (/\.test\.[cm]?js$/.test(changed) && name.includes(changed.slice(changed.lastIndexOf('/') + 1).replace(/\.test\.[cm]?js$/, ''))));
}

// #892: the one bounded exception to "no flake exception". A node gate that failed may count only with a reviewed flake
// disposition: attempt 1 failed (its exit is the gate's), exactly one serial rerun of exactly the failed files passed, and
// the disposition names exactly the failing tests, an issue, an author, an owner, a distinct reviewer with a checkable
// reference, an expiry at most 30 days out and the retained failed attempt. Whether the tests are outside the diff is checked by evidence.mjs check (it has the diff).
export const FLAKE_MAX_DAYS = 30;
// #892 fix1 L3: the disposition names #891 or one of its successors, listed here in a reviewed commit.
export const FLAKE_ISSUES = Object.freeze([891]);
// #892 fix1 WI-3 (gpt F3 / opus M3): one party under different spellings ("delegator", "mado-delegator", "Delegator ").
// Letters and digits of any script count (review L1: "李四" stays itself); a name with none ("—") has an empty key, refused.
export const partyKey = name => String(name ?? '').trim().toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '-').replace(/^-+|-+$/g, '').replace(/^mado-/, '');
// The review reference must be something a human can open: a comment or review on the evidence repository, or a file the
// reviewer wrote under ~/.mado/herdr/delegator/ (evidence.mjs check opens it and requires the reviewer's marker line
// `flake-review: head=<full sha> reviewedBy=<reviewedBy>`, which owner-gates never writes).
const REVIEW_REF_DIR = '~/.mado/herdr/delegator/';
const REVIEW_REF_URL = /^https:\/\/github\.com\/anzchy\/mado\/(?:issues\/[1-9]\d*#issuecomment-\d+|pull\/[1-9]\d*#(?:issuecomment-\d+|pullrequestreview-\d+|discussion_r\d+))$/;
export function reviewRefKind(ref) {
  if (typeof ref !== 'string') return null;
  if (REVIEW_REF_URL.test(ref)) return 'url';
  if (!ref.startsWith(REVIEW_REF_DIR) || ref.includes('\0')) return null;
  const parts = ref.slice(REVIEW_REF_DIR.length).split('/');
  // review H1: an owner-gates summary, log or diff list names the head too, and an implementer's run can write one here.
  // fix2 (opus confirm L2): owner-gates writes only .txt, .log and .nul files, so the one accepted kind is a .md note.
  if (!/[^/]\.md$/.test(ref)) return null;
  return parts.every(part => part !== '' && part !== '.' && part !== '..') ? 'path' : null;
}
const isoDay = text => {
  if (typeof text !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(text)) return null;
  const date = new Date(`${text}T00:00:00.000Z`);
  return Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === text ? date : null;
};
const nonblank = value => typeof value === 'string' && value.trim() !== '';
const testKey = t => `${t.file}\u0000${t.name}`;
// In-diff is decided on repository-relative paths, so a disposition path must be one: no leading /, ./ or ../, no empty,
// . or .. segment.
const repoRelative = file => typeof file === 'string' && file !== '' && !file.startsWith('/') &&
  file.split('/').every(part => part !== '' && part !== '.' && part !== '..');
export function flakeDispositionProblems(gate, today = new Date().toISOString().slice(0, 10)) {
  const problems = [], d = gate.disposition, attempts = gate.attempts;
  if (gate.name !== 'node') return [`${gate.name}: only the node gate can carry a flake disposition`];
  if (gate.exitCode === 0) return ['node: disposition on a passing gate'];
  if (!Array.isArray(attempts) || attempts.length !== 2) return ['node: disposition needs exactly two attempts (the failed run and its one rerun)'];
  const [first, rerun] = attempts;
  if (first?.exitCode !== gate.exitCode) problems.push('node: attempt 1 exit must be the gate exit');
  if (!nonblank(first?.log)) problems.push('node: attempt 1 needs its retained log');
  const tests = Array.isArray(first?.tests) ? first.tests : [];
  if (!tests.length || tests.some(t => !nonblank(t?.file) || !nonblank(t?.name))) problems.push('node: attempt 1 needs the failing tests (file and exact name)');
  else if (tests.some(t => !repoRelative(t.file))) problems.push('node: failing test files must be normalized repository-relative paths');
  const files = [...new Set(tests.map(t => t?.file))].sort();
  if (rerun?.exitCode !== 0) problems.push('node: the rerun did not pass');
  if (!nonblank(rerun?.log)) problems.push('node: the rerun needs its log');
  if (!Array.isArray(rerun?.files) || JSON.stringify([...rerun.files].sort()) !== JSON.stringify(files)) problems.push('node: the rerun must run exactly the failed files');
  if (!d || typeof d !== 'object') return [...problems, 'node: missing disposition'];
  if (d.kind !== 'flaky') problems.push('node: disposition kind must be flaky');
  const named = Array.isArray(d.tests) ? d.tests : [];
  const want = new Set(tests.map(testKey)), got = new Set(named.map(t => testKey(t ?? {})));
  if (named.length !== got.size || want.size !== got.size || [...want].some(key => !got.has(key))) problems.push('node: disposition must name exactly the failing tests');
  if (!Number.isSafeInteger(d.issue) || d.issue < 1) problems.push('node: disposition issue must be a positive integer');
  else if (!FLAKE_ISSUES.includes(d.issue)) problems.push(`node: disposition issue must be #891 or a listed successor (${FLAKE_ISSUES.map(n => `#${n}`).join(', ')}), got #${d.issue}`);
  if (!nonblank(d.author) || partyKey(d.author) === '') problems.push('node: disposition needs an author (who wrote the record)');
  if (!nonblank(d.owner) || partyKey(d.owner) === '') problems.push('node: disposition needs an owner');
  if (!nonblank(d.reviewedBy) || partyKey(d.reviewedBy) === '') problems.push('node: disposition needs reviewedBy (a name with letters or digits)');
  else if (partyKey(d.reviewedBy) === partyKey(d.owner)) problems.push('node: disposition reviewedBy must be someone other than its owner');
  else if (partyKey(d.reviewedBy) === partyKey(d.author)) problems.push('node: disposition reviewedBy must be someone other than its author (no self-review)');
  if (!reviewRefKind(d.reviewRef)) problems.push('node: disposition reviewRef must be a comment URL on anzchy/mado or a ~/.mado/herdr/delegator/<file> path');
  if (d.failedAttempt !== first?.log) problems.push('node: disposition failedAttempt must be the retained attempt 1 log');
  const expiry = isoDay(d.expires), now = isoDay(today);
  if (!now) problems.push(`node: cannot judge the disposition expiry: today ${today} is not a real ISO date`);
  if (!expiry) problems.push(`node: disposition expires must be a real ISO date, got ${d.expires}`);
  else if (now && expiry < now) problems.push(`node: disposition expires ${d.expires}, which has passed`);
  else if (now && (expiry - now) / 86_400_000 > FLAKE_MAX_DAYS) problems.push(`node: disposition expires ${d.expires} is more than ${FLAKE_MAX_DAYS} days out`);
  return problems;
}
export const flakyGates = gates => Array.isArray(gates) ? gates.filter(g => g && g.name === 'node' && g.exitCode !== 0 && g.disposition) : [];

// #898 tdd-separation lane (owner 2026-11-25): evidence that each RED was recorded on a clean committed tree. The lane is
// tdd-separation.mjs; the path classes, the selection and the record findings live here so owner-gates-tools, evidence.mjs
// and the lane share them. It ships report-only: owner-gates and evidence.mjs check print its verdict and warnings but do
// not fail, until the delegator flips TDD_SEPARATION_MODE to 'mandatory' in a reviewed commit after the dry run.
export const TDD_SEPARATION_LANE = 'tdd-separation';
export const TDD_SEPARATION_MODE = 'report-only';
// Test paths: tdd-guardian 0.10.2's isTestFile heuristic (file names and test directories) plus Mado's test targets and
// fixtures. Documentation: docs/ and *.md. Everything else is production (tooling scripts included).
const TEST_FILE_RES = [/[._-](test|tests|spec|specs)\.[a-z0-9]+$/i, /^test_[^/]+\.py$/i, /^[^/]+_test\.(go|py|rb|rs|dart|exs?)$/i,
  /(Test|Tests|Spec|Specs|IT)\.(java|kt|kts|scala|cs|fs|swift|groovy)$/, /^[^/]+Tests?\.swift$/, /\.feature$/i];
const TEST_DIR_RE = /(^|\/)(tests?|specs?|__tests__|__specs__|testing|it|e2e|integration-tests|fixtures|AppTests|UITests|TestAssets)(\/|$)/i;
const BOOKKEEPING_RE = /(^|\/)\.claude\/tdd-guardian\//;
export function isTestPath(file) {
  const clean = String(file ?? '').trim().replace(/\\/g, '/');
  if (!clean) return false;
  const base = clean.slice(clean.lastIndexOf('/') + 1);
  return TEST_FILE_RES.some(re => re.test(base)) || TEST_DIR_RE.test(clean.slice(0, clean.lastIndexOf('/') + 1));
}
export const isDocPath = file => typeof file === 'string' && (file.startsWith('docs/') || /\.md$/i.test(file));
export const isProductionPath = file => typeof file === 'string' && file !== '' && !isTestPath(file) && !isDocPath(file) && !BOOKKEEPING_RE.test(file);
// Selection: the lane is required for product code (App/, Packages/, project.yml outside tests and docs). Docs-only and
// tooling diffs are skipped by this rule; their RED trailers are still evaluated and reported (warnings only).
export const PRODUCT_CODE_PREFIXES = Object.freeze(['App/', 'Packages/']);
export const PRODUCT_CODE_FILES = Object.freeze(['project.yml']);
export function tddSeparationRequired(files) {
  return files.some(file => isProductionPath(file) && (PRODUCT_CODE_FILES.includes(file) || PRODUCT_CODE_PREFIXES.some(prefix => file.startsWith(prefix))));
}
const COUNT_KEYS = ['receipts', 'held', 'refused', 'unknown', 'waived', 'exceptions'];
const wellFormed = r => r && typeof r === 'object' && r.lane === TDD_SEPARATION_LANE && typeof r.verdict === 'string' &&
  (['skipped', 'error'].includes(r.verdict) || (r.counts && COUNT_KEYS.every(k => Number.isSafeInteger(r.counts[k]))));
// fix1: a stored result matches the recomputation as accepted (the delegator's run, with its --accept-waiver list) or as
// raw (before any acceptance: the implementer's run). The claims and their digests are part of both views.
const claimsKey = r => (r.claims ?? []).map(c => `${c.id}@${c.digest}`);
const acceptedView = r => JSON.stringify([r.verdict, COUNT_KEYS.map(k => r.counts?.[k] ?? null), (r.receipts ?? []).map(e => `${e.id}:${e.status}`),
  (r.outside ?? []).map(o => `${o.commit}:${o.waiver ?? ''}`), r.waivers ?? [], claimsKey(r)]);
// fix2: a run with --accept-replay stores raw.outside and raw.claims from its run without any acceptance.
const rawView = r => JSON.stringify([r.raw?.verdict ?? r.verdict, COUNT_KEYS.map(k => (r.raw?.counts ?? r.counts)?.[k] ?? null),
  (r.receipts ?? []).map(e => `${e.id}:${e.rawStatus ?? e.status}`), (r.raw?.outside ?? (r.outside ?? []).map(o => o.commit)).map(c => `${c}:`), [],
  r.raw?.claims ?? claimsKey(r)]);
const sameResult = (stored, recomputed) => acceptedView(stored) === acceptedView(recomputed) || acceptedView(stored) === rawView(recomputed);
// stored: the record's tddSeparation; recomputed: evidence.mjs check's own run of the lane (undefined if not run);
// required: tddSeparationRequired(diff). Mandatory mode turns required findings into problems (refusal); report-only, and
// any finding on a diff that does not require the lane, are warnings.
export function tddSeparationFindings({ stored, recomputed, required, mode = TDD_SEPARATION_MODE }) {
  const issues = [];
  if (stored === undefined || stored === null) {
    if (required) issues.push('missing: a product-code record needs the lane result (owner-gates <prefix>-tdd-separation.json as tddSeparation)');
  } else if (!wellFormed(stored)) issues.push('malformed lane result in the record');
  else {
    if (recomputed && !sameResult(stored, recomputed))
      issues.push(`stored result differs from the recomputation (stored ${stored.verdict}, recomputed ${recomputed.verdict}${recomputed.reason ? `: ${recomputed.reason}` : ''})`);
    const verdict = recomputed?.verdict ?? stored.verdict;
    if (['refused', 'unknown', 'error'].includes(verdict)) issues.push(`verdict ${verdict}${(recomputed ?? stored).reason ? ` (${(recomputed ?? stored).reason})` : ''}`);
  }
  return mode === 'mandatory' && required ? { problems: issues, warnings: [] } : { problems: [], warnings: issues };
}
