// #1170 (#1145): the shared dispatch-audit.sh fixtures of the dispatch-audit test family, moved unchanged from
// dispatch-audit.test.mjs. The family: dispatch-audit.test.mjs (#930, #1019 T), dispatch-audit-freshness.test.mjs
// (#1019 fix1, #1029), dispatch-audit-adopt.test.mjs (#1020 adopt) and dispatch-audit-fallback.test.mjs (#1046, #1149).
// Each part runs as its own process and builds its own repository fixture.
// split-test-families.test.mjs keeps this module the only definition and free of test registrations.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { createDispatch930RepoFixture } from './fixtures/dispatch-repo.mjs';

// #930 item 3: an audit or confirm round goes to BOTH auditors through one helper, which records each auditor's
// acknowledgment (its agent reached `working` on a prompt naming the head) bound to the head, and reports done only
// when both acknowledged (retro 2026-11-27..29: a confirm request went to one auditor only). gpt-auditor goes through
// start-fresh-codex.sh (/new, the #804 path); opus-auditor is cleared with /clear and must show Context 0% first.
export const here = path.dirname(fileURLToPath(import.meta.url));
export const helper = path.join(here, 'dispatch-audit.sh');
export const freshDir = path.join(here, 'fixtures/fresh-codex');
export const fakeDir = path.join(here, 'fixtures/dispatch-audit');
export const env0 = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_')));
Object.assign(env0, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
export let gitLaunches = 0;
export const git = (cwd, ...args) => {
  gitLaunches++;
  const r = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...args], { cwd, env: env0, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
};
export const assertObjectAbsent = (cwd, oid) => {
  const r = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', 'cat-file', '-e', `${oid}^{commit}`],
    { cwd, env: env0, encoding: 'utf8' });
  assert.equal(r.error, undefined, `git cat-file failed to launch: ${r.error}`);
  assert.equal(r.signal, null, `git cat-file was signalled: ${r.signal}`);
  // Git reports a missing peeled revision as 128 with this exact diagnostic.
  if (r.status === 128) {
    assert.equal(r.stderr, `fatal: Not a valid object name ${oid}^{commit}\n`);
    return;
  }
  assert.equal(r.status, 1, `Git object ${oid} unexpectedly exists in ${cwd}: ${r.stderr}`);
  assert.equal(r.stderr, '', `git cat-file failed for a reason other than object absence: ${r.stderr}`);
};
export const repoFixture = createDispatch930RepoFixture(git);
test.after(() => repoFixture.cleanup());
// #1133: one read-only herdr fake for the tests that replace `herdr agent list` (R8, R12). A script written per test pays
// the macOS first-exec assessment (0.5 to 1 s each, #891) on its first run; this one pays it once per file. Each test
// links it from its own bin directory and keeps its own input file (MADO_FIXTURE_AGENT_LIST_FILE). The script and its
// directory are read-only, so a test that writes through its link or beside it fails instead of changing what the next
// test runs.
export const listFakeDir = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i930-list-fake-'));
export const listFake = path.join(listFakeDir, 'herdr');
fs.writeFileSync(listFake, '#!/bin/bash\ncat "$MADO_FIXTURE_AGENT_LIST_FILE"\n', { mode: 0o555 });
fs.chmodSync(listFakeDir, 0o555);
// Registered before the removal below: node:test runs file-level after hooks in registration order.
test.after(() => fs.chmodSync(listFakeDir, 0o700));
test.after(() => fs.rmSync(listFakeDir, { recursive: true, force: true }));

export function specialParentScenario(t, parent) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i930-special-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const home = path.join(dir, 'opus-imple-9');
  const wt = path.join(dir, parent, '930-demo');
  const { head } = repoFixture.create(home, wt);
  return { dir, wt, head };
}

