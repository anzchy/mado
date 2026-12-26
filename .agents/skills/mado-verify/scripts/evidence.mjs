#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import os from 'node:os';
import { fileURLToPath } from 'node:url';
import { failingTestInDiff, flakyGates, gateVerdict, listDiffPaths, MANDATORY_GATES, nodeLaneRequired, notVerifiedGates, reviewRefKind, sourceScansRequired,
  TDD_SEPARATION_MODE, tddSeparationFindings, tddSeparationRequired } from './gate-policy.mjs';
import { evaluateSeparation, summaryLine } from './tdd-separation.mjs';
import { directFingerprints, evaluateReuse, linkedLanes, verifyLinkedRecord } from './reuse-policy.mjs';
import { paneHomeReason } from './task-worktree.mjs';
import { appFacingAtCommits } from './app-facing-rules.mjs';
import { gitEnv } from './gate-policy.mjs';
// A pre-#1210 archived repository can carry this script without the range module. Its unpinned records retain
// the historical path; a head that contains the new module must supply the pinned tuple.
const rangeModule = path.join(path.dirname(fileURLToPath(import.meta.url)), 'verification-range.mjs');
const headHasRangeModule = (worktree, sha) => {
  const git = (...args) => spawnSync('git', ['--no-replace-objects', ...args], { cwd: worktree, env: gitEnv(), encoding: 'utf8' });
  const marker = '.agents/skills/mado-verify/scripts/verification-range.mjs';
  if (git('cat-file', '-e', `${sha}:${marker}`).status === 0) return true;
  const main = git('merge-base', sha, 'origin/main');
  if (main.status !== 0) return true;
  if (git('cat-file', '-e', `${main.stdout.trim()}:${marker}`).status === 0) return true;
  const shallow = git('rev-parse', '--is-shallow-repository');
  if (shallow.status !== 0 || shallow.stdout.trim() === 'true') return true;
  const log = git('log', '--full-history', '-1', '--format=%H', sha, '--', marker);
  return log.status !== 0 || Boolean(log.stdout.trim());
};
const validateVerificationRange = fs.existsSync(rangeModule)
  ? (await import('./verification-range.mjs')).validateVerificationRange
  : () => { throw new Error('pinned range module is missing'); };

