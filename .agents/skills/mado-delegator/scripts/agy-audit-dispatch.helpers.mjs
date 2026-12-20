// #1170 (#1145): the shared dispatch-agy-audit.sh fixtures of the agy-audit-dispatch test family, moved unchanged from
// agy-audit-dispatch.test.mjs. The family: agy-audit-dispatch.test.mjs (fixtures, #1132, #1005 T and D1-D7),
// agy-audit-dispatch-attempts.test.mjs (#1005 D8-D25), agy-audit-dispatch-wrap.test.mjs (#1007, #1019 W, #1029) and
// agy-audit-dispatch-glyphs.test.mjs (#1019 fix1, #1020 G). Each part runs as its own process and builds its own
// repository fixture. split-test-families.test.mjs keeps this module the only definition and free of test registrations.
import test, { before } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { createAgy1005RepoFixture } from './fixtures/dispatch-repo.mjs';
import { resolveFixtureRoot } from './fixture-root.mjs';

// #1159: one fixture root per file, outside /tmp and the checkout, checked once here; fixtures go under it.
export let fixtureRoot;
before(() => {
  fixtureRoot = resolveFixtureRoot().root;
  // The private herdr fixture's runNodeDiagnostic puts its hook dir under this process's os.tmpdir() (#1132); with
  // TMPDIR=/tmp that parent is a symlink on macOS and the hook refuses it. Point os.tmpdir() at the checked root.
  process.env.TMPDIR = fixtureRoot;
});

// Issue 1005 fix1: stage 2 of the audit pipeline on the persistent agy-auditor pane (owner, 2026-12-03).
// dispatch-agy-audit.sh sends the live agy-auditor agent both stage-1 reports of a round only when both are valid for
// that round and head. The pane must hold an idle agy agent started by start-agy-auditor.sh (its --settings file, the
// filled session permission list, unchanged), in default mode, with no permission prompt and an empty input box. The
// helper copies every input the auditor reads into <agy dir>/rounds/<round>-agyN/ (synthesis request, stage-1 reports
// and requests, diff, a snapshot of the head's tracked files), clears the conversation with /clear and checks that it
// is empty, types the prompt, presses Enter only when the input box holds exactly that prompt, and acknowledges only
// when herdr shows `working` and the conversation shows the prompt. Two attempts per head, then the owner is asked.
// Never the real herdr or agy: bin/herdr links to the simulated pane, through the private Bun launcher when available.
export const here = path.dirname(fileURLToPath(import.meta.url));
export const skill = path.resolve(here, '..');
export const helper = path.join(here, 'dispatch-agy-audit.sh');
export const starter = path.join(here, 'start-agy-auditor.sh');
export const fakeDir = path.join(here, 'fixtures', 'dispatch-agy-audit');
export const privateHerdr = path.join(here, 'fixtures', 'agy-dispatch-private', 'readonly-herdr.cjs');
export const { runHungBunProbe, runNodeDiagnostic } = createRequire(import.meta.url)(privateHerdr);
export const templatePath = path.join(skill, 'references', 'templates', 'agy-synthesis-request.md');
// The flag is built from two parts so this file never carries it.
export const SKIP_FLAG = '--dangerously-' + 'skip-permissions';
export const ROUND = 'i1005-r1';
export const BRANCH = 'task/1005-demo';
export const PANE = 'w1:pF';
export const AUDITORS = ['gpt-auditor', 'opus-auditor'];
export const SHORT = { 'gpt-auditor': 'gpt', 'opus-auditor': 'opus' };
export const PLACEHOLDERS = ['ROUND', 'HEAD', 'BASE', 'TREE', 'AUDIT_REQUEST', 'OPUS_AUDIT_REQUEST', 'GPT_REPORT', 'OPUS_REPORT', 'DIFF', 'REPORT', 'REPORT_TASK'];
export const START_SECS = '0.8';
export const READ_ONLY = new Set(['agent list', 'agent get', 'pane get', 'pane read', 'pane process-info']);