export function scenario(t, { gpt = { dialog: true }, opus = {}, opusStatus = 'idle' } = {}) {
  if (arguments[1]?.wtParent) return specialParentScenario(t, arguments[1].wtParent);
  const setupGitStart = gitLaunches;
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i930-da-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  // #891: link the checked-in fake (mode 100755); a fresh copy pays the macOS first-exec assessment.
  fs.symlinkSync(path.join(fakeDir, 'fake-herdr.cjs'), path.join(bin, 'herdr'));
  // The implementer's task worktree, on its branch at the audited head.
  const home = path.join(dir, 'opus-imple-9');
  const wt = path.join(dir, '930-demo');
  const { head } = repoFixture.create(home, wt);
  const auditorWt = path.join(dir, 'gpt-auditor');
  fs.mkdirSync(auditorWt);
  const herdrDir = path.join(dir, 'herdr');
  for (const name of ['delegator', 'gpt-auditor', 'opus-auditor']) fs.mkdirSync(path.join(herdrDir, name), { recursive: true });
  const request = name => {
    const file = path.join(herdrDir, 'delegator', `i930-r1-request-${name}.md`);
    fs.writeFileSync(file, `Audit #930 at head ${head}. Report: ${path.join(herdrDir, name, 'i930-r1.md')}\n`);
    return file;
  };
  const gptState = path.join(dir, 'gpt-state.json');
  const opusState = path.join(dir, 'opus-state.json');
  fs.writeFileSync(gptState, JSON.stringify({ phase: 'old', name: 'gpt-auditor', status: 'idle', cwd: auditorWt, reads: 0, prompts: 0, events: [] }));
  fs.writeFileSync(opusState, JSON.stringify({ phase: 'old', name: 'opus-auditor', status: opusStatus, cwd: auditorWt, prompts: 0, events: [] }));
  const records = path.join(dir, 'records');
  const config = path.join(dir, 'codex-config.toml');
  fs.writeFileSync(config, `[sandbox_workspace_write]\nwritable_roots = [\n  "${herdrDir}",\n]\n`);
  const env = { ...env0, PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_SCENARIO: JSON.stringify(gpt), MADO_FIXTURE_STATE: gptState,
    MADO_FIXTURE_DIR: freshDir, MADO_FIXTURE_OPUS: JSON.stringify(opus), MADO_FIXTURE_OPUS_STATE: opusState, MADO_FIXTURE_CODEX_NAME: 'gpt-auditor',
    MADO_FRESH_START_SECS: '0.8', MADO_FRESH_CONFIRM_SECS: '0.25', MADO_FRESH_POLL_SECS: '0.02',
    MADO_DISPATCH_START_SECS: '0.8', MADO_DISPATCH_CONFIRM_SECS: '0.25', MADO_DISPATCH_POLL_SECS: '0.02', MADO_CODEX_CONFIG: config };
  const base = () => ['i930-r1', '--worktree', wt, '--branch', 'task/930-demo', '--head', head,
    '--gpt-pane', 'w1:p5', '--gpt-cwd', auditorWt, '--gpt-request', request('gpt-auditor'), '--gpt-report', path.join(herdrDir, 'gpt-auditor', 'i930-r1.md'),
    '--opus-pane', 'w1:p6', '--opus-request', request('opus-auditor'), '--opus-report', path.join(herdrDir, 'opus-auditor', 'i930-r1.md'),
    '--record-dir', records];
  const run = (...extra) => spawnSync('/bin/bash', [helper, ...base(), ...extra], { env, encoding: 'utf8', timeout: 20000 });
  const runArgs = args => spawnSync('/bin/bash', [helper, ...args], { env, encoding: 'utf8', timeout: 20000 });
  const gptS = () => JSON.parse(fs.readFileSync(gptState, 'utf8'));
  const opusS = () => JSON.parse(fs.readFileSync(opusState, 'utf8'));
  const record = () => JSON.parse(fs.readFileSync(path.join(records, 'i930-r1-dispatch.json'), 'utf8'));
  const setGpt = value => { env.MADO_FIXTURE_SCENARIO = JSON.stringify(value); const s = gptS(); Object.assign(s, { phase: 'old', status: 'idle' }); fs.writeFileSync(gptState, JSON.stringify(s)); };
  const setOpus = (value, status = 'idle') => { env.MADO_FIXTURE_OPUS = JSON.stringify(value); const s = opusS(); Object.assign(s, { phase: 'old', status }); fs.writeFileSync(opusState, JSON.stringify(s)); };
  return { dir, wt, head, home, herdrDir, auditorWt, records, run, runArgs, base, gptS, opusS, record, setGpt, setOpus, env, setupGitLaunches: gitLaunches - setupGitStart };
}
export const untouched = s => {
  assert.equal(s.gptS().prompts, 0);
  assert.deepEqual(s.gptS().events, []);
  assert.deepEqual(s.opusS().events, []);
};