const [mode, input] = process.argv.slice(2);
function validateGateList(gates) {
  if (!Array.isArray(gates)) throw new Error('invalid gate list');
  const seen = new Set();
  for (const [index, gate] of gates.entries()) {
    const validName = typeof gate?.name === 'string' && gate.name.length > 0;
    const name = validName ? gate.name : `(entry ${index + 1})`;
    if (!validName || name.trim() !== name || (MANDATORY_GATES.some(required => required.toLowerCase() === name.toLowerCase()) && !MANDATORY_GATES.includes(name)))
      throw new Error(`invalid gate name ${JSON.stringify(name)}: use the exact name`);
    if (seen.has(name.toLowerCase())) throw new Error(`duplicate gate ${name}`);
    seen.add(name.toLowerCase());
    if (!Number.isInteger(gate?.exitCode)) throw new Error(`invalid gate ${name}: exitCode must be an integer number`);
  }
}
function permissionSkipProblem(gates) {
  for (const gate of gates ?? []) {
    if (gate?.skippedPermission === undefined && !gate?.keyLine?.includes('skipped-permission=')) continue;
    if (gate.name !== 'apptests' || gate.exitCode !== 0 || gate.skippedPermission !== 2 || gate.notVerified ||
        !/^Tests run: [1-9]\d*, Failures: 0, Errors: 0, Skipped: 2; skipped-permission=2; hosted CI binding$/.test(gate.keyLine ?? ''))
      return 'invalid apptests skipped-permission evidence';
  }
  return null;
}
function executedAppResult(app, lanes) {
  if (!app || app.exitCode !== 0 || app.scopeSkip !== undefined || app.notVerified !== undefined ||
      lanes?.apptests?.status === 'scope-skip' || appSkipText(app.command) || appSkipText(app.keyLine)) return false;
  const keyLine = String(app.keyLine ?? '');
  const result = /^Tests run: ([1-9][0-9]*), Failures: 0, Errors: 0, Skipped: ([0-9]+)(; skipped-permission=2; hosted CI binding| \(Screen Recording not granted, issue683\); hosted group skipped \(OWNER_GATES_HOSTED=0; hosted CI binding\))?$/.exec(keyLine);
  return Boolean(result && BigInt(result[1]) > BigInt(result[2]));
}
const appSkipText = value => /\bapptests\s*[=:]\s*(?:skip(?:ped)?|pending|not run|n\/a)\b|\bApp(?:Tests| tests| lane)\s+(?:(?:was|were)\s+)?(?:(?:not\s+)?run|skip(?:ped)?)\b|\bskip(?:ped)?\s*\(\s*no App-facing change/i.test(String(value ?? ''));
function appEvidenceDecision(worktree, base, head, gates, lanes, historical = false) {
  const app = gates?.filter(g => g?.name === 'apptests');
  if (app?.length > 1) throw new Error('duplicate gate apptests');
  const [appGate] = app ?? [];
  if (!appGate) return; // The mandatory-gate verdict reports the missing entry.
  const files = base && head ? listDiffPaths(worktree, base, head) : null;
  const decision = files?.length ? appFacingAtCommits({ worktree, mergeBase: base, head, paths: files }) :
    { mustRun: true, reason: files === null ? 'cannot list the pinned diff' : 'empty range' };
  if (!decision.mustRun) return;
  const range = `${base || '(missing base)'}..${head || '(missing head)'}`;
  const reason = decision.reason;
  if (appGate.scopeSkip !== undefined || lanes?.apptests?.status === 'scope-skip' || appSkipText(appGate.command) || appSkipText(appGate.keyLine))
    throw new Error(`App scope skip refused: apptests ${range}: ${reason}; executed App result required`);
  if (appGate.exitCode !== 0) return; // The mandatory-gate verdict handles failures and exit 70.
  if (historical && files?.length && appGate.exitCode === 0) return;
  if (!executedAppResult(appGate, lanes))
    throw new Error(`App result refused: apptests ${range}: ${reason}; positive test count with zero failures and errors required`);
}
function privacyHits(body) {
  return [
    ['/Users/', /\/Users\//], ['/private/', /\/private\//], ['/var/folders/', /\/var\/folders\//],
    ['secret-like string', /(?:gh[pousr]_[A-Za-z0-9_]{20,}|sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----|(?:api[_-]?key|secret|token|password)\s*[:=]\s*["']?[A-Za-z0-9+/_=-]{12,})/i],
  ].filter(([, re]) => re.test(body)).map(([label]) => label);
}
function render(d) {
  const sha7 = d.head.slice(0, 7);
  const gates = d.gates.map(g => g.disposition && g.attempts?.length === 2
    ? `- \`${g.command}\` → exit ${g.exitCode} (attempt 1, ${g.attempts[0].log}: ${(g.attempts[0].tests ?? []).map(t => t.name).join('; ')}); rerun of ${(g.attempts[1].files ?? []).join(', ')} exit ${g.attempts[1].exitCode} (${g.attempts[1].log}); FLAKY, reviewed disposition: issue #${g.disposition.issue}, author ${g.disposition.author}, owner ${g.disposition.owner}, reviewed by ${g.disposition.reviewedBy} (${g.disposition.reviewRef}), expires ${g.disposition.expires}; not a pass`
    : g.reusedFrom
    ? `- \`${g.name}\` → reused from ${g.reusedFrom}; ${g.keyLine || 'prior green result'}`
    : g.scopeSkip ? `- \`${g.name}\` → n/a: ${g.scopeSkip}`
    : `- \`${g.command}\` → exit ${g.exitCode}; ${g.keyLine || 'no decisive line recorded'}`).join('\n');
  // #898: the tdd-separation lane line (report-only until gate-policy.mjs TDD_SEPARATION_MODE says mandatory).
  const separation = d.tddSeparation ? `\n\n#### RED separation\n${summaryLine(d.tddSeparation)}${(d.tddSeparation.receipts ?? []).filter(e => e.status !== 'held').map(e => `\n- ${e.id}: ${e.status}${e.waiver ? ` (${e.waiver})` : ''}; ${e.problems.join('; ')}`).join('')}${(d.tddSeparation.outside ?? []).map(o => `\n- commit ${o.commit.slice(0, 7)} outside any RED window${o.waiver ? ` (${o.waiver})` : ''}: ${o.paths.join(', ')}`).join('')}${(d.tddSeparation.exceptions ?? []).map(e => `\n- exception ${e.kind} ${e.commit.slice(0, 7)}: ${e.note ?? e.subject}`).join('')}` : '';
  const rows = d.byType.map(x => `| ${x.behavior} | ${x.expected} | ${x.actual} | ${x.result} |`).join('\n');
  const shots = d.screenshots?.length ? `\n\n#### 截图（仅 UI 修改）\n| 状态 | 修复前（base \`${d.base?.slice(0, 7)}\`） | 修复后（head \`${sha7}\`） | 机器 |\n|---|---|---|---|\n${d.screenshots.map(s => `| ${s.state} | ${s.before} | ${s.after} | ${s.machine} |`).join('\n')}` : '';
  return `<!-- mado-verify issue=${d.issue} task=${d.task} head=${d.head} -->\n### mado-verify：#${d.issue} · \`${d.task}\` · \`${d.branch}\` @ \`${sha7}\`\n\n${d.mainTip && d.mergeBase ? `范围：mainTip=\`${d.mainTip}\` mergeBase=\`${d.mergeBase}\` head=\`${d.head}\` (base=mergeBase)\n` : ''}工具链：${d.toolchain || 'NOT VERIFIED'}；机器：${d.machine || 'NOT VERIFIED'}；沙盒模式（Codex）：${d.sandbox || 'n/a'}${d.link ? '\nGitHub CI remains binding on the new head; the reused local lanes were not executed there.' : ''}\n\n#### 门禁\n${gates}${separation}\n\n#### 测试完整性\n${d.integrity}\n\n#### 按类型加跑\n| 行为（brief / 账簿行） | 预期 | 实际 | 结果 |\n|---|---|---|---|\n${rows}${shots}\n\n#### NOT VERIFIED\n${d.notVerified.map(x => `- ${x}`).join('\n')}\n`;
}
function head() { const r = spawnSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }); if (r.status) throw new Error('not a git repo'); return r.stdout.trim(); }
// Pinned to the canonical repository name (renamed from anzchy/picsee; GitHub redirects the old name). No network lookup:
// implementer panes may have no network, so the delegator opens the comment by hand.
export const COMMENT_REPO = 'anzchy/mado';
const commentPattern = issue => new RegExp(`^https://github\\.com/${COMMENT_REPO.replace('/', '\\/')}/issues/${issue}#issuecomment-\\d+$`);
// Manual acceptance check the delegator runs before audit and before merge (no Stop hook since 2026-11-14).
function check(args) {
  const usage = 'usage: evidence.mjs check --head <sha> --issue <n> [--worktree <wt>] [--accept-waiver <id>@<sha256>]… [--accept-replay <receipt>@<sha256>]… [--legacy-worktree]';
  let want, issue, worktree = process.cwd(), legacyWorktree = false;
  const acceptedWaivers = [], acceptedReplays = [];
  while (args.length) {
    // #901: a task dispatched before #901 into a pane home finishes there; the delegator says so with this flag.
    if (args[0] === '--legacy-worktree') { args.shift(); legacyWorktree = true; continue; }
    const flag = args.shift(), value = args.shift();
    if (flag === '--head' && value && !want) want = value;
    else if (flag === '--issue' && value && issue === undefined) issue = value;
    else if (flag === '--worktree' && value) worktree = value;
    else if (flag === '--accept-waiver' && value) acceptedWaivers.push(value);
    else if (flag === '--accept-replay' && value) acceptedReplays.push(value);
    else throw new Error(usage);
  }
  if (!want || !/^[0-9a-f]{7,40}$/i.test(want) || !issue || !/^[1-9]\d*$/.test(issue)) throw new Error(usage);
  const git = (...a) => { const r = spawnSync('git', a, { cwd: worktree, encoding: 'utf8' }); return r.status === 0 ? r.stdout.trim() : null; };
  const current = git('rev-parse', 'HEAD');
  if (!current) throw new Error(`not a git worktree: ${worktree}`);
  const named = git('rev-parse', '--verify', '--quiet', `${want}^{commit}`);
  if (!named) throw new Error(`--head ${want} is not a commit in ${worktree}`);
  // At the head, the record must describe this exact tree. After a rebase (or a reused pane worktree) HEAD has moved on;
  // the audited head's record is still checked, and rebase-verify.sh `CODE same` links it to the PR head.
  if (named === current && git('status', '--porcelain', '--untracked-files=no'))
    throw new Error('worktree has tracked changes; the record covers a commit, not a dirty tree');
  const top = git('rev-parse', '--show-toplevel');
  const file = path.join(top, '.build/mado-verify', `${named}.json`);
  let record;
  try { record = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { throw new Error(`no mado-verify record for ${named} (expected .build/mado-verify/${named}.json)`); }
  validateGateList(record.gates);
  if (named === current) console.log(`case=at-head worktree HEAD is ${named}; clean-tree check applied`);
  else console.log(`case=head-moved worktree HEAD ${current} is not ${named}; record checked for ${named}, clean-tree check not applied (link the PR head with rebase-verify.sh CODE same)`);
  if (record.head !== named) throw new Error(`record head ${record.head} differs from ${named}`);
  if (!Number.isSafeInteger(record.issue) || record.issue < 1) throw new Error('record has no valid issue');
  if (record.issue !== Number(issue)) throw new Error(`record is for issue #${record.issue}, not #${issue}`);
  if (typeof record.commentUrl !== 'string' || !commentPattern(record.issue).test(record.commentUrl)) throw new Error(`record commentUrl is missing or not an evidence comment on ${COMMENT_REPO} issue #${record.issue}`);
  // #901: one task, one worktree. The record names the worktree it was written in; a pane home never carries task evidence.
  const topReal = fs.realpathSync(top);
  const worktreeWarnings = [];
  if (record.worktree === undefined) worktreeWarnings.push('WARNING worktree: the record has no worktree path (written before #901)');
  else if (typeof record.worktree !== 'string' || (fs.existsSync(record.worktree) ? fs.realpathSync(record.worktree) : record.worktree) !== topReal)
    throw new Error(`record was written in ${record.worktree}, not in ${topReal}; check the record in the task worktree that wrote it`);
  const paneHome = paneHomeReason(topReal);
  if (paneHome && !legacyWorktree)
    throw new Error(`${paneHome}; task evidence belongs to the task worktree picsee-wt/${record.issue}-<slug>. A task dispatched before #901 that still runs in its pane home: pass --legacy-worktree`);
  if (paneHome) worktreeWarnings.push(`WARNING worktree ${paneHome}; accepted with --legacy-worktree for a task dispatched before #901`);
  const decideApp = () => appEvidenceDecision(top, record.base, named, record.gates, record.lanes,
    !record.mainTip && !record.mergeBase && !record.link && !headHasRangeModule(top, named));
  const nodeClaim = record.gates?.find(g => g?.name === 'node');
  const deferAppDecision = Boolean(nodeClaim?.scopeSkip || nodeClaim?.disposition);
  if (!deferAppDecision) decideApp();
  if (record.link) verifyLinkedRecord(top, record);
  else if (record.gates?.some(g => g.reusedFrom !== undefined) ||
           Object.values(record.lanes || {}).some(lane => lane.status === 'reused') || record.ciBinding)
    throw new Error('reused lanes require a verified linked record');
  // Records written before #1210 have no pin and retain their historical check path (D03 handles their skip policy).
  const pinFields = ['mainTip', 'mergeBase'];
  if (pinFields.some(key => record[key] !== undefined)) {
    if (pinFields.some(key => record[key] === undefined) || record.base !== record.mergeBase) throw new Error('incomplete pinned verification range');
    validateVerificationRange({ worktree, mainTip: record.mainTip, mergeBase: record.mergeBase, head: named });
  } else if (!record.link && headHasRangeModule(worktree, named)) throw new Error('pinned verification range missing for new head');
  // #892: a node scope skip (implementer run) and a flake disposition are judged against the record's base..head diff.
  const node = Array.isArray(record.gates) ? record.gates.find(g => g?.name === 'node') : undefined;
  const diffFiles = typeof record.base === 'string' && /^[0-9a-f]{7,40}$/i.test(record.base) ? listDiffPaths(worktree, record.base, named) : null;
  if (node?.scopeSkip || node?.disposition) {
    // #892 fix1: NUL-delimited raw paths (gate-policy.mjs listDiffPaths), not Git's quoted display form.
    const files = diffFiles;
    const what = node.scopeSkip ? 'node scope skip' : 'node flake disposition';
    if (files === null) throw new Error(`${what}: cannot list the diff ${record.base}..${named}`);
    // #892 fix1 WI-4: only an implementer run (owner-gates.sh --role implementer, written to the record) may skip node.
    if (node.scopeSkip && record.role !== 'implementer')
      throw new Error(`node scope skip refused: the record role is ${JSON.stringify(record.role ?? null)}, not implementer; only an owner-gates.sh --role implementer run skips node`);
    if (node.scopeSkip && nodeLaneRequired(files))
      throw new Error('node scope skip refused: the diff is empty or touches scripts/, .agents/, .github/ or .claude/, so the node lane must run');
    for (const t of node.disposition?.tests ?? [])
      if (t && typeof t.file === 'string' && typeof t.name === 'string' && failingTestInDiff(t, files))
        throw new Error(`node flake disposition for "${t.name}" (${t.file}) is in the diff; an in-diff failure never gets a rerun or a disposition`);
    // #892 fix1 WI-3: a delegator summary reference is opened here; it must exist and name this head. A comment URL cannot
    // be fetched offline: the WARNING below prints it for the delegator to open.
    const ref = node.disposition?.reviewRef;
    if (reviewRefKind(ref) === 'path') {
      const file = path.join(os.homedir(), ref.slice(2));
      let stat;
      try { stat = fs.lstatSync(file); } catch { throw new Error(`node flake disposition reviewRef ${ref} does not exist`); }
      if (!stat.isFile()) throw new Error(`node flake disposition reviewRef ${ref} is not a regular file (no symlinks)`);
      // review H1: the reviewer's own marker line, never written by owner-gates, binds the note to this head and reviewer.
      const marker = `flake-review: head=${named} reviewedBy=${node.disposition.reviewedBy}`;
      if (!fs.readFileSync(file, 'utf8').split('\n').some(line => line.trimEnd() === marker))
        throw new Error(`node flake disposition reviewRef ${ref} has no line "${marker}"`);
    }
  }
  if (deferAppDecision) decideApp();
  // #898: recompute the tdd-separation lane on the record's range (via the old range for a linked record) and compare.
  const sepFiles = diffFiles;
  const sepRequired = sepFiles === null ? true : tddSeparationRequired(sepFiles);
  let recomputed;
  if (sepRequired || record.tddSeparation !== undefined) {
    try {
      recomputed = evaluateSeparation({ worktree, base: record.base, head: named, issue: Number(issue), acceptedWaivers, acceptedReplays,
        rebasedFrom: record.link ? { base: record.link.oldBase, head: record.link.oldHead } : undefined });
    } catch (error) { recomputed = { lane: 'tdd-separation', verdict: 'error', reason: error.message }; }
  }
  const separation = tddSeparationFindings({ stored: record.tddSeparation, recomputed, required: sepRequired, mode: TDD_SEPARATION_MODE });
  if (separation.problems.length) throw new Error(`tdd-separation refused: ${separation.problems.join('; ')}`);
  const verdict = gateVerdict(record.gates, { requireSourceScans: sourceScansRequired(diffFiles, record) });
  const skipProblem = permissionSkipProblem(record.gates);
  if (skipProblem) throw new Error(skipProblem);
  if (!verdict.complete) throw new Error(`record gates incomplete: ${verdict.problems.join(', ')}`);
  console.log(`OK head=${named} issue=${record.issue} comment=${record.commentUrl}`);
  for (const warning of worktreeWarnings) console.log(warning);
  for (const gate of flakyGates(record.gates)) {
    const d = gate.disposition;
    console.log(`WARNING node FLAKY: ${d.tests.map(t => `${t.name} (${t.file})`).join('; ')} failed attempt 1 (${gate.attempts[0].log}), passed its one serial rerun; disposition issue #${d.issue} author ${d.author} owner ${d.owner} reviewed by ${d.reviewedBy} (${d.reviewRef}) expires ${d.expires}`);
  }
  for (const warning of separation.warnings) console.log(`WARNING tdd-separation (${TDD_SEPARATION_MODE}): ${warning}`);
  for (const gate of notVerifiedGates(record.gates)) console.log(`WARNING ${gate.name} NOT VERIFIED: ${gate.notVerified} (exit ${gate.exitCode}); the delegator's owner-gates run is binding for the retained App group, hosted CI binding for the hosted group`);
}
try {
  if (mode === 'check') { check(process.argv.slice(3)); process.exit(0); }
  if (!['render', 'post', 'record'].includes(mode) || !input) throw new Error('usage: evidence.mjs render|post|record input.json | check --head <sha> --issue <n> [--worktree <wt>]');
  const d = JSON.parse(fs.readFileSync(input, 'utf8'));
  if (!/^[0-9a-f]{40}$/.test(d.head) || !Number.isSafeInteger(d.issue) || d.issue < 1 || !Array.isArray(d.gates) || !Array.isArray(d.byType) || !Array.isArray(d.notVerified)) throw new Error('invalid evidence fields');
  validateGateList(d.gates);
  if (d.head !== head()) throw new Error('evidence head does not match current HEAD');
  // #892 fix1 WI-4: the owner-gates role from the summary's role= line.
  if (d.tddSeparation !== undefined && (d.tddSeparation === null || typeof d.tddSeparation !== 'object' || d.tddSeparation.lane !== 'tdd-separation')) throw new Error('tddSeparation must be the tdd-separation lane JSON (owner-gates <prefix>-tdd-separation.json)');
  if (d.role !== undefined && d.role !== 'implementer' && d.role !== 'delegator') throw new Error(`evidence role must be implementer or delegator (the summary's role= line), got ${JSON.stringify(d.role)}`);
  const skipProblem = permissionSkipProblem(d.gates);
  if (skipProblem) throw new Error(skipProblem);
  if (d.mainTip !== undefined || d.mergeBase !== undefined) {
    if (!d.mainTip || !d.mergeBase || (d.base !== undefined && d.base !== d.mergeBase)) throw new Error('incomplete pinned verification range');
    validateVerificationRange({ worktree: process.cwd(), mainTip: d.mainTip, mergeBase: d.mergeBase, head: d.head });
  }
  const historical = !d.link && !d.mainTip && !d.mergeBase && !headHasRangeModule(process.cwd(), d.head);
  if (!d.link && !d.mainTip && !d.mergeBase && !historical)
    throw new Error('ordinary record requires pinned mainTip and mergeBase from this verification round');
  const appBase = d.link ? d.link.newBase : d.mergeBase || (historical ? spawnSync('git', ['merge-base', 'origin/main', d.head], { cwd: process.cwd(), env: gitEnv(), encoding: 'utf8' }).stdout?.trim() : undefined);
  appEvidenceDecision(process.cwd(), appBase, d.head, d.gates, undefined, historical);
  if (d.link) {
    if (d.head !== d.link.newHead || d.base !== d.link.newBase) throw new Error('linked record head/base mismatch');
    const decision = evaluateReuse(process.cwd(), d.link.oldBase, d.link.newBase, d.link.oldHead, d.link.newHead);
    if (!decision.reuse) throw new Error(`linked reuse refused: ${decision.reason}`);
    linkedLanes(d.gates, d.link.oldHead, decision.original);
  } else if (d.gates.some(g => g.reusedFrom !== undefined)) throw new Error('reused gate requires a verified link');
  const body = render(d), hits = privacyHits(body);
  if (hits.length) throw new Error(`privacy scan refused: ${hits.join(', ')}`);
  if (mode === 'render') process.stdout.write(body);
  if (mode === 'post') {
    const temp = path.join(process.cwd(), '.build/mado-verify', `${d.head}.md`);
    fs.mkdirSync(path.dirname(temp), { recursive: true }); fs.writeFileSync(temp, body);
    const r = spawnSync('gh', ['issue', 'comment', String(d.issue), '--body-file', temp], { encoding: 'utf8' });
    if (r.status) throw new Error(r.stderr.trim() || 'gh comment failed');
    process.stdout.write(r.stdout);
  }
  if (mode === 'record') {
    if (!commentPattern(d.issue).test(d.commentUrl || '')) throw new Error(`record requires an evidence comment URL https://github.com/${COMMENT_REPO}/issues/${d.issue}#issuecomment-<id>`);
    const verdict = gateVerdict(d.gates);
    const target = path.join(process.cwd(), '.build/mado-verify', `${d.head}.json`);
    if (!verdict.complete && fs.existsSync(target)) {
      let prior;
      try { prior = JSON.parse(fs.readFileSync(target, 'utf8')); } catch { /* An unreadable prior record cannot claim completion. */ }
      if (prior?.head === d.head && prior.complete === true)
        throw new Error(`incomplete gates cannot replace existing complete record: ${target}`);
    }
    fs.mkdirSync(path.dirname(target), { recursive: true });
    const cwd = process.cwd();
    let base, fingerprints, link, lanes;
    if (d.link) {
      link = d.link;
      if (d.head !== link.newHead || d.base !== link.newBase) throw new Error('linked record head/base mismatch');
      const decision = evaluateReuse(cwd, link.oldBase, link.newBase, link.oldHead, link.newHead);
      if (!decision.reuse) throw new Error(`linked reuse refused: ${decision.reason}`);
      if (!verdict.complete) throw new Error(`linked gates incomplete: ${verdict.problems.join(', ')}`);
      base = link.newBase;
      fingerprints = decision.fingerprints;
      lanes = linkedLanes(d.gates, link.oldHead, decision.original);
    } else {
      if (d.gates.some(g => g.reusedFrom !== undefined)) throw new Error('reused gate requires a verified link');
      if (!d.mainTip || !d.mergeBase) {
        if (headHasRangeModule(cwd, d.head)) throw new Error('ordinary record requires pinned mainTip and mergeBase from this verification round');
        // Only a repository whose audited head predates the new module may write the historical record shape.
        base = spawnSync('git', ['merge-base', 'origin/main', d.head], { cwd, encoding: 'utf8' }).stdout.trim();
        if (!/^[0-9a-f]{40}$/.test(base)) throw new Error('historical record cannot resolve its base');
      } else {
        const range = validateVerificationRange({ worktree: cwd, mainTip: d.mainTip, mergeBase: d.mergeBase, head: d.head });
        if (d.base !== undefined && d.base !== range.base) throw new Error('evidence base differs from pinned mergeBase');
        base = range.base;
      }
      fingerprints = directFingerprints(cwd, d.head);
      lanes = Object.fromEntries(d.gates.map(g => [g.name, { status: g.notVerified ? 'not-verified' : g.disposition ? 'flaky-disposition' : g.scopeSkip ? 'scope-skip' : g.skippedPermission === 2 ? 'skipped-permission' : 'executed' }]));
    }
    // #901: the worktree the record was written in; check refuses it elsewhere and in a pane home.
    const top = spawnSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8' }).stdout.trim();
    const record = { head: d.head, base, ...(!link ? { mainTip: d.mainTip, mergeBase: d.mergeBase } : {}), worktree: fs.realpathSync(top || cwd), ...(d.role ? { role: d.role } : {}), fingerprints, link, lanes,
      ...(link ? { ciBinding: 'required-new-head' } : {}), ...(d.tddSeparation ? { tddSeparation: d.tddSeparation } : {}), gates: d.gates, complete: verdict.complete,
      problems: verdict.problems, commentUrl: d.commentUrl, issue: d.issue, recordedAt: new Date().toISOString() };
    if (link) verifyLinkedRecord(cwd, record);
    fs.writeFileSync(target, JSON.stringify(record, null, 2) + '\n');
    console.log(target);
  }
} catch (error) { console.error(error.message); process.exitCode = 1; }