export const env0 = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_') && !key.startsWith('MADO_')));
Object.assign(env0, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
// MADO_AGY_FIXTURE_RUNTIME=node is an explicit diagnostic path; the ordinary path probes Bun once.
export const runtimeSelection = process.env.MADO_AGY_FIXTURE_RUNTIME ?? 'auto';
assert.ok(['auto', 'node'].includes(runtimeSelection), `unknown agy fixture runtime: ${runtimeSelection}`);
export const bunProbe = runtimeSelection === 'node' ? null : spawnSync('bun', ['--version'],
  { env: env0, encoding: 'utf8', timeout: 1000 });
if (bunProbe?.error && bunProbe.error.code !== 'ENOENT') {
  throw new Error(bunProbe.error.code === 'ETIMEDOUT' ? 'Bun version probe timed out' : `Bun version probe failed: ${bunProbe.error.message}`);
}
if (bunProbe && !bunProbe.error && bunProbe.status !== 0) {
  throw new Error(`Bun version probe exited ${bunProbe.status}${bunProbe.signal ? ` (${bunProbe.signal})` : ''}: ${bunProbe.stderr.trim()}`);
}
export const bunAvailable = bunProbe?.status === 0;
console.error(`agy fixture runtime: ${bunAvailable ? `Bun ${bunProbe.stdout.trim()}` : `Node ${process.version}`}${runtimeSelection === 'node' ? ' (explicit diagnostic)' : ''}`);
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
export const repoFixture = createAgy1005RepoFixture(git);
test.after(() => repoFixture.cleanup());
export const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
export const squash = s => s.replace(/\s+/g, '');
export const out = r => `exit ${r.status}${r.signal ? ` signal ${r.signal}` : ''}\n--- stdout\n${r.stdout}--- stderr\n${r.stderr}`;
export const isoSecs = secs => new Date(secs * 1000).toISOString().replace('.000Z', 'Z');
export function readText(file, what) {
  assert.ok(fs.existsSync(file), `${what} was not written (${file})`);
  return fs.readFileSync(file, 'utf8');
}
export function readJSON(file, what) {
  const text = readText(file, what);
  try { return JSON.parse(text); } catch (e) { return assert.fail(`${what} (${file}) is not JSON: ${e.message}`); }
}
export function mulberry32(seed) {
  let a = seed;
  return () => {
    a |= 0; a = a + 0x6D2B79F5 | 0;
    let t = Math.imul(a ^ a >>> 15, 1 | a);
    t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t;
    return ((t ^ t >>> 14) >>> 0) / 4294967296;
  };
}
// Sorted recursive listing: files as [rel, size, mtimeMs, sha256], symlinks as [rel, 'link', target], directories by name.
export function listing(root) {
  const entries = [];
  const walk = rel => {
    const abs = rel ? path.join(root, rel) : root;
    let st;
    try { st = rel ? fs.lstatSync(abs) : fs.statSync(abs); } catch { return; }
    if (st.isDirectory()) {
      if (rel) entries.push([`${rel}/`, 'dir']);
      for (const name of fs.readdirSync(abs).sort()) walk(rel ? path.join(rel, name) : name);
    } else if (st.isSymbolicLink()) entries.push([rel, 'link', fs.readlinkSync(abs)]);
    else entries.push([rel, st.size, st.mtimeMs, crypto.createHash('sha256').update(fs.readFileSync(abs)).digest('hex')]);
  };
  walk('');
  return entries;
}
export const files = root => listing(root).filter(e => e[1] !== 'dir').map(e => e[0]).sort();
export const noLeak = (r, label = '') => {
  const leaked = `${r.stdout}\n${r.stderr}`.split('\n').filter(line => /C9 H8|STAGE1TOKEN/.test(line));
  assert.deepEqual(leaked, [], `${label} a stage-1 verdict or COUNT leaked into the dispatch output`);
};
export const realTmpDir = prefix => fs.realpathSync(fs.mkdtempSync(path.join(fixtureRoot, prefix)));

// The shared scenario: a task worktree at base -> c1 (`add b`) -> head (`fix a`), a done stage-1 record with both
// reports (same basename, the real layout), an agy-auditor folder and pane w1:pF started by start-agy-auditor.sh on
// the fake herdr (so the pane's argv, settings file, rounds/ and reports/ are the helper's own).
export function scenario(t, opts = {}) {
  const setupGitStart = gitLaunches;
  const dir = realTmpDir('mado-i1005-ad-');
  const cleanups = [];
  t.after(() => {
    for (const fn of cleanups.reverse()) { try { fn(); } catch { /* best effort */ } }
    fs.rmSync(dir, { recursive: true, force: true });
  });
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  // Issue 891: link the checked-in fake (mode 100755); a fresh copy pays the macOS first-exec assessment.
  fs.symlinkSync(bunAvailable && opts.herdrRuntime !== 'node' ? privateHerdr : path.join(fakeDir, 'fake-herdr-pane.cjs'), path.join(bin, 'herdr'));
  const home = path.join(dir, 'home');
  fs.mkdirSync(home);
  const repo = path.join(dir, 'opus-imple-9');
  const wtParent = opts.wtParent ? path.join(dir, opts.wtParent) : dir;
  const wtPath = path.join(wtParent, '1005-demo');
  const { base, c1, head } = repoFixture.create(repo, wtPath);
  const wt = fs.realpathSync(wtPath);
  // Ignored and untracked files must never reach the auditor's snapshot.
  fs.writeFileSync(path.join(wt, '.git-secret-untracked.txt'), 'SECRET-UNTRACKED\n');

  const herdrDir = path.join(dir, 'herdr');
  for (const name of ['delegator', ...AUDITORS]) fs.mkdirSync(path.join(herdrDir, name), { recursive: true });
  const agyDir = opts.agyDir || (opts.agyParent ? path.join(dir, opts.agyParent, 'agy-auditor') : path.join(herdrDir, 'agy-auditor'));
  fs.mkdirSync(agyDir, { recursive: true });
  const records = path.join(dir, 'records');
  fs.mkdirSync(records);
  const T = Math.floor(Date.now() / 1000) - 120;
  const dispatchedAt = isoSecs(T);
  const requests = Object.fromEntries(AUDITORS.map(name => [name, path.join(herdrDir, 'delegator', `${ROUND}-request-${name}.md`)]));
  for (const name of AUDITORS) fs.writeFileSync(requests[name], `Audit ${ROUND} at head ${head} by ${name}. Report: ${path.join(herdrDir, name, `${ROUND}.md`)}\n`);
  const reports = Object.fromEntries(AUDITORS.map(name => [name, path.join(herdrDir, name, `${ROUND}.md`)]));
  const stage1Text = (name, h = head) => [`# ${name} report`, `VERDICT STAGE1TOKEN-${name} @ ${h.slice(0, 7)}`, `Report-Task: ${ROUND}`, '',
    '| # | Severity | Finding |', '|---|---|---|', `| 1 | Critical | stage-1 finding by ${name} |`, '', 'COUNT C9 H8 M7 L6 BLOCKING C9 H8', ''].join('\n');
  const writeReport = (name, text, mtimeSecs = T + 5) => {
    fs.writeFileSync(reports[name], text);
    fs.utimesSync(reports[name], mtimeSecs, mtimeSecs);
  };
  const stage1Record = (h = head) => ({ task: ROUND, worktree: wt, branch: BRANCH, head: h, done: true, auditors: Object.fromEntries(AUDITORS.map((name, i) => [name,
    { pane: `w1:p${5 + i}`, request: requests[name], report: reports[name], head: h, dispatched_at: dispatchedAt, acked: true, acked_at: isoSecs(T + 1) }])) });
  const stage1Path = path.join(records, `${ROUND}-dispatch.json`);
  const writeStage1 = (record, file = stage1Path) => fs.writeFileSync(file, JSON.stringify(record, null, 2) + '\n');
  for (const name of AUDITORS) writeReport(name, stage1Text(name));
  writeStage1(stage1Record());

  // The pane: its own home worktree as the working directory, a Claude auditor next to it, no agent yet.
  const paneHome = path.join(dir, 'picsee-wt', 'agy-auditor');
  fs.mkdirSync(paneHome, { recursive: true });
  const statePath = path.join(dir, 'herdr-state.json');
  fs.writeFileSync(statePath, JSON.stringify({ calls: [], scenario: {}, panes: {
    [PANE]: { cwd: paneHome, agent: null, argv: [], mode: '', input: '', conversation: [], prompt: null },
    'w1:p6': { cwd: path.join(dir, 'picsee-wt', 'opus-auditor'), agent: { agent: 'claude', name: 'opus-auditor', status: 'idle' }, argv: ['claude'], mode: '', input: '', conversation: [], prompt: null },
  } }));
  const env = { ...env0, HOME: home, PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_AGY_STATE: statePath,
    ...(opts.traceHerdr ? { MADO_FIXTURE_AGY_TRACE: path.join(dir, 'herdr-processes.jsonl') } : {}),
    MADO_DISPATCH_START_SECS: START_SECS, MADO_DISPATCH_CLEAR_SECS: START_SECS, MADO_DISPATCH_POLL_SECS: '0.02' };
  const herdrState = () => JSON.parse(fs.readFileSync(statePath, 'utf8'));
  const editState = fn => { const st = herdrState(); fn(st); fs.writeFileSync(statePath, JSON.stringify(st, null, 1)); };
  const editPane = fn => editState(st => fn(st.panes[PANE], st));
  if (opts.start !== false) {
    const started = spawnSync('/bin/bash', [starter, PANE, '--agy-dir', agyDir], { env, encoding: 'utf8', timeout: 30000 });
    assert.equal(started.status, 0, `start-agy-auditor.sh: ${out(started)}`);
    // A previous turn is on the screen, as on the live pane; the dispatcher must clear it.
    editPane(p => { p.conversation = ['an earlier round prompt']; p.agent.status = 'done'; });
  }
  const setupCalls = herdrState().calls.length;
  if (opts.scenario) editState(st => { st.scenario = opts.scenario; });

  const flags = { worktree: '--worktree', branch: '--branch', head: '--head', base: '--base', agyPane: '--agy-pane', agyDir: '--agy-dir', recordDir: '--record-dir' };
  const args = (over = {}) => {
    const v = { round: ROUND, worktree: wt, branch: BRANCH, head, base, agyPane: PANE, agyDir, recordDir: records, ...over };
    const list = [v.round];
    for (const [key, flag] of Object.entries(flags)) if (v[key] !== null && v[key] !== undefined) list.push(flag, v[key]);
    return list;
  };
  const runArgs = list => spawnSync('/bin/bash', [helper, ...list], { env, encoding: 'utf8', timeout: 60000 });
  const run = (over = {}) => runArgs(args(over));
  const calls = () => herdrState().calls.slice(setupCalls).map(c => c.argv);
  const changing = () => calls().filter(a => !READ_ONLY.has(`${a[0]} ${a[1]}`));
  const attempt = (n, dirOf = agyDir) => {
    const round = path.join(dirOf, 'rounds', `${ROUND}-agy${n}`);
    return { round, request: path.join(round, 'request.md'), diff: path.join(round, 'diff.patch'), prompt: path.join(round, 'prompt.txt'),
      tree: path.join(round, 'tree'),
      stage1: Object.fromEntries(AUDITORS.map(name => [SHORT[name], path.join(round, 'stage1', `${SHORT[name]}-report`, `${ROUND}.md`)])),
      requests: Object.fromEntries(AUDITORS.map(name => [SHORT[name], path.join(round, 'stage1', `${SHORT[name]}-request`, path.basename(requests[name]))])),
      report: path.join(dirOf, 'reports', `${ROUND}-agy${n}.md`) };
  };
  const finalPath = path.join(records, `${ROUND}-final-dispatch.json`);
  return {
    dir, bin, home, repo, wt, base, c1, head, herdrDir, agyDir, paneHome, records, T, dispatchedAt, requests, reports, env, statePath,
    setupGitLaunches: gitLaunches - setupGitStart,
    stage1Path, finalPath, args, run, runArgs, attempt, stage1Text, writeReport, stage1Record, writeStage1, calls, changing,
    herdrState, editState, editPane,
    setScenario: value => editState(st => { st.scenario = value; }),
    // The agy turn ends (herdr shows done), optionally after writing the report.
    finishTurn: (text = null, n = 1) => { if (text !== null) fs.writeFileSync(attempt(n).report, text); editPane(p => { p.agent.status = 'done'; }); },
    finalRecord: () => readJSON(finalPath, 'the final dispatch record'),
    snapshot: (dirOf = agyDir) => ({ agy: listing(dirOf), records: listing(records), herdr: changing().map(a => a.join(' ')) }),
    cleanup: fn => cleanups.push(fn),
  };
}

export const INNER_ID = 'i1132 replacement inner context sentinel';
export const privateProbe = createRequire(import.meta.url)(privateHerdr);
export const hookChild = (hookDir, nonce, body) => spawnSync(process.execPath,
  ['--require', privateHerdr, '-e', body],
  { env: { ...process.env, MADO_FIXTURE_AGY_HOOK_DIR: hookDir, MADO_FIXTURE_AGY_HOOK_NONCE: nonce }, encoding: 'utf8', timeout: 4000 });

export const promptFor = (s, n, dirOf = s.agyDir) => {
  const a = s.attempt(n, dirOf);
  return `Final audit round ${ROUND} at head ${s.head}: read and follow ${a.request} with the file read tool (no shell commands). `
    + `Write your report only to ${a.report}, with exactly one line Report-Task: ${ROUND}-agy${n}.`;
};
export function assertDispatched(s, r, n, { head = s.head, dirOf = s.agyDir } = {}) {
  assert.equal(r.status, 0, out(r));
  assert.deepEqual(r.stdout.trim().split('\n'), [
    `dispatched ${ROUND} @ ${head}: agy-auditor acknowledged (attempt ${n} of 2)`,
    `report: agy-auditor ${s.attempt(n, dirOf).report}`,
    `report-task: ${ROUND}-agy${n}`,
  ], out(r));
}
// One acknowledged attempt, then the turn ends so the pane is idle again.
export function dispatchAndFinish(s, n, over = {}, { dirOf = s.agyDir, report = null } = {}) {
  const r = s.run(over);
  assertDispatched(s, r, n, { head: over.head ?? s.head, dirOf });
  s.finishTurn(report, n);
  return r;
}
export function assertRefused(r, reason, { usage = false, label = '' } = {}) {
  assert.equal(r.status, 2, `${label}\n${out(r)}`);
  if (!usage) assert.match(r.stderr, /^dispatch-agy-audit: refused: /m, `${label}\n${out(r)}`);
  assert.match(r.stderr, reason, `${label}\n${out(r)}`);
  assert.doesNotMatch(r.stdout, /^dispatched /m, label);
}
export const NOT_DONE = new RegExp(`^NOT DONE ${ROUND}: agy-auditor not acknowledged \\((.+)\\)$`, 'm');
// Refused before any write: the agy dir, the record dir and herdr's state-changing calls are unchanged (D5).
export function assertConserved(s, run, reason, { usage = false, label = '', dirOf = s.agyDir } = {}) {
  const before = s.snapshot(dirOf);
  const r = run();
  assertRefused(r, reason, { usage, label });
  assert.deepEqual(s.snapshot(dirOf), before, `${label}: a refusal changed the agy dir, the record dir or the pane`);
  noLeak(r, label);
  return r;
}

export const USAGE = /usage: dispatch-agy-audit\.sh/;
export const editRecord = (s, fn) => { const rec = s.stage1Record(); fn(rec); s.writeStage1(rec); };
export const editReport = (s, name, fn, mtime) => s.writeReport(name, fn(s.stage1Text(name)), mtime);
export const tmpAgyDir = (s, prefix) => {
  const dir = fs.mkdtempSync(prefix);
  s.cleanup(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
};
export const settingsPath = s => path.join(s.agyDir, 'agy-auditor-settings.json');
export const editSettings = (s, fn) => { const j = JSON.parse(fs.readFileSync(settingsPath(s), 'utf8')); fn(j); fs.writeFileSync(settingsPath(s), JSON.stringify(j, null, 2) + '\n'); };
export const REFUSALS = [
  { name: 'args: no --agy-pane', usage: true, prep: () => ({ over: { agyPane: null } }), reason: USAGE },
  { name: 'args: pane p7 (not wN:pX)', usage: true, prep: () => ({ over: { agyPane: 'p7' } }), reason: USAGE },
  { name: 'args: round ../x', usage: true, prep: () => ({ over: { round: '../x' } }), reason: USAGE },
  { name: 'args: unknown flag', usage: true, prep: s => ({ argv: [...s.args(), '--bogus', '1'] }), reason: USAGE },
  { name: 'args: no --base', usage: true, prep: () => ({ over: { base: null } }), reason: USAGE },
  { name: 'args: no --head', usage: true, prep: () => ({ over: { head: null } }), reason: USAGE },
  { name: 'preconditions: wrong branch', prep: s => { git(s.wt, 'switch', '-q', '-c', 'other'); return {}; }, reason: /expected task\/1005-demo/ },
  { name: 'preconditions: --head is not the worktree HEAD', prep: s => ({ over: { head: s.base } }), reason: /head mismatch/ },
  { name: 'base: not an ancestor (orphan commit)', prep: s => {
    const tree = spawnSync('git', ['mktree'], { cwd: s.wt, env: env0, input: '', encoding: 'utf8' }).stdout.trim();
    return { over: { base: git(s.wt, 'commit-tree', tree, '-m', 'orphan') } };
  }, reason: /not an ancestor/ },
  { name: 'stage-1 record: missing', prep: s => { fs.rmSync(s.stage1Path); return {}; }, reason: /stage-1 record|dispatch\.json/ },
  { name: 'stage-1 record: head is another head', prep: s => { editRecord(s, r => { r.head = s.base; }); return {}; }, reason: /head/ },
  { name: 'stage-1 record: done false', prep: s => { editRecord(s, r => { r.done = false; }); return {}; }, reason: /done/ },
  { name: 'stage-1 record: no opus-auditor entry', prep: s => { editRecord(s, r => { delete r.auditors['opus-auditor']; }); return {}; }, reason: /opus-auditor/ },
  ...AUDITORS.flatMap(name => [
    { name: `${name}: report file deleted`, prep: s => { fs.rmSync(s.reports[name]); return {}; }, reason: new RegExp(`${name}.*report`) },
    { name: `${name}: report older than its dispatched_at`, prep: s => { fs.utimesSync(s.reports[name], s.T - 1, s.T - 1); return {}; }, reason: new RegExp(`${name}.*(mtime|older|stale)`) },
    { name: `${name}: Report-Task of a prefix-colliding round`, prep: s => { editReport(s, name, x => x.replace(`Report-Task: ${ROUND}\n`, `Report-Task: ${ROUND}0\n`)); return {}; }, reason: new RegExp(`${name}.*Report-Task`) },
    { name: `${name}: two COUNT lines`, prep: s => { editReport(s, name, x => `${x}COUNT C0 H0 M0 L0 BLOCKING C0 H0\n`); return {}; }, reason: new RegExp(`${name}.*COUNT`) },
    { name: `${name}: no VERDICT line`, prep: s => { editReport(s, name, x => x.replace(/^VERDICT .*\n/m, '')); return {}; }, reason: new RegExp(`${name}.*VERDICT`) },
    { name: `${name}: head7 absent`, prep: s => { editReport(s, name, x => x.split(s.head.slice(0, 7)).join(s.base.slice(0, 7))); return {}; }, reason: new RegExp(`${name}.*(head|VERDICT)`) },
    // fix2 (gpt F1): one VERDICT line, and its head field (after `@`) is the requested head; head7 elsewhere does not count.
    { name: `${name}: two VERDICT lines`, prep: s => { editReport(s, name, x => `${x}VERDICT STAGE1TOKEN-${name} @ ${s.head.slice(0, 7)}\n`); return {}; }, reason: new RegExp(`${name}.*VERDICT`) },
    { name: `${name}: VERDICT names another head; head7 only in its range field and a finding row`, prep: s => {
      const h7 = s.head.slice(0, 7), b7 = s.base.slice(0, 7);
      editReport(s, name, x => x.replace(/^VERDICT .*$/m, `VERDICT   audit · ${ROUND} @ ${b7}   (range ${b7}..${h7})   tier High`)
        .replace(/^\| 1 \|.*$/m, `| 1 | Critical | seen at ${h7} |`));
      return {};
    }, reason: new RegExp(`${name}.*(VERDICT|head)`) },
  ]),
  { name: 'agy-dir: relative', prep: () => ({ over: { agyDir: 'herdr/agy-auditor' } }), reason: /absolute/ },
  { name: 'agy-dir: missing', prep: s => ({ over: { agyDir: path.join(s.dir, 'nope', 'agy-auditor') } }), reason: /not a directory|does not exist|missing/ },
  { name: 'agy-dir: under /tmp', prep: s => { const d = tmpAgyDir(s, '/tmp/mado-i1005-x-'); return { over: { agyDir: d }, dirOf: d }; }, reason: /under \/(private\/)?tmp/ },
  { name: 'agy-dir: a symlink that resolves into /tmp', prep: s => {
    const d = tmpAgyDir(s, '/tmp/mado-i1005-z-');
    const link = path.join(s.dir, 'agy-link');
    fs.symlinkSync(d, link);
    return { over: { agyDir: link }, dirOf: d };
  }, reason: /under \/(private\/)?tmp/ },
  { name: 'attempt report already exists without a record', prep: s => { fs.writeFileSync(s.attempt(1).report, 'old\n'); return {}; }, reason: /already exists/ },
  { name: 'attempt round folder already exists without a record', prep: s => { fs.mkdirSync(s.attempt(1).round, { recursive: true }); return {}; }, reason: /already exists/ },
  // The pane (all read-only checks; nothing is typed into the pane).
  { name: 'pane: herdr agent list fails', prep: s => { s.setScenario({ listFails: true }); return {}; }, reason: /agent list/ },
  { name: 'pane: no agent on the pane', prep: s => { s.editPane(p => { p.agent = null; p.argv = []; }); return {}; }, reason: /no agy agent.*start-agy-auditor\.sh|start-agy-auditor\.sh.*no agy agent/ },
  { name: 'pane: a Claude agent on the pane', prep: s => { s.editPane(p => { p.agent.agent = 'claude'; p.argv = ['claude']; }); return {}; }, reason: /claude/ },
  { name: 'pane: agy is working', prep: s => { s.editPane(p => { p.agent.status = 'working'; }); return {}; }, reason: /working/ },
  { name: 'pane: agy is blocked', prep: s => { s.editPane(p => { p.agent.status = 'blocked'; }); return {}; }, reason: /blocked/ },
  { name: 'pane: the name agy-auditor is on another pane', prep: s => { s.editState(st => { st.panes[PANE].agent.name = null; st.panes['w1:p6'].agent.name = 'agy-auditor'; }); return {}; }, reason: /agy-auditor.*w1:p6|w1:p6.*agy-auditor/ },
  { name: 'pane: agy runs without --settings', prep: s => { s.editPane(p => { p.argv = ['agy', '--model', 'gemini-4-neon-medium']; }); return {}; }, reason: /settings.*start-agy-auditor\.sh/ },
  { name: 'pane: agy runs with another settings file', prep: s => { s.editPane(p => { p.argv = ['agy', '--settings', path.join(s.dir, 'other.json')]; }); return {}; }, reason: /settings/ },
  { name: 'pane: agy runs with the skip-permissions flag', prep: s => { s.editPane(p => { p.argv.push(SKIP_FLAG); }); return {}; }, reason: /skip-permissions/ },
  // fix2 (opus M6): the argv must be exactly the start helper's [agy, --model, m, --effort, e, --settings, S].
  { name: 'fix2 pane: agy runs with an extra flag after the start helper\'s argv', prep: s => { s.editPane(p => { p.argv.push('--sandbox=none'); }); return {}; }, reason: /argv|start-agy-auditor\.sh/ },
  { name: 'fix2 pane: agy runs with an extra flag before --settings', prep: s => { s.editPane(p => { p.argv.splice(1, 0, '--approval-mode', 'yolo'); }); return {}; }, reason: /argv|start-agy-auditor\.sh/ },
  { name: 'fix2 pane: agy runs another model', prep: s => { s.editPane(p => { p.argv[2] = 'gemini-4-carbon'; }); return {}; }, reason: /argv|start-agy-auditor\.sh/ },
  { name: 'fix2 pane: agy runs with a second --settings= list', prep: s => { s.editPane(p => { p.argv.push(`--settings=${path.join(s.dir, 'other.json')}`); }); return {}; }, reason: /argv|start-agy-auditor\.sh/ },
  { name: 'pane: the settings file was widened (command allowed)', prep: s => { editSettings(s, j => { j.permissions.allow.push('command(*)'); }); return {}; }, reason: /settings/ },
  { name: 'pane: the settings file names another workspace', prep: s => { editSettings(s, j => { j.permissions.deny = j.permissions.deny.map(e => e.replace(s.paneHome, s.dir)); }); return {}; }, reason: /settings/ },
  { name: 'pane: the settings file is missing', prep: s => { fs.rmSync(settingsPath(s)); return {}; }, reason: /settings/ },
  { name: 'pane: auto mode', prep: s => { s.editPane(p => { p.mode = 'auto'; }); return {}; }, reason: /auto/ },
  { name: 'pane: accept-edits mode', prep: s => { s.editPane(p => { p.mode = 'accept-edits'; }); return {}; }, reason: /accept-edits/ },
  { name: 'pane: plan mode', prep: s => { s.editPane(p => { p.mode = 'plan'; }); return {}; }, reason: /plan/ },
  { name: 'pane: a permission prompt is waiting', prep: s => { s.editPane(p => { p.prompt = 'file'; }); return {}; }, reason: /permission prompt/ },
  { name: 'pane: text in the input box', prep: s => { s.editPane(p => { p.input = 'half a sentence'; }); return {}; }, reason: /input box/ },
  { name: 'pane: herdr pane read fails', prep: s => { s.setScenario({ readFails: true }); return {}; }, reason: /pane read/ },
];

// fix2 (opus M3): a failure while writing the round inputs after /clear is attempt n, not acknowledged, with the
// reason in the record and a NOT DONE line (no traceback); nothing is typed after /clear, and the next run is attempt
// n+1 (the partial round folder belongs to a recorded attempt, so it is not "already there").
export function assertWriteFailure(s, r, why) {
  assert.equal(r.status, 1, out(r));
  assert.doesNotMatch(r.stderr, /Traceback|Error:/, out(r));
  assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', why, out(r));
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter']], 'something was typed after /clear');
  const rec = s.finalRecord();
  assert.equal(rec.attempts.length, 1);
  assert.equal(rec.attempts[0].acked, false);
  assert.equal(rec.attempts[0].report_task, `${ROUND}-agy1`);
  assert.match(rec.attempts[0].reason, why);
}

// fix2 (gpt F2): a permission card's default answer is Yes, so an Enter (or a typed 1/2) that lands on it approves it.
// herdr shows the live file read and write cards as `done` (only the command card as `blocked`), so its status alone
// does not reveal them. A card drawn after a keystroke, before the next one, must stop the next one: the dispatcher
// reads the pane right before each keystroke and sends nothing more when a card shows. The card stays pending, nothing
// is approved. A card at the /clear step is NOT DONE without an attempt (no round file, no record); a card after the
// prompt was typed is NOT DONE attempt 1.
export const EVENTS = [
  { after: 'clear-typed', last: ['pane', 'send-text', PANE, '/clear'], attempt: false },
  { after: 'cleared', last: ['pane', 'send-keys', PANE, 'Enter'], attempt: false },
  { after: 'prompt-typed', last: null, attempt: true },
];

// #1007: on the live pane a typed /clear opens agy's slash menu with /clear highlighted, other command rows (the
// owner's own skills, CJK descriptions cut with `...`), a blank line, then the navigation line. The fake draws that
// layout from live-slash-menu-clear.txt (sanitized probe capture). The /clear Enter goes out on it, and only on it.
export const LIVE_MENU = fs.readFileSync(path.join(fakeDir, 'live-slash-menu-clear.txt'), 'utf8').replace(/\n$/, '').split('\n');

export const MENU_REFUSALS = [
  { name: 'another command highlighted', scenario: { menuFirst: '/team-calendar' } },
  { name: 'a line that is not a menu row in the menu', scenario: { menuStray: 'agy prints something here' } },
  { name: 'no navigation line under the rows', scenario: { menuNoNav: true } },
  { name: 'the box holds /clear and more text', scenario: { typedExtra: ' now' } },
];

// ---------------------------------------------------------------------------------------------------------------
// #1019 (owner 2026-12-05 「dispatch-audit.sh 还是要修复下」): on a narrow (~40 column) agy-auditor pane the typed prompt
// wraps over many rows of the input box and the guarded Enter was refused although the whole prompt was there
// (i1012-audit1, i910-confirm3). Whitespace was already ignored; the fake models agy drawing its `> ` prompt glyph on
// every wrapped row (a Bubble Tea textarea does; no live narrow capture exists), plain indented rows, and `│ … │`
// frames. The box and the conversation are compared row by row: one leading `>` per row and box-drawing characters
// dropped, whitespace ignored on both sides. A box holding other text still gets no Enter.
export const narrow = (t, cols, scenarioValue = {}) => {
  const s = scenario(t);
  s.editPane(p => { p.cols = cols; });
  s.setScenario(scenarioValue);
  return s;
};
export const entersAfterPrompt = (s, n = 1) => {
  const c = s.changing();
  const at = c.findIndex(a => a[1] === 'send-text' && a[3] === promptFor(s, n));
  assert.ok(at >= 0, `the prompt was never typed: ${JSON.stringify(c)}`);
  return c.slice(at + 1);
};
export const fakeRead = (s, source = 'visible') =>
  spawnSync(path.join(s.bin, 'herdr'), ['pane', 'read', PANE, '--source', source], { env: s.env, encoding: 'utf8' }).stdout.split('\n');

// ---------------------------------------------------------------------------------------------------------------
// #1019 fix round 1 (i1019-audit1-agy1 M2): the box and the conversation were compared after dropping U+2500-U+257F
// anywhere and a leading `>` on every row, so different text could compare equal and a content `>` at an
// indent-wrapped continuation was lost. Now only verified framing is removed: the outer `│` columns of a framed box
// (all rows or none), the one prompt marker of the first row, and the same column on the continuation rows, which
// must all be glyph rows or all indent rows. Anything else is ambiguous: never empty, never equal. Box-drawing
// characters and `>` in the payload are compared as they are (whitespace aside).
export const W4RE = /^the agy input box on w1:pF was not `.*` with only the footer under it within 0\.8s; the prompt's Enter not sent$/;
export const CONV_RE = /^the conversation on w1:pF does not show the prompt within 0\.8s \(status working\)$/;
export const recentRows = s => fakeRead(s, 'recent');
export const assertBoxRefused = (s, r, label) => {
  assert.equal(r.status, 1, `${label}\n${out(r)}`);
  const reason = NOT_DONE.exec(r.stderr)?.[1] ?? '';
  assert.match(reason, W4RE, label);
  assert.deepEqual(entersAfterPrompt(s), [], `${label}: a key followed the prompt`);
  assert.deepEqual(s.herdrState().panes[PANE].conversation, [], label);
  const at = s.finalRecord().attempts;
  assert.equal(at.length, 1, label);
  assert.equal(at[0].acked, false, label);
  assert.equal(at[0].reason, reason, label);
};
// The box rows the fake draws for `text` at the pane's width and style (input set, read, input cleared again).
export const drawnBox = (s, text) => {
  s.editPane(p => { p.input = text; });
  const v = fakeRead(s);
  s.editPane(p => { p.input = ''; });
  const rules = v.map((l, i) => (/^\s*─{3,}\s*$/.test(l) ? i : -1)).filter(i => i >= 0);
  return v.slice(rules.at(-2) + 1, rules.at(-1));
};
export const agyNarrow = (t, agyParent, cols, scenarioValue) => {
  const s = scenario(t, { agyParent });
  s.editPane(p => { p.cols = cols; });
  s.setScenario(scenarioValue);
  return s;
};

// #1020: a stage-1 record written by `dispatch-audit.sh adopt` (the delegator sent the audit prompt by hand) is judged
// like any other: stage 2 accepts it only when each report is valid and not older than its dispatched_at, which adopt
// sets to the moment it saw the agent working. G1-G4 run the real adopt on this file's fake panes (an independent
// herdr fake from the one dispatch-audit.helpers.mjs uses), then the real stage 2 on the record adopt wrote.
export const adoptScript = path.join(here, 'dispatch-audit.sh');
export const ADOPT_REASON = 'prompt sent by hand after dispatch-audit.sh failed';
export function adoptedScenario(t, { only } = {}) {
  const s = scenario(t);
  s.editState(st => {
    st.panes['w1:p5'] = { cwd: path.join(s.dir, 'picsee-wt', 'gpt-auditor'), agent: { agent: 'codex', name: 'gpt-auditor', status: 'working' },
      argv: ['codex'], mode: '', input: '', conversation: [], prompt: null };
    st.panes['w1:p6'].agent.status = only === 'gpt' ? 'idle' : 'working';
  });
  const config = path.join(s.dir, 'codex-config.toml');
  fs.writeFileSync(config, `[sandbox_workspace_write]\nwritable_roots = [\n  "${s.herdrDir}",\n]\n`);
  fs.rmSync(s.stage1Path);
  for (const name of AUDITORS) fs.rmSync(s.reports[name]);
  const before = s.changing().length;
  const r = spawnSync('/bin/bash', [adoptScript, 'adopt', ROUND, '--worktree', s.wt, '--branch', BRANCH, '--head', s.head,
    '--gpt-request', s.requests['gpt-auditor'], '--gpt-report', s.reports['gpt-auditor'],
    '--opus-request', s.requests['opus-auditor'], '--opus-report', s.reports['opus-auditor'],
    '--reason', ADOPT_REASON, '--record-dir', s.records, ...(only ? ['--only', only] : [])],
    { env: { ...s.env, MADO_CODEX_CONFIG: config }, encoding: 'utf8', timeout: 30000 });
  assert.equal(r.status, only ? 1 : 0, `adopt: ${out(r)}`);
  assert.deepEqual(s.changing().slice(before), [], 'adopt changed a pane');
  s.editState(st => { st.panes['w1:p5'].agent.status = 'done'; st.panes['w1:p6'].agent.status = 'idle'; });
  const rec = readJSON(s.stage1Path, 'the adopted stage-1 record');
  const D = Date.parse(rec.auditors['gpt-auditor'].dispatched_at) / 1000;
  return { s, rec, D };
}