// #1019 (owner 2026-12-05 「dispatch-audit.sh 还是要修复下」): after /clear the live opus-auditor HUD read
// `[Sonnet 5.5] │ opus-auditor git:(HEAD*)` with no `Context N%`, so the Context 0% wait never ended and nothing was sent
// although the session was clear. The /clear gate now waits at most min(MADO_DISPATCH_CLEAR_SECS (default 10),
// MADO_DISPATCH_START_SECS) for: Context 0%, or, when the HUD shows no Context, an empty input box (listen-notify.py's
// classifier, dim suggestion = empty) with the agent idle or done. A HUD showing Context above 0% is never accepted.
// These tests send opus-auditor only: a record with gpt-auditor already acknowledged for the head, then --only opus.
// #1019 fix1 (L1): both /clear timeout reasons name the bound and the variables that set it.
export const BOUND_NOTE = '(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS)';
export const contextReason = bound => `/clear did not reach Context 0% on w1:p6 within ${bound}s ${BOUND_NOTE}; no prompt sent`;
export const CONTEXT_PREFIX = '/clear did not reach Context 0% on w1:p6';
export const seedGptAcked = s => {
  fs.mkdirSync(s.records, { recursive: true });
  fs.writeFileSync(path.join(s.records, 'i930-r1-dispatch.json'), JSON.stringify({ task: 'i930-r1', head: s.head,
    auditors: { 'gpt-auditor': { head: s.head, acked: true, acked_at: '2026-12-05T00:00:00Z' } } }));
};
export const opusOnly = (t, opus, env = {}) => {
  const s = scenario(t, { opus });
  seedGptAcked(s);
  Object.assign(s.env, env);
  const started = performance.now();
  const r = s.run('--only', 'opus');
  return { s, r, ms: performance.now() - started, opus: s.opusS(), rec: s.record() };
};
export const opusReason = r => (/^NOT DONE i930-r1: opus-auditor not acknowledged \((.*)\)$/m.exec(r.stderr) || [])[1];
export const assertOpusAcked = ({ s, r, opus, rec }, label = '') => {
  assert.equal(r.status, 0, `${label}\n${r.stderr}${r.stdout}`);
  assert.match(r.stdout, new RegExp(`^dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged$`, 'm'), label);
  assert.equal(opus.prompts, 1, label);
  assert.equal(rec.auditors['opus-auditor'].acked, true, label);
  assert.equal(rec.auditors['opus-auditor'].reason, undefined, label);
};
export const assertOpusRefused = ({ r, opus, rec }, label = '') => {
  assert.equal(r.status, 1, `${label}\n${r.stderr}${r.stdout}`);
  assert.equal(r.signal, null, label);
  assert.equal(opus.prompts, 0, `${label}: a prompt was sent into a session not shown clear`);
  assert.ok(!opus.events.some(e => e.startsWith('agent prompt')), label);
  assert.equal(rec.auditors['opus-auditor'].acked, false, label);
  const reason = opusReason(r);
  assert.ok(reason, `${label}: no NOT DONE line for opus-auditor\n${r.stderr}`);
  assert.equal(rec.auditors['opus-auditor'].reason, reason, label);
  return reason;
};

// ---------------------------------------------------------------------------------------------------------------
// #1019 fix round 1 (i1019-audit1-agy1 F1 High, M4, M3, L1). With no Context in the HUD, an empty box and an idle agent
// are also what the pane shows BEFORE /clear (the audit's stale first read, or a dropped /clear), so they prove nothing.
// The gate now needs affirmative evidence: the screen changed from the one read before /clear, Claude's banner is on
// screen with no conversation row between it and the box, and two polls in a row agree. One hard deadline,
// min(CLEAR, START), bounds the whole wait: every herdr call and every sleep is clamped to what is left.
export const B = bound => String(bound);
export const noContextReason = bound => new RegExp(`^/clear was not confirmed on w1:p6 \\(no Context in the HUD; .*\\) within ${B(bound).replace('.', '\\.')}s `
  + `\\(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\\); no prompt sent$`);
export const within = (run, bound, label = '') => assert.ok(run.ms < 1000 * bound + 2500, `${label}: took ${Math.round(run.ms)} ms for a ${bound}s bound`);
export const refusedNoContext = (run, bound, label, ...words) => {
  const reason = assertOpusRefused(run, label);
  assert.match(reason, noContextReason(bound), label);
  for (const word of words) assert.ok(reason.includes(word), `${label}: ${reason} lacks ${word}`);
  within(run, bound, label);
  return reason;
};

// #1230 (shared here by #1232 with dispatch-audit-freshness.test.mjs): a refusal reason from the /clear wait is what
// the helper saw, so a screen read (and, without Context in the HUD, the agent status) must finish inside the bound. A refusal waits its whole bound, so the case first runs with its
// short one. A slow runner can finish no read in that time, and the helper then rightly says so ("no screen read
// finished", or "agent no status"); `refusedAfterRead` returns the run and the bound the reason must name.
// When it does, the case runs once more with READ_RETRY seconds, a bound a read fits in, and that run is the one
// asserted. A fast runner keeps the short bound and its run time; only a read that did not finish costs the retry.
// T2 tests the deadline itself and keeps its bounds.
export const READ_RETRY = 1.5;
// #1230 fix1: an accepted no-Context /clear needs two polls (two screen reads, two agent lists), and acceptance returns
// at once, so accept cases get 3 s. The wait is min(MADO_DISPATCH_CLEAR_SECS, MADO_DISPATCH_START_SECS) and the
// fixture's START is 0.8 s, so a 3 s bound has to set both.
export const ACCEPT_BOUND = {
  MADO_DISPATCH_CLEAR_SECS: '3',
  MADO_DISPATCH_START_SECS: '3',
};
// `start` runs the case with extra environment (default: opus-auditor only, opusOnly).
export const refusedAfterRead = (t, opus, { env, bound, label, status = null, start = extra => opusOnly(t, opus, { ...env, ...extra }) }) => {
  const run = start({});
  const first = opusReason(run.r);
  if (first !== undefined && (first.includes('(no screen read finished)') || (status !== null && first.includes(', agent no status, ')))) {
    t.diagnostic(`${label}: no read finished within ${bound}s; ran again with ${READ_RETRY}s`);
    const again = start({ MADO_DISPATCH_CLEAR_SECS: String(READ_RETRY), MADO_DISPATCH_START_SECS: String(READ_RETRY) });
    return { run: again, bound: READ_RETRY, reason: assertOpusRefused(again, label) };
  }
  return { run, bound, reason: assertOpusRefused(run, label) };
};

// #1232: refusedNoContext on a run in which a screen read and the agent status finished (see refusedAfterRead).
// Returns the run, the reason and the bound that reason names.
export const refusedNoContextAfterRead = (t, opus, { env, bound, label, words = [] }) => {
  const done = refusedAfterRead(t, opus, { env, bound, label, status: 'any' });
  return { run: done.run, bound: done.bound, reason: refusedNoContext(done.run, done.bound, label, ...words) };
};

// #1020 (owner 2026-12-05 「批准建 --adopt 小票」): when the delegator sent an audit prompt by hand, `dispatch-audit.sh
// adopt` writes the stage-1 record instead of a hand edit: the real time (the moment adopt read the pane), manual: true
// and a mandatory --reason, and acked only for an auditor whose agent herdr shows `working` at that moment. It sends no
// keys and no prompt (one read-only `herdr agent list`). A refusal (exit 2) writes nothing. No option skips the pane read.
export const NO_PANE_ARGS = new Set(['--gpt-pane', '--gpt-cwd', '--opus-pane']);
export const adoptBase = s => {
  const b = s.base();
  const out = ['adopt', b[0]];
  for (let i = 1; i < b.length; i += 2) if (!NO_PANE_ARGS.has(b[i])) out.push(b[i], b[i + 1]);
  return out;
};
export const adoptArgs = (s, { only, reason = 'prompt sent by hand after w1:p5 failed', gptPane, opusPane, extra = [], args } = {}) => [
  ...(args ?? adoptBase(s)), ...(reason === null ? [] : ['--reason', reason]), ...(only ? ['--only', only] : []),
  ...(gptPane ? ['--gpt-pane', gptPane] : []), ...(opusPane ? ['--opus-pane', opusPane] : []), ...extra];
export const adopt = (s, o) => s.runArgs(adoptArgs(s, o));
export const editFake = (s, which, fn) => {
  const file = path.join(s.dir, `${which}-state.json`);
  const st = JSON.parse(fs.readFileSync(file, 'utf8'));
  fn(st);
  fs.writeFileSync(file, JSON.stringify(st));
};
export const setStatus = (s, { gpt, opus }) => {
  if (gpt !== undefined) editFake(s, 'gpt', st => { st.status = gpt; });
  if (opus !== undefined) editFake(s, 'opus', st => { st.status = opus; });
};
export const recordPath = s => path.join(s.records, 'i930-r1-dispatch.json');
export const recState = s => {
  const file = recordPath(s);
  if (!fs.existsSync(file)) return { exists: false };
  return { exists: true, bytes: fs.readFileSync(file, 'utf8'), mtimeMs: fs.statSync(file).mtimeMs };
};
export const fakeMarks = s => ({ gpt: s.gptS().events, gptPrompts: s.gptS().prompts, opus: s.opusS().events, opusPrompts: s.opusS().prompts });
export const reportOf = (s, name) => path.join(s.herdrDir, name, 'i930-r1.md');
export const ISO = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/;
export const secs = iso => Date.parse(iso) / 1000;
export const ADOPT_USAGE = /^usage: dispatch-audit\.sh adopt /m;
export function assertAdoptRefused(s, run, patterns, { usage = false, label = '' } = {}) {
  const before = recState(s);
  const marks = fakeMarks(s);
  const r = run();
  const why = `${label}\nexit ${r.status}\n--- stdout\n${r.stdout}--- stderr\n${r.stderr}`;
  assert.equal(r.status, 2, why);
  assert.match(r.stderr, usage ? ADOPT_USAGE : /^dispatch-audit: refused: /m, why);
  for (const p of [].concat(patterns)) assert.match(r.stderr, p, why);
  assert.doesNotMatch(r.stdout, /^(record|report|adopted|dispatched) /m, why);
  assert.deepEqual(recState(s), before, `${label}: a refusal changed the record`);
  const after = fakeMarks(s);
  assert.deepEqual(after.opus, marks.opus, `${label}: the opus pane was touched`);
  assert.equal(after.opusPrompts, marks.opusPrompts, label);
  assert.equal(after.gptPrompts, marks.gptPrompts, label);
  const added = after.gpt.slice(marks.gpt.length);
  assert.ok(added.length <= 1 && added.every(e => e === 'agent-list'), `${label}: herdr calls ${JSON.stringify(added)}`);
  if (usage) assert.deepEqual(added, [], `${label}: herdr was read before the usage check`);
  return r;
}
export function rng1020(seed) {
  let a = seed;
  return () => {
    a |= 0; a = a + 0x6D2B79F5 | 0;
    let x = Math.imul(a ^ a >>> 15, 1 | a);
    x = x + Math.imul(x ^ x >>> 7, 61 | x) ^ x;
    return ((x ^ x >>> 14) >>> 0) / 4294967296;
  };
}
export const esc1020 = v => v.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

// #1020 WI-2: every refusal exits 2 with `dispatch-audit: refused: <reason>` (or the adopt usage line) and leaves the
// record as it was (absent, or the same bytes and mtime) and the panes untouched (at most one `agent list`).
export const withArg = (s, key, value) => {
  const args = adoptBase(s);
  args[args.indexOf(key) + 1] = value;
  return args;
};
export const REFUSALS_1020 = [
  { name: 'no --reason', run: s => adopt(s, { only: 'gpt', reason: null }), re: [/^dispatch-audit: adopt needs --reason <text>/m], usage: true },
  { name: 'empty --reason value', run: s => adopt(s, { only: 'gpt', reason: '' }), re: [], usage: true },
  { name: 'blank --reason', run: s => adopt(s, { only: 'gpt', reason: '   ' }), re: [/reason/i, /blank|empty/] },
  { name: 'gpt-auditor name lost', prep: s => editFake(s, 'gpt', st => { st.name = 'gpt-x'; }), run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor/] },
  { name: 'gpt-auditor name on two panes', prep: s => { s.env.MADO_FIXTURE_SCENARIO = JSON.stringify({ dialog: true, duplicateName: true }); },
    run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor/, /unique|ambiguous/], seeded: true },
  { name: 'no agent on the given pane', run: s => adopt(s, { only: 'gpt', gptPane: 'w1:p9' }), re: [/w1:p9/] },
  { name: 'gpt-auditor is not a Codex agent', prep: s => { s.env.MADO_FIXTURE_SCENARIO = JSON.stringify({ dialog: true, nonCodex: true }); },
    run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor/, /codex/] },
  { name: 'opus-auditor by name is a Codex agent (adversary gap 3)', prep: s => editFake(s, 'opus', st => { st.agent = 'codex'; }),
    run: s => adopt(s, { only: 'opus' }), re: [/opus-auditor/, /claude/] },
  { name: 'gpt pane given as the Claude pane', run: s => adopt(s, { only: 'gpt', gptPane: 'w1:p6' }), re: [/gpt-auditor/, /codex/] },
  { name: 'opus pane given as the Codex pane', run: s => adopt(s, { only: 'opus', opusPane: 'w1:p5' }), re: [/opus-auditor/, /claude/] },
  { name: 'invalid pane', run: s => adopt(s, { only: 'gpt', gptPane: 'bogus' }), re: [], usage: true },
  { name: 'gpt-auditor idle', status: { gpt: 'idle' }, run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor .*idle/, /not working/], seeded: true },
  { name: 'gpt-auditor done', status: { gpt: 'done' }, run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor .*done/] },
  { name: 'gpt-auditor blocked', status: { gpt: 'blocked' }, run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor .*blocked/] },
  { name: 'gpt-auditor without a status', status: { gpt: null }, run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor .*no status/] },
  { name: 'gpt-auditor unknown (adversary gap 1)', status: { gpt: 'unknown' }, run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor .*unknown/] },
  { name: 'gpt-auditor Working (case matters)', status: { gpt: 'Working' }, run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor .*Working/] },
  { name: 'opus-auditor unknown', status: { opus: 'unknown' }, run: s => adopt(s, { only: 'opus' }), re: [/opus-auditor .*unknown/] },
  { name: 'opus-auditor idle', status: { opus: 'idle' }, run: s => adopt(s, { only: 'opus' }), re: [/opus-auditor .*idle/] },
  { name: 'gpt-auditor already acknowledged', prep: s => { assert.equal(adopt(s, { only: 'gpt' }).status, 1); },
    run: s => adopt(s, { only: 'gpt' }), re: [new RegExp('gpt-auditor already acknowledged i930-r1 at [0-9a-f]{40}')] },
  { name: 'stale gpt-auditor report', prep: s => { const f = reportOf(s, 'gpt-auditor'); fs.writeFileSync(f, 'old\n'); const n = Math.floor(Date.now() / 1000) - 1; fs.utimesSync(f, n, n); },
    run: s => adopt(s, { only: 'gpt' }), re: [/gpt-auditor report .* (is older than|stale)/] },
  { name: 'wrong branch', run: s => s.runArgs(adoptArgs(s, { args: withArg(s, '--branch', 'main'), only: 'gpt' })), re: [/expected main|branch/] },
  { name: 'request without the head', prep: s => fs.writeFileSync(path.join(s.dir, 'other.md'), 'old head\n'),
    run: s => s.runArgs(adoptArgs(s, { args: withArg(s, '--gpt-request', path.join(s.dir, 'other.md')), only: 'gpt' })), re: [/does not name the head/] },
  { name: 'report under /tmp', run: s => s.runArgs(adoptArgs(s, { args: withArg(s, '--gpt-report', '/tmp/mado-i1020-x.md'), only: 'gpt' })), re: [/under \/tmp/] },
  { name: 'report outside the writable roots', prep: s => fs.mkdirSync(path.join(s.dir, 'elsewhere')),
    run: s => s.runArgs(adoptArgs(s, { args: withArg(s, '--gpt-report', path.join(s.dir, 'elsewhere', 'r.md')), only: 'gpt' })), re: [/outside the Codex writable roots/] },
  { name: 'Codex config missing', prep: s => { s.env.MADO_CODEX_CONFIG = path.join(s.dir, 'none.toml'); }, run: s => adopt(s, { only: 'gpt' }), re: [/Codex config .* not readable/] },
];
export const seedPlaceholders = s => {
  fs.mkdirSync(s.records, { recursive: true });
  const ph = { head: s.head, acked: false, reason: 'not dispatched for this head' };
  fs.writeFileSync(recordPath(s), JSON.stringify({ task: 'i930-r1', worktree: s.wt, branch: 'task/930-demo', head: s.head,
    auditors: { 'gpt-auditor': ph, 'opus-auditor': ph }, done: false }, null, 2) + '\n');
};

// i1020-fix1 (gpt M1 / opus M1): --reason reaches stdout, which listen-notify.py and the delegator read line by line.
// Every control character and line separator in it becomes one space, in what is printed and in manual_reason.
export const CONTROLS_1020 = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/g;
export const flat1020 = v => v.replace(CONTROLS_1020, ' ');
export const lines1020 = out => out.split(/\r\n|[\n\r\v\f\u001c-\u001e\u0085\u2028\u2029]/).filter((l, i, a) => i < a.length - 1 || l !== '');

// #1046: gpt-auditor whose fresh session footer wraps over two rows (real capture 2026-12-07) is dispatched without a
// hand step; when start-fresh-codex.sh refuses, dispatch-audit.sh runs `start-fresh-codex.sh check-fresh` (read-only)
// and only when it verifies an empty composer in a fresh session (no dialog, not working) runs prompt-and-confirm,
// naming the fallback in the record. Any other state keeps today's refusal and message; exit codes are unchanged.
export const gptKeys = s => s.gptS().events.filter(e => e.startsWith('key-') || e === 'ctrl-c-empty-composer');

// #1149 fix2 (`#1019 fix1 G2/G3` failed once with ENOTEMPTY in its cleanup): at the /clear deadline dispatch-audit.sh
// kills the herdr call it is waiting on. No fake may outlive that kill, or it writes into the fixture directory while the
// test removes it. holdListAfterClear parks the Codex half of every post-/clear agent list call until the test releases
// it, so the deadline always falls inside that call. The deadline (2 s) only has to outlast one fake's start-up.
export const settle1149 = (done, what) => {
  const until = Date.now() + 10000;
  while (!done()) {
    if (Date.now() > until) assert.fail(`${what} did not happen within 10 s`);
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
  }
};
export const alive1149 = pid => {
  try { process.kill(pid, 0); return true; } catch (error) { if (error.code === 'ESRCH') return false; throw error; }
};
