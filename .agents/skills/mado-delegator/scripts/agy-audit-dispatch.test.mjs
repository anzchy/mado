import test, { before } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { createAgy1005RepoFixture } from './fixtures/dispatch-repo.mjs';
import { resolveFixtureRoot } from './fixture-root.mjs';

// #1159: one fixture root per file, outside /tmp and the checkout, checked once here; fixtures go under it.
let fixtureRoot;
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
const here = path.dirname(fileURLToPath(import.meta.url));
const skill = path.resolve(here, '..');
const helper = path.join(here, 'dispatch-agy-audit.sh');
const starter = path.join(here, 'start-agy-auditor.sh');
const fakeDir = path.join(here, 'fixtures', 'dispatch-agy-audit');
const privateHerdr = path.join(here, 'fixtures', 'agy-dispatch-private', 'readonly-herdr.cjs');
const { runHungBunProbe, runNodeDiagnostic } = createRequire(import.meta.url)(privateHerdr);
const templatePath = path.join(skill, 'references', 'templates', 'agy-synthesis-request.md');
// The flag is built from two parts so this file never carries it.
const SKIP_FLAG = '--dangerously-' + 'skip-permissions';
const ROUND = 'i1005-r1';
const BRANCH = 'task/1005-demo';
const PANE = 'w1:pF';
const AUDITORS = ['gpt-auditor', 'opus-auditor'];
const SHORT = { 'gpt-auditor': 'gpt', 'opus-auditor': 'opus' };
const PLACEHOLDERS = ['ROUND', 'HEAD', 'BASE', 'TREE', 'AUDIT_REQUEST', 'OPUS_AUDIT_REQUEST', 'GPT_REPORT', 'OPUS_REPORT', 'DIFF', 'REPORT', 'REPORT_TASK'];
const START_SECS = '0.8';
const READ_ONLY = new Set(['agent list', 'agent get', 'pane get', 'pane read', 'pane process-info']);

const env0 = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_') && !key.startsWith('MADO_')));
Object.assign(env0, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
// MADO_AGY_FIXTURE_RUNTIME=node is an explicit diagnostic path; the ordinary path probes Bun once.
const runtimeSelection = process.env.MADO_AGY_FIXTURE_RUNTIME ?? 'auto';
assert.ok(['auto', 'node'].includes(runtimeSelection), `unknown agy fixture runtime: ${runtimeSelection}`);
const bunProbe = runtimeSelection === 'node' ? null : spawnSync('bun', ['--version'],
  { env: env0, encoding: 'utf8', timeout: 1000 });
if (bunProbe?.error && bunProbe.error.code !== 'ENOENT') {
  throw new Error(bunProbe.error.code === 'ETIMEDOUT' ? 'Bun version probe timed out' : `Bun version probe failed: ${bunProbe.error.message}`);
}
if (bunProbe && !bunProbe.error && bunProbe.status !== 0) {
  throw new Error(`Bun version probe exited ${bunProbe.status}${bunProbe.signal ? ` (${bunProbe.signal})` : ''}: ${bunProbe.stderr.trim()}`);
}
const bunAvailable = bunProbe?.status === 0;
console.error(`agy fixture runtime: ${bunAvailable ? `Bun ${bunProbe.stdout.trim()}` : `Node ${process.version}`}${runtimeSelection === 'node' ? ' (explicit diagnostic)' : ''}`);
let gitLaunches = 0;
const git = (cwd, ...args) => {
  gitLaunches++;
  const r = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...args], { cwd, env: env0, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
};
const assertObjectAbsent = (cwd, oid) => {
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
const repoFixture = createAgy1005RepoFixture(git);
test.after(() => repoFixture.cleanup());
const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const squash = s => s.replace(/\s+/g, '');
const out = r => `exit ${r.status}${r.signal ? ` signal ${r.signal}` : ''}\n--- stdout\n${r.stdout}--- stderr\n${r.stderr}`;
const isoSecs = secs => new Date(secs * 1000).toISOString().replace('.000Z', 'Z');
function readText(file, what) {
  assert.ok(fs.existsSync(file), `${what} was not written (${file})`);
  return fs.readFileSync(file, 'utf8');
}
function readJSON(file, what) {
  const text = readText(file, what);
  try { return JSON.parse(text); } catch (e) { return assert.fail(`${what} (${file}) is not JSON: ${e.message}`); }
}
function mulberry32(seed) {
  let a = seed;
  return () => {
    a |= 0; a = a + 0x6D2B79F5 | 0;
    let t = Math.imul(a ^ a >>> 15, 1 | a);
    t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t;
    return ((t ^ t >>> 14) >>> 0) / 4294967296;
  };
}
// Sorted recursive listing: files as [rel, size, mtimeMs, sha256], symlinks as [rel, 'link', target], directories by name.
function listing(root) {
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
const files = root => listing(root).filter(e => e[1] !== 'dir').map(e => e[0]).sort();
const noLeak = (r, label = '') => {
  const leaked = `${r.stdout}\n${r.stderr}`.split('\n').filter(line => /C9 H8|STAGE1TOKEN/.test(line));
  assert.deepEqual(leaked, [], `${label} a stage-1 verdict or COUNT leaked into the dispatch output`);
};
const realTmpDir = prefix => fs.realpathSync(fs.mkdtempSync(path.join(fixtureRoot, prefix)));

// The shared scenario: a task worktree at base -> c1 (`add b`) -> head (`fix a`), a done stage-1 record with both
// reports (same basename, the real layout), an agy-auditor folder and pane w1:pF started by start-agy-auditor.sh on
// the fake herdr (so the pane's argv, settings file, rounds/ and reports/ are the helper's own).
function scenario(t, opts = {}) {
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

test('agy dispatch fixture launches at most two Git setup commands per scenario', t => {
  const s = scenario(t);
  assert.ok(s.setupGitLaunches <= 2, `fixture setup launched git ${s.setupGitLaunches} times`);
});

test('agy fixture copies preserve base to c1 to head and isolation after mutation', t => {
  const a = scenario(t, { wtParent: 'nested parent/with "quotes" > sign' });
  assert.equal(git(a.repo, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD');
  assert.equal(git(a.repo, 'rev-parse', 'HEAD'), a.base);
  assert.equal(git(a.wt, 'rev-parse', 'HEAD'), a.head);
  assert.equal(git(a.wt, 'rev-parse', 'HEAD^'), a.c1);
  assert.equal(git(a.wt, 'rev-parse', 'HEAD^^'), a.base);
  git(a.repo, 'config', 'audit.fixture', 'only-a');
  fs.writeFileSync(path.join(a.wt, 'only-a.txt'), 'staged only in a\n');
  git(a.wt, 'add', 'only-a.txt');
  assert.match(git(a.wt, 'ls-files', '--stage'), /only-a\.txt/);
  git(a.wt, 'commit', '-q', '-m', 'only a moves');
  const aOnlyCommit = git(a.wt, 'rev-parse', 'HEAD');
  assert.equal(git(a.wt, 'cat-file', '-t', `${aOnlyCommit}^{commit}`), 'commit');
  const b = scenario(t);
  const common = s => fs.realpathSync(path.resolve(s.wt, git(s.wt, 'rev-parse', '--git-common-dir')));
  assert.notEqual(common(a), common(b));
  assertObjectAbsent(b.wt, aOnlyCommit);
  assert.equal(git(b.repo, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD');
  assert.equal(git(b.repo, 'rev-parse', 'HEAD'), b.base);
  assert.equal(git(b.repo, 'rev-parse', 'main'), b.base);
  assert.equal(git(b.wt, 'rev-parse', 'HEAD'), b.head);
  assert.equal(git(b.wt, 'rev-parse', 'HEAD^'), b.c1);
  assert.equal(git(b.wt, 'rev-parse', 'HEAD^^'), b.base);
  assert.equal(git(b.wt, 'ls-files', '--stage').includes('only-a.txt'), false);
  assert.doesNotMatch(git(b.repo, 'config', '--local', '--list'), /audit\.fixture=/);
  assert.equal(b.head, a.head);
  assert.ok(fs.readFileSync(path.join(a.wt, '.git'), 'utf8').includes(a.repo));
  assert.ok(fs.readFileSync(path.join(b.wt, '.git'), 'utf8').includes(b.repo));
});

test('agy Herdr fixtures isolate states across concurrent launches and malformed input', async t => {
  const a = scenario(t);
  const b = scenario(t);
  const command = ['pane', 'read', PANE, '--source', 'visible'];
  const launch = s => new Promise((resolve, reject) => {
    const child = spawn(path.join(s.bin, 'herdr'), command, { env: s.env });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', chunk => { stdout += chunk; });
    child.stderr.on('data', chunk => { stderr += chunk; });
    child.on('error', reject);
    child.on('close', (status, signal) => resolve({ status, signal, stdout, stderr, pid: child.pid }));
  });
  a.editPane(p => { p.input = 'only-a'; });
  b.editPane(p => { p.input = 'only-b'; });
  const [ar, br] = await Promise.all([launch(a), launch(b)]);
  assert.equal(ar.status, 0, ar.stderr);
  assert.equal(br.status, 0, br.stderr);
  assert.notEqual(ar.pid, br.pid);
  assert.match(ar.stdout, /only-a/);
  assert.doesNotMatch(ar.stdout, /only-b/);
  assert.match(br.stdout, /only-b/);
  assert.doesNotMatch(br.stdout, /only-a/);
  fs.writeFileSync(a.statePath, '{malformed');
  const broken = await launch(a);
  assert.notEqual(broken.status, 0);
  assert.equal(broken.signal, null);
  const again = await launch(b);
  assert.equal(again.status, 0, again.stderr);
  assert.match(again.stdout, /only-b/);
});

test('agy Herdr launcher keeps a real child for each CLI call', t => {
  const s = scenario(t, { traceHerdr: true });
  const before = s.herdrState().calls.length;
  const r = spawnSync(path.join(s.bin, 'herdr'), ['pane', 'read', PANE], { env: s.env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(s.herdrState().calls.length, before + 1);
  const trace = path.join(s.dir, 'herdr-processes.jsonl');
  if (bunAvailable) {
    assert.ok(fs.existsSync(trace), 'fixture CLI did not record its real child process');
    const rows = fs.readFileSync(trace, 'utf8').trim().split('\n').map(JSON.parse);
    assert.equal(rows.length, before + 1);
    assert.equal(rows.at(-1).pid, r.pid);
    assert.deepEqual(rows.at(-1).argv, ['pane', 'read', PANE]);
    assert.match(rows.at(-1).runtime, /bun/);
  } else {
    assert.equal(fs.realpathSync(path.join(s.bin, 'herdr')), path.join(fakeDir, 'fake-herdr-pane.cjs'));
    assert.ok(r.pid > 0);
  }
});

test('agy Herdr Node fallback keeps the same CLI state transition', t => {
  const s = scenario(t, { herdrRuntime: 'node' });
  assert.equal(fs.realpathSync(path.join(s.bin, 'herdr')), path.join(fakeDir, 'fake-herdr-pane.cjs'));
  const r = s.run();
  assertDispatched(s, r, 1);
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter'],
    ['pane', 'send-text', PANE, promptFor(s, 1)], ['pane', 'send-keys', PANE, 'Enter']]);
});

test('agy Herdr child timeout terminates its direct child', t => {
  const s = scenario(t);
  s.editPane(p => { p.input = '/clear'; });
  s.setScenario({ slowClearGuardGet: 2 });
  const r = spawnSync(path.join(s.bin, 'herdr'), ['agent', 'get', 'agy-auditor'],
    { env: s.env, encoding: 'utf8', timeout: 100 });
  assert.equal(r.error?.code, 'ETIMEDOUT');
  assert.equal(r.signal, 'SIGTERM');
  assert.throws(() => process.kill(r.pid, 0), { code: 'ESRCH' });
});

test('agy Bun probe is bounded and reports a hung executable', t => {
  const dir = realTmpDir('mado-i1132-probe-');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const bun = path.join(dir, 'bun');
  fs.writeFileSync(bun, '#!/bin/sh\nexec sleep 5\n', { mode: 0o755 });
  const r = runHungBunProbe(import.meta.url,
    { env: { ...process.env, PATH: `${dir}:${process.env.PATH}` }, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.error, undefined, `module load hung: ${out(r)}`);
  assert.notEqual(r.status, 0, 'a hung Bun probe silently selected Node');
  assert.match(r.stderr, /Bun version probe timed out/);
});

test('agy Node diagnostic selection names its runtime', t => {
  const dir = realTmpDir('mado-i1132-node-');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const r = runNodeDiagnostic(import.meta.url,
    { env: { ...process.env, MADO_AGY_FIXTURE_RUNTIME: 'node', PATH: `${dir}:${process.env.PATH}` }, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.status, 0, out(r));
  assert.match(r.stderr, /agy fixture runtime: Node v\d+/);
  assert.deepEqual(r.validation, { accepted: true, reason: null }, 'the real diagnostic call accepted no selected inner test');
  assert.deepEqual(r.inner, { identity: 'i1132 replacement inner context sentinel', pass: 1, fail: 0, skipped: false, complete: true });
});

// The inner test exists only in the selected child. Its diagnostic is emitted by the body, not module loading.
if (process.env.MADO_AGY_REPLACEMENT_INNER_NONCE) {
  test('i1132 replacement inner context sentinel', () => {
    console.error(`agy-inner-selected ${process.env.MADO_AGY_REPLACEMENT_INNER_NONCE}`);
  });
}

test('i1132 replacement child test runs with an isolated Node environment', t => {
  const nonce = crypto.randomUUID();
  const inherited = { ...process.env, NODE_TEST_CONTEXT: 'inherited-parent-context' };
  const childEnv = { ...inherited, MADO_AGY_FIXTURE_RUNTIME: 'node', MADO_AGY_REPLACEMENT_INNER_NONCE: nonce };
  delete childEnv.NODE_TEST_CONTEXT;
  const before = { ...process.env };
  const r = spawnSync(process.execPath, ['--test', '--test-reporter=tap', '--test-name-pattern=^i1132 replacement inner context sentinel$', fileURLToPath(import.meta.url)],
    { env: childEnv, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.error, undefined, `selected child failed to complete: ${out(r)}`);
  assert.equal(r.status, 0, out(r));
  assert.match(r.stdout, new RegExp(`agy-inner-selected ${esc(nonce)}`));
  assert.deepEqual({ ...process.env }, before, 'child selection changed the parent environment');
});

test('i1132 replacement private hook cleans nonce directories on success and failure', t => {
  const root = realTmpDir('mado-i1132-hook-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const before = { ...process.env };
  for (const throws of [false, true]) {
    const nonce = crypto.randomUUID();
    const hookDir = path.join(root, `nonce-${nonce}`);
    const env = { ...process.env, MADO_FIXTURE_AGY_HOOK_DIR: hookDir, MADO_FIXTURE_AGY_HOOK_NONCE: nonce };
    const r = spawnSync(process.execPath, ['--require', privateHerdr, '-e', throws ? 'throw new Error("injected child failure")' : 'process.stdout.write("child body ran\\n")'],
      { env, encoding: 'utf8', timeout: 4000 });
    assert.equal(r.error, undefined, `private hook child did not complete: ${out(r)}`);
    assert.equal(r.status, throws ? 1 : 0, out(r));
    assert.match(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`), 'private hook did not run its cleanup');
    if (throws) assert.match(r.stderr, /injected child failure/);
    else assert.equal(r.stdout, 'child body ran\n');
    assert.equal(fs.existsSync(hookDir), false, `private hook left ${hookDir}`);
    assert.deepEqual({ ...process.env }, before, 'a child run changed the parent environment');
  }
  assert.deepEqual(fs.readdirSync(root), [], 'private hook left a nonce or temporary file');
});

const INNER_ID = 'i1132 replacement inner context sentinel';
const privateProbe = createRequire(import.meta.url)(privateHerdr);
const hookChild = (hookDir, nonce, body) => spawnSync(process.execPath,
  ['--require', privateHerdr, '-e', body],
  { env: { ...process.env, MADO_FIXTURE_AGY_HOOK_DIR: hookDir, MADO_FIXTURE_AGY_HOOK_NONCE: nonce }, encoding: 'utf8', timeout: 4000 });

test('i1132 replacement hung Bun helper probes despite inherited explicit Node mode', t => {
  const dir = realTmpDir('mado-i1132-hung-child-');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  fs.writeFileSync(path.join(dir, 'bun'), '#!/bin/sh\nexec sleep 5\n', { mode: 0o755 });
  const before = { ...process.env };
  const r = runHungBunProbe(import.meta.url,
    { env: { ...process.env, MADO_AGY_FIXTURE_RUNTIME: 'node', PATH: `${dir}:${process.env.PATH}` }, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.error, undefined, out(r));
  assert.equal(r.signal, null, out(r));
  assert.notEqual(r.status, 0, 'the hung Bun probe inherited explicit Node selection');
  assert.match(r.stderr, /Bun version probe timed out/);
  assert.deepEqual({ ...process.env }, before, 'hung probe changed the parent environment');
});

test('i1132 replacement diagnostic executes exact innermost child once with a real hook', t => {
  const root = realTmpDir('mado-i1132-inner-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  const before = { ...process.env };
  const r = runNodeDiagnostic(import.meta.url, { env: { ...process.env, NODE_TEST_CONTEXT: 'inherited-parent-context',
    MADO_FIXTURE_AGY_HOOK_DIR: hookDir, MADO_FIXTURE_AGY_HOOK_NONCE: nonce }, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.error, undefined, out(r));
  assert.equal(r.status, 0, out(r));
  assert.deepEqual(r.inner, { identity: INNER_ID, pass: 1, fail: 0, skipped: false, complete: true }, 'the innermost selected result was not verified');
  assert.deepEqual(r.validation, { accepted: true, reason: null });
  assert.match(r.stdout, new RegExp(`^ok 1 - ${esc(INNER_ID)}$`, 'm'));
  assert.match(r.stderr, /agy fixture runtime: Node v\d+/);
  assert.match(r.stderr, new RegExp(`agy-inner-selected ${esc(nonce)}`));
  assert.match(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`));
  assert.equal(fs.existsSync(hookDir), false, 'the selected child left its hook directory');
  assert.deepEqual({ ...process.env }, before, 'diagnostic child changed the parent environment');
});

test('i1132 replacement wrong innermost name is rejected despite child exit zero', t => {
  const root = realTmpDir('mado-i1132-wrong-name-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  const wrong = 'i1132 replacement nonexistent inner identity';
  const before = { ...process.env };
  const r = runNodeDiagnostic(import.meta.url, { env: { ...process.env, NODE_TEST_CONTEXT: 'inherited-parent-context',
    MADO_FIXTURE_AGY_HOOK_DIR: hookDir, MADO_FIXTURE_AGY_HOOK_NONCE: nonce }, encoding: 'utf8', timeout: 4000 }, wrong);
  assert.equal(r.status, 0, `the negative control did not expose Node's zero-exit skip: ${out(r)}`);
  assert.deepEqual(r.validation, { accepted: false, reason: 'identity' });
  assert.equal(r.inner?.pass, 0);
  assert.doesNotMatch(r.stdout, new RegExp(`^ok 1 - ${esc(wrong)}$`, 'm'));
  assert.equal(fs.existsSync(hookDir), false);
  assert.deepEqual({ ...process.env }, before);
});

test('i1132 replacement inner validator rejects each missing fact', () => {
  assert.equal(typeof privateProbe.validateSelectedNodeResult, 'function', 'private inner-result validator is absent');
  const exact = { identity: INNER_ID, pass: 1, fail: 0, skipped: false, complete: true };
  assert.deepEqual(privateProbe.validateSelectedNodeResult(exact, INNER_ID), { accepted: true, reason: null });
  for (const [field, value, reason] of [
    ['identity', 'other test', 'identity'], ['pass', 0, 'pass'], ['fail', 1, 'fail'],
    ['skipped', true, 'skipped'], ['complete', false, 'complete'],
  ]) {
    assert.deepEqual(privateProbe.validateSelectedNodeResult({ ...exact, [field]: value }, INNER_ID),
      { accepted: false, reason }, `${field} was not required`);
  }
  assert.deepEqual(privateProbe.validateSelectedNodeResult({}, INNER_ID), { accepted: false, reason: 'complete' });
});

test('i1132 replacement inner TAP parser rejects contradictory status and ordinal', () => {
  assert.equal(typeof privateProbe.parseSelectedTap, 'function', 'private inner TAP parser is absent');
  const exact = ['TAP version 13', `# Subtest: ${INNER_ID}`, `ok 1 - ${INNER_ID}`,
    '1..1', '# tests 1', '# pass 1', '# fail 0', '# cancelled 0', '# skipped 0', '# todo 0', ''].join('\n');
  assert.deepEqual(privateProbe.validateSelectedNodeResult(privateProbe.parseSelectedTap(exact), INNER_ID),
    { accepted: true, reason: null });
  for (const mutated of [exact.replace(`ok 1 - ${INNER_ID}`, `not ok 1 - ${INNER_ID}`),
    exact.replace(`ok 1 - ${INNER_ID}`, `ok 2 - ${INNER_ID}`),
    exact.replace(`# Subtest: ${INNER_ID}`, '# Subtest: wrong identity')]) {
    assert.deepEqual(privateProbe.validateSelectedNodeResult(privateProbe.parseSelectedTap(mutated), INNER_ID),
      { accepted: false, reason: 'complete' }, 'contradictory inner TAP was accepted');
  }
});

test('i1132 replacement normal Herdr CLI ignores private hook environment', t => {
  const s = scenario(t, { traceHerdr: true });
  const root = realTmpDir('mado-i1132-cli-hook-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const hookDir = path.join(root, 'nonce-cli');
  const args = ['pane', 'read', PANE, '--source', 'visible'];
  const before = s.herdrState().calls.length;
  const ordinary = spawnSync(path.join(s.bin, 'herdr'), args, { env: s.env, encoding: 'utf8', timeout: 4000 });
  assert.equal(ordinary.status, 0, out(ordinary));
  const withFlags = spawnSync(path.join(s.bin, 'herdr'), args, { env: { ...s.env, MADO_FIXTURE_AGY_HOOK_DIR: hookDir,
    MADO_FIXTURE_AGY_HOOK_NONCE: 'cli' }, encoding: 'utf8', timeout: 4000 });
  assert.equal(withFlags.status, 0, out(withFlags));
  assert.equal(withFlags.stdout, ordinary.stdout, 'hook flags changed the fake pane response');
  assert.equal(s.herdrState().calls.length, before + 2, 'hook flags bypassed the fake pane');
  assert.doesNotMatch(withFlags.stderr, /agy-private-hook-cleaned/);
  assert.equal(fs.existsSync(hookDir), false);
  if (bunAvailable) {
    const rows = fs.readFileSync(path.join(s.dir, 'herdr-processes.jsonl'), 'utf8').trim().split('\n').map(JSON.parse);
    assert.equal(rows.length, before + 2);
    assert.deepEqual(rows.at(-1).argv, args);
  }
});

test('i1132 replacement hook cleans only its owned nonce and preserves a sibling', t => {
  const root = realTmpDir('mado-i1132-owned-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const sibling = path.join(root, 'nonce-sibling');
  fs.mkdirSync(sibling);
  const siblingFile = path.join(sibling, 'keep');
  fs.writeFileSync(siblingFile, 'keep-sibling-bytes');
  const before = { ...process.env };
  for (const throws of [false, true]) {
    const nonce = crypto.randomUUID();
    const hookDir = path.join(root, `nonce-${nonce}`);
    const r = hookChild(hookDir, nonce, throws ? 'throw new Error("owned child failure")' : 'process.stdout.write("owned child success")');
    assert.equal(r.status, throws ? 1 : 0, out(r));
    assert.match(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`));
    assert.equal(fs.existsSync(hookDir), false);
    assert.equal(fs.readFileSync(siblingFile, 'utf8'), 'keep-sibling-bytes');
    assert.deepEqual({ ...process.env }, before);
  }
});

test('i1132 replacement preexisting hook target is refused without deletion', t => {
  const root = realTmpDir('mado-i1132-preexisting-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  fs.mkdirSync(hookDir);
  const sentinel = path.join(hookDir, 'keep');
  fs.writeFileSync(sentinel, 'preexisting-bytes');
  const before = fs.lstatSync(hookDir);
  const r = hookChild(hookDir, nonce, 'process.stdout.write("should not run")');
  assert.notEqual(r.status, 0, out(r));
  assert.match(r.stderr, /hook target already exists/);
  assert.doesNotMatch(r.stderr, /agy-private-hook-cleaned/);
  assert.equal(r.stdout, '');
  assert.equal(fs.readFileSync(sentinel, 'utf8'), 'preexisting-bytes');
  const after = fs.lstatSync(hookDir);
  assert.equal(after.ino, before.ino);
  assert.equal(after.mode, before.mode);
});

test('i1132 replacement wrong nonce and invalid parent preserve neighboring content', t => {
  const root = realTmpDir('mado-i1132-bad-hook-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const neighbor = path.join(root, 'neighbor');
  fs.writeFileSync(neighbor, 'neighbor-bytes');
  const wrong = path.join(root, 'nonce-A');
  const mismatch = hookChild(wrong, 'B', 'process.stdout.write("should not run")');
  assert.notEqual(mismatch.status, 0, out(mismatch));
  assert.match(mismatch.stderr, /hook nonce does not match directory/);
  assert.doesNotMatch(mismatch.stderr, /agy-private-hook-cleaned/);
  assert.equal(fs.existsSync(wrong), false);
  const parentFile = path.join(root, 'ordinary-file');
  fs.writeFileSync(parentFile, 'parent-bytes');
  const badPath = path.join(parentFile, 'nonce-C');
  const invalid = hookChild(badPath, 'C', 'process.stdout.write("should not run")');
  assert.notEqual(invalid.status, 0, out(invalid));
  assert.match(invalid.stderr, /hook parent is not a directory/);
  assert.doesNotMatch(invalid.stderr, /agy-private-hook-cleaned/);
  assert.equal(fs.readFileSync(neighbor, 'utf8'), 'neighbor-bytes');
  assert.equal(fs.readFileSync(parentFile, 'utf8'), 'parent-bytes');
  assert.deepEqual(fs.readdirSync(root).sort(), ['neighbor', 'ordinary-file']);
});

test('i1132 replacement hook refuses a replacement directory at exit', t => {
  const root = realTmpDir('mado-i1132-replaced-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  const moved = path.join(root, 'owned-moved');
  const body = `const fs=require('node:fs');fs.renameSync(${JSON.stringify(hookDir)},${JSON.stringify(moved)});`
    + `fs.mkdirSync(${JSON.stringify(hookDir)});fs.writeFileSync(${JSON.stringify(path.join(hookDir, 'keep'))},'replacement-bytes');`;
  const r = hookChild(hookDir, nonce, body);
  assert.doesNotMatch(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`));
  assert.match(r.stderr, /hook ownership lost/);
  assert.equal(fs.readFileSync(path.join(hookDir, 'keep'), 'utf8'), 'replacement-bytes');
  assert.equal(fs.readFileSync(path.join(moved, 'nonce'), 'utf8'), nonce);
  assert.notEqual(fs.lstatSync(hookDir).ino, fs.lstatSync(moved).ino);
});

test('i1132 replacement hook refuses a symlink to its moved original', t => {
  const root = realTmpDir('mado-i1132-symlink-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  const moved = path.join(root, 'owned-moved');
  const body = `const fs=require('node:fs');fs.renameSync(${JSON.stringify(hookDir)},${JSON.stringify(moved)});`
    + `fs.writeFileSync(${JSON.stringify(path.join(moved, 'keep'))},'target-bytes');`
    + `fs.symlinkSync(${JSON.stringify(moved)},${JSON.stringify(hookDir)});`;
  const r = hookChild(hookDir, nonce, body);
  assert.doesNotMatch(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`));
  assert.match(r.stderr, /hook ownership lost/);
  assert.equal(fs.lstatSync(hookDir).isSymbolicLink(), true);
  assert.equal(fs.readFileSync(path.join(moved, 'keep'), 'utf8'), 'target-bytes');
  assert.equal(fs.readFileSync(path.join(moved, 'nonce'), 'utf8'), nonce);
});

const promptFor = (s, n, dirOf = s.agyDir) => {
  const a = s.attempt(n, dirOf);
  return `Final audit round ${ROUND} at head ${s.head}: read and follow ${a.request} with the file read tool (no shell commands). `
    + `Write your report only to ${a.report}, with exactly one line Report-Task: ${ROUND}-agy${n}.`;
};
function assertDispatched(s, r, n, { head = s.head, dirOf = s.agyDir } = {}) {
  assert.equal(r.status, 0, out(r));
  assert.deepEqual(r.stdout.trim().split('\n'), [
    `dispatched ${ROUND} @ ${head}: agy-auditor acknowledged (attempt ${n} of 2)`,
    `report: agy-auditor ${s.attempt(n, dirOf).report}`,
    `report-task: ${ROUND}-agy${n}`,
  ], out(r));
}
// One acknowledged attempt, then the turn ends so the pane is idle again.
function dispatchAndFinish(s, n, over = {}, { dirOf = s.agyDir, report = null } = {}) {
  const r = s.run(over);
  assertDispatched(s, r, n, { head: over.head ?? s.head, dirOf });
  s.finishTurn(report, n);
  return r;
}
function assertRefused(r, reason, { usage = false, label = '' } = {}) {
  assert.equal(r.status, 2, `${label}\n${out(r)}`);
  if (!usage) assert.match(r.stderr, /^dispatch-agy-audit: refused: /m, `${label}\n${out(r)}`);
  assert.match(r.stderr, reason, `${label}\n${out(r)}`);
  assert.doesNotMatch(r.stdout, /^dispatched /m, label);
}
const NOT_DONE = new RegExp(`^NOT DONE ${ROUND}: agy-auditor not acknowledged \\((.+)\\)$`, 'm');
// Refused before any write: the agy dir, the record dir and herdr's state-changing calls are unchanged (D5).
function assertConserved(s, run, reason, { usage = false, label = '', dirOf = s.agyDir } = {}) {
  const before = s.snapshot(dirOf);
  const r = run();
  assertRefused(r, reason, { usage, label });
  assert.deepEqual(s.snapshot(dirOf), before, `${label}: a refusal changed the agy dir, the record dir or the pane`);
  noLeak(r, label);
  return r;
}

// ---------------------------------------------------------------------------------------------------------------
// The synthesis request template.

test('i1005 T1 the synthesis template has exactly the eleven placeholders, each at least once', () => {
  const text = readText(templatePath, 'the synthesis template');
  const found = [...new Set((text.match(/\{\{[^}]*\}\}/g) || []).map(p => p.slice(2, -2)))].sort();
  assert.deepEqual(found, [...PLACEHOLDERS].sort());
});

test('i1005 T2 the filled request round-trips to the template (no placeholder left, none swapped)', t => {
  const s = scenario(t);
  dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  const filled = readText(a.request, 'the filled synthesis request');
  assert.ok(!filled.includes('{{'), 'a placeholder was left unfilled');
  const values = { ROUND, HEAD: s.head, BASE: s.base, TREE: a.tree, AUDIT_REQUEST: a.requests.gpt, OPUS_AUDIT_REQUEST: a.requests.opus,
    GPT_REPORT: a.stage1.gpt, OPUS_REPORT: a.stage1.opus, DIFF: a.diff, REPORT: a.report, REPORT_TASK: `${ROUND}-agy1` };
  let back = filled;
  for (const [key, value] of Object.entries(values).sort((x, y) => y[1].length - x[1].length)) back = back.split(value).join(`{{${key}}}`);
  assert.equal(back, readText(templatePath, 'the synthesis template'));
});

test('i1005 T3 the filled request carries the rules and the report shape, and names only round files', t => {
  const s = scenario(t);
  dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  const raw = readText(a.request, 'the filled synthesis request');
  const text = raw.replace(/\s+/g, ' ');
  for (const re of [/CONFIRMED/, /REFUTED/, /UNVERIFIABLE/, new RegExp(esc(`${a.tree}/docs/agents/audit-dimensions.md`)), /no shell commands/i, /file read tool/i,
    new RegExp(`Report-Task: ${ROUND}-agy1\\b`), /STAGE1 gpt=/, /COUNT C/, /BLOCKING C/, /VERDICT/, new RegExp(`\\bonly\\b.{0,80}${esc(a.report)}`, 'i')]) {
    assert.match(text, re);
  }
  // Every absolute path the auditor is told to read lies in this attempt's round folder; it may write only the report.
  const paths = [...raw.matchAll(/(\/[^\s`'")]+)/g)].map(m => m[1].replace(/[.,:;]+$/, ''));
  for (const p of paths) assert.ok(p.startsWith(a.round + '/') || p === a.report || p.startsWith(a.tree), `the request names ${p} outside the round folder`);
  assert.ok(!raw.includes(s.wt), 'the request names the task worktree, which the auditor cannot read');
});

// ---------------------------------------------------------------------------------------------------------------
// Dispatch.

test('i1005 D1 happy path: round files, /clear, the prompt with Enter, the acknowledgment and the record', t => {
  const s = scenario(t);
  const r = s.run();
  assertDispatched(s, r, 1);
  noLeak(r, 'D1');
  const a = s.attempt(1);
  const round = files(a.round).filter(f => !f.startsWith('tree/'));
  assert.deepEqual(round, ['diff.patch', 'prompt.txt', 'request.md', `stage1/gpt-report/${ROUND}.md`, `stage1/gpt-request/${path.basename(s.requests['gpt-auditor'])}`,
    `stage1/opus-report/${ROUND}.md`, `stage1/opus-request/${path.basename(s.requests['opus-auditor'])}`].sort());
  for (const name of AUDITORS) {
    assert.equal(readText(a.stage1[SHORT[name]], `${name} report copy`), fs.readFileSync(s.reports[name], 'utf8'));
    assert.equal(readText(a.requests[SHORT[name]], `${name} request copy`), fs.readFileSync(s.requests[name], 'utf8'));
  }
  assert.equal(fs.existsSync(a.report), false, 'the dispatcher wrote the report');
  const prompt = promptFor(s, 1);
  assert.equal(readText(a.prompt, 'the prompt file'), prompt);
  // Exactly: /clear typed, Enter, the prompt typed, Enter; never herdr agent prompt (it presses Enter whatever is on
  // the screen, and approves a card herdr shows as done; fix2 probe).
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter'],
    ['pane', 'send-text', PANE, prompt], ['pane', 'send-keys', PANE, 'Enter']]);
  assert.ok(!s.calls().some(a => a[0] === 'agent' && a[1] === 'prompt'), 'herdr agent prompt was used');
  const p = s.herdrState().panes[PANE];
  assert.deepEqual(p.conversation, [prompt], 'the earlier conversation was not cleared, or the prompt was not submitted');
  assert.equal(p.agent.status, 'working');
  const rec = s.finalRecord();
  assert.equal(rec.task, ROUND);
  assert.equal(rec.head, s.head);
  assert.equal(rec.attempts.length, 1);
  const at = rec.attempts[0];
  assert.equal(at.head, s.head);
  assert.equal(at.report, a.report);
  assert.equal(at.report_task, `${ROUND}-agy1`);
  assert.equal(at.round_dir, a.round);
  assert.equal(at.pane, PANE);
  assert.deepEqual(at.stage1, { gpt: s.reports['gpt-auditor'], opus: s.reports['opus-auditor'] });
  assert.match(at.dispatched_at, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  assert.equal(at.acked, true);
  for (const c of s.calls()) assert.ok(!c.join(' ').includes(SKIP_FLAG), 'the skip-permissions flag reached herdr');
});

test('i1005 D2 the diff file is the real range and a configured diff.external never runs', t => {
  const s = scenario(t);
  const ext = path.join(s.dir, 'ext.sh');
  const marker = path.join(s.dir, 'MARKER');
  fs.writeFileSync(ext, `#!/bin/sh\ntouch '${marker}'\necho EXT\n`, { mode: 0o755 });
  git(s.wt, 'config', 'diff.external', ext);
  dispatchAndFinish(s, 1);
  const patch = readText(s.attempt(1).diff, 'the diff file');
  assert.ok(patch.includes('fix a'), 'the log of the range is in the file');
  assert.match(patch, /^-one$/m);
  assert.match(patch, /^\+two$/m);
  assert.ok(!patch.includes('EXT'), 'the external diff tool output is in the file');
  assert.equal(fs.existsSync(marker), false, 'the external diff tool ran');
});

test('i1005 D3 the diff file covers base..head, every commit of the range and only it', t => {
  const s = scenario(t);
  dispatchAndFinish(s, 1);
  const patch = readText(s.attempt(1).diff, 'the diff file');
  for (const text of ['add b', 'fix a', 'src/b.txt', 'src/a.txt']) assert.ok(patch.includes(text), text);
  const narrow = scenario(t);
  dispatchAndFinish(narrow, 1, { base: narrow.c1 });
  const inner = readText(narrow.attempt(1).diff, 'the diff file');
  assert.ok(inner.includes('fix a') && inner.includes('src/a.txt'), inner);
  assert.ok(!inner.includes('src/b.txt') && !inner.includes('add b'), 'a commit before --base is in the file');
});

test('i1005 D4 the tree is the head\'s tracked files only (no untracked file, no .git, head content)', t => {
  const s = scenario(t);
  fs.writeFileSync(path.join(s.wt, 'src', 'a.txt'), 'dirty, not committed\n');
  dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  assert.deepEqual(files(a.tree), ['src/a.txt', 'src/b.txt']);
  assert.equal(readText(path.join(a.tree, 'src', 'a.txt'), 'tree a.txt'), 'two\n');
});

const USAGE = /usage: dispatch-agy-audit\.sh/;
const editRecord = (s, fn) => { const rec = s.stage1Record(); fn(rec); s.writeStage1(rec); };
const editReport = (s, name, fn, mtime) => s.writeReport(name, fn(s.stage1Text(name)), mtime);
const tmpAgyDir = (s, prefix) => {
  const dir = fs.mkdtempSync(prefix);
  s.cleanup(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
};
const settingsPath = s => path.join(s.agyDir, 'agy-auditor-settings.json');
const editSettings = (s, fn) => { const j = JSON.parse(fs.readFileSync(settingsPath(s), 'utf8')); fn(j); fs.writeFileSync(settingsPath(s), JSON.stringify(j, null, 2) + '\n'); };
const REFUSALS = [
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
for (const row of REFUSALS) {
  test(`i1005 D5 refused, nothing written or typed: ${row.name}`, t => {
    const s = scenario(t);
    const { over, argv, dirOf } = row.prep(s);
    assertConserved(s, () => (argv ? s.runArgs(argv) : s.run(over)), row.reason, { usage: row.usage, label: row.name, dirOf });
    assert.equal(fs.existsSync(s.finalPath), false, `${row.name}: a final record was written`);
  });
}

test('i1005 D6 /clear that leaves the conversation is refused: no round file, no prompt, no attempt counted', t => {
  const s = scenario(t, { scenario: { clearFails: true } });
  const before = listing(s.agyDir);
  const r = s.run();
  assertRefused(r, /clear/, { label: 'D6' });
  assert.deepEqual(listing(s.agyDir), before, 'a refused dispatch wrote round files');
  assert.equal(fs.existsSync(s.finalPath), false);
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter']]);
  s.setScenario({});
  dispatchAndFinish(s, 1);
});

test('i1005 D7 attempts go 1 -> 2 -> refused (ask the owner); a new head starts at 1 and moves the old files aside', t => {
  const s = scenario(t);
  dispatchAndFinish(s, 1, {}, { report: 'attempt 1 report\n' });
  const second = dispatchAndFinish(s, 2);
  noLeak(second, 'D7 run 2');
  const before = fs.readFileSync(s.finalPath);
  assertConserved(s, () => s.run(), /ask the owner/, { label: 'D7 run 3' });
  assert.deepEqual(fs.readFileSync(s.finalPath), before, 'a refused third attempt changed the record');
  assert.deepEqual(s.finalRecord().attempts.map(a => a.report_task), [`${ROUND}-agy1`, `${ROUND}-agy2`]);

  const head1 = s.head;
  fs.writeFileSync(path.join(s.wt, 'src', 'a.txt'), 'three\n');
  git(s.wt, 'commit', '-q', '-am', 'fix2');
  const head2 = git(s.wt, 'rev-parse', 'HEAD');
  s.writeStage1(s.stage1Record(head2));
  for (const name of AUDITORS) s.writeReport(name, s.stage1Text(name, head2));
  s.head = head2;
  const moved = s.run({ head: head2 });
  assertDispatched(s, moved, 1, { head: head2 });
  const a = s.attempt(1);
  const tag = head1.slice(0, 7);
  assert.equal(readText(`${a.report}.${tag}.prev`, 'the moved-aside head1 report'), 'attempt 1 report\n');
  assert.ok(fs.existsSync(path.join(`${a.round}.${tag}.prev`, 'request.md')), 'the head1 round folder was not moved aside');
  assert.ok(readText(a.request, 'the head2 request').includes(head2), 'the head2 request names head2');
  assert.equal(readText(path.join(a.tree, 'src', 'a.txt'), 'the head2 tree'), 'three\n');
  const rec = s.finalRecord();
  assert.deepEqual(rec.attempts.map(x => [x.head, x.report_task]), [[head2, `${ROUND}-agy1`]]);
});

test('i1005 D8 attempt numbering follows the oracle over generated outcome sequences (refusals never count)', t => {
  const OUTCOMES = ['acked', 'ignored', 'busy', 'clearFails'];
  for (let seed = 1; seed <= 5; seed++) {
    const rand = mulberry32(seed);
    const seq = Array.from({ length: 4 }, () => OUTCOMES[Math.floor(rand() * OUTCOMES.length)]);
    const s = scenario(t);
    let count = 0;
    for (const [i, outcome] of seq.entries()) {
      const label = `seed ${seed} sequence ${seq.join(',')} step ${i} (${outcome})`;
      s.setScenario(outcome === 'ignored' ? { onEnter: 'ignore' } : outcome === 'clearFails' ? { clearFails: true } : {});
      s.editPane(p => { p.agent.status = outcome === 'busy' ? 'working' : 'done'; p.conversation = ['earlier']; });
      const before = fs.existsSync(s.finalPath) ? fs.readFileSync(s.finalPath) : null;
      const r = s.run();
      if (outcome === 'busy' || outcome === 'clearFails' || count >= 2) {
        assert.equal(r.status, 2, `${label}\n${out(r)}`);
        if (outcome === 'acked' || outcome === 'ignored') assert.match(r.stderr, /ask the owner/, label);
        assert.deepEqual(fs.existsSync(s.finalPath) ? fs.readFileSync(s.finalPath) : null, before, `${label}: the record changed`);
        continue;
      }
      count += 1;
      if (outcome === 'acked') assertDispatched(s, r, count);
      else {
        assert.equal(r.status, 1, `${label}\n${out(r)}`);
        assert.match(r.stderr, NOT_DONE, label);
      }
      const attempts = s.finalRecord().attempts;
      assert.equal(attempts.length, count, label);
      assert.equal(attempts.at(-1).report_task, `${ROUND}-agy${count}`, label);
      assert.equal(attempts.at(-1).acked, outcome === 'acked', label);
    }
  }
});

test('i1005 D9(a) Enter taken but agy never reaches working: NOT DONE, files kept, acked false', t => {
  const s = scenario(t, { scenario: { onEnter: 'ignore' } });
  const r = s.run();
  assert.equal(r.status, 1, out(r));
  const m = NOT_DONE.exec(r.stderr);
  assert.ok(m, out(r));
  assert.match(m[1], /working/);
  noLeak(r, 'D9(a)');
  const a = s.attempt(1);
  for (const file of [a.diff, a.request, a.prompt, a.stage1.gpt]) assert.ok(fs.existsSync(file), `${file} kept`);
  const at = s.finalRecord().attempts;
  assert.equal(at.length, 1);
  assert.equal(at[0].acked, false);
  assert.ok(typeof at[0].reason === 'string' && at[0].reason.length > 0);
});

test('i1005 D9(b) a permission prompt after Enter: NOT DONE naming it, and Enter is never pressed again', t => {
  const s = scenario(t, { scenario: { onEnter: 'permission' } });
  const r = s.run();
  assert.equal(r.status, 1, out(r));
  assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', /permission prompt/);
  const enters = s.changing().filter(a => a[1] === 'send-keys');
  assert.equal(enters.length, 2, `Enter pressed ${enters.length} times (an Enter on the card would approve it): ${JSON.stringify(s.changing())}`);
  assert.equal(s.herdrState().panes[PANE].prompt, 'file', 'the permission card was answered');
  assert.equal(s.herdrState().panes[PANE].approved ?? 0, 0, 'the permission card was approved');
});

test('i1005 D9(c) the prompt never reaches the input box: NOT DONE, and no Enter after the prompt', t => {
  const s = scenario(t, { scenario: { promptDrops: true } });
  const r = s.run();
  assert.equal(r.status, 1, out(r));
  assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', /input box/);
  const c = s.changing();
  const at = c.findIndex(a => a[1] === 'send-text' && a[3] === promptFor(s, 1));
  assert.ok(at >= 0, JSON.stringify(c));
  assert.deepEqual(c.slice(at + 1), [], `something was sent after the prompt: ${JSON.stringify(c.slice(at + 1))}`);
});

test('i1005 D9(d) the prompt is submitted by exactly one Enter, sent only once the box holds exactly the prompt', t => {
  const s = scenario(t);
  assertDispatched(s, s.run(), 1);
  const c = s.changing();
  const at = c.findIndex(a => a[1] === 'send-text' && a[3] === promptFor(s, 1));
  assert.deepEqual(c.slice(at + 1), [['pane', 'send-keys', PANE, 'Enter']], JSON.stringify(c));
  // The Enter's own guard read came after the typing and showed the prompt in the box.
  const all = s.calls();
  const typed = all.findIndex(a => a[1] === 'send-text' && a[3] === promptFor(s, 1));
  const enter = all.findIndex((a, i) => i > typed && a[1] === 'send-keys');
  assert.ok(all.slice(typed + 1, enter).some(a => a[0] === 'pane' && a[1] === 'read'), `no pane read between the prompt and its Enter: ${JSON.stringify(all.slice(typed))}`);
});

test('i1005 D10 a lost agent name is restored with herdr agent rename before the prompt', t => {
  const s = scenario(t);
  s.editPane(p => { p.agent.name = null; });
  assertDispatched(s, s.run(), 1);
  const c = s.changing();
  const rename = c.findIndex(a => a[0] === 'agent' && a[1] === 'rename');
  const prompt = c.findIndex(a => a[1] === 'send-text' && a[3] !== '/clear');
  assert.deepEqual(c[rename], ['agent', 'rename', PANE, 'agy-auditor']);
  assert.ok(rename < prompt, JSON.stringify(c));
  assert.equal(s.herdrState().panes[PANE].agent.name, 'agy-auditor');
});

test('i1005 D11 a working pane after an unacknowledged attempt blocks the next one until the turn ends', t => {
  const s = scenario(t, { scenario: { onEnter: 'ignore' } });
  assert.equal(s.run().status, 1);
  s.editPane(p => { p.agent.status = 'working'; });
  s.setScenario({});
  assertConserved(s, () => s.run(), /working/, { label: 'D11' });
  s.finishTurn();
  assertDispatched(s, s.run(), 2);
});

test('i1005 D12 paths with a space, a quote and a $ survive the prompt', t => {
  const s = scenario(t, { wtParent: "w t'1$x", agyParent: "a b'c$d" });
  dispatchAndFinish(s, 1);
  const prompt = s.changing().find(a => a[1] === 'send-text' && a[3] !== '/clear')[3];
  assert.equal(prompt, promptFor(s, 1));
  assert.ok(prompt.includes(s.attempt(1).report));
  for (const stray of ['a', "b'c$d", 'w', "t'1$x", '1$x']) assert.equal(fs.existsSync(path.join(s.dir, stray)), false, `stray ${stray}`);
});

test('i1005 D13 the default agy dir is realpath(HOME/.mado)/herdr/agy-auditor', t => {
  const dir0 = realTmpDir('mado-i1005-adh-');
  t.after(() => fs.rmSync(dir0, { recursive: true, force: true }));
  const agyDir = path.join(dir0, 'real-mado', 'herdr', 'agy-auditor');
  fs.mkdirSync(agyDir, { recursive: true });
  const s = scenario(t, { agyDir });
  fs.symlinkSync(path.join(dir0, 'real-mado'), path.join(s.home, '.mado'));
  dispatchAndFinish(s, 1, { agyDir: null });
  assert.equal(s.finalRecord().attempts[0].report, s.attempt(1).report);
  assert.ok(!s.attempt(1).report.includes('/.mado/'));
});

test('i1005 D14 the default record dir is realpath(HOME/.mado)/herdr/delegator/dispatch', t => {
  const s = scenario(t);
  const realMado = path.join(s.dir, 'real-mado');
  const recordDir = path.join(realMado, 'herdr', 'delegator', 'dispatch');
  fs.mkdirSync(recordDir, { recursive: true });
  fs.symlinkSync(realMado, path.join(s.home, '.mado'));
  s.writeStage1(s.stage1Record(), path.join(recordDir, `${ROUND}-dispatch.json`));
  fs.rmSync(s.stage1Path);
  dispatchAndFinish(s, 1, { recordDir: null });
  const rec = readJSON(path.join(recordDir, `${ROUND}-final-dispatch.json`), 'the final record in the default dir');
  assert.equal(rec.attempts[0].report, s.attempt(1).report);
  assert.equal(fs.existsSync(s.finalPath), false);
});

test('i1005 D15 no stage-1 verdict or COUNT leaks into dispatch output (acked, not acked, refused)', t => {
  const s = scenario(t);
  noLeak(dispatchAndFinish(s, 1), 'acked');
  s.setScenario({ onEnter: 'ignore' });
  const notAcked = s.run();
  assert.equal(notAcked.status, 1, out(notAcked));
  noLeak(notAcked, 'not acked');
  s.finishTurn();
  const owner = s.run();
  assertRefused(owner, /ask the owner/);
  noLeak(owner, 'ask the owner');
});

test('i1005 D16 the old per-round runner path is gone: no agy-audit-run.sh, no herdr pane run', t => {
  assert.equal(fs.existsSync(path.join(here, 'agy-audit-run.sh')), false, 'agy-audit-run.sh is still in scripts/');
  const text = fs.readFileSync(helper, 'utf8');
  assert.ok(!/agy-audit-run|"pane", "run"/.test(text), 'the dispatcher still runs a command in the pane');
  const s = scenario(t);
  dispatchAndFinish(s, 1);
  assert.ok(!s.calls().some(a => a[0] === 'pane' && a[1] === 'run'), 'herdr pane run was called');
});

// fix1 dry run (2026-12-03): the live w1:pF had a 2-row viewport, where agy cannot draw its input box.
test('i1005 D17 a pane too short for agy (2 rows) is refused with the rows and the fix; nothing written or typed', t => {
  const s = scenario(t);
  s.editPane(p => { p.rows = 2; });
  const r = assertConserved(s, () => s.run(), /2 rows.*at least 10|at least 10.*2 rows/, { label: 'D17' });
  assert.match(r.stderr, /herdr pane resize|zoom/);
  assert.equal(fs.existsSync(s.finalPath), false);
  s.editPane(p => { p.rows = 10; });
  dispatchAndFinish(s, 1);
});

test('i1005 D18 a prompt that agy output pushed off a 12-row screen is still acknowledged (recent buffer)', t => {
  const s = scenario(t, { scenario: { workLines: 30 } });
  s.editPane(p => { p.rows = 12; });
  assertDispatched(s, s.run(), 1);
  assert.equal(s.finalRecord().attempts[0].acked, true);
});

// fix1 live run (2026-12-03): agy draws a submitted prompt a moment later; reads in between show neither the box text
// nor the conversation. The dispatcher waits for the acknowledgment and never sends a second Enter.
test('i1005 D19 a submitted prompt that agy draws late is acknowledged, with no second Enter', t => {
  const s = scenario(t, { scenario: { renderLag: 4 } });
  assertDispatched(s, s.run(), 1);
  const c = s.changing();
  assert.equal(c.filter(a => a[1] === 'send-keys').length, 2, JSON.stringify(c));
  assert.deepEqual(c.at(-1), ['pane', 'send-keys', PANE, 'Enter'], `something followed the prompt's Enter: ${JSON.stringify(c)}`);
});

// fix2 (gpt F1): the stage-1 auditors' real VERDICT layout (`VERDICT   audit · <round> @ <head7>   (range <base7>..<head7>)
// tier …`) is accepted: the head field is the token after `@`.
test('i1005 D20 stage-1 VERDICT lines in the auditors\' real layout are accepted', t => {
  const s = scenario(t);
  for (const name of AUDITORS) {
    const text = s.stage1Text(name).replace(/^VERDICT .*$/m,
      `VERDICT   audit · ${ROUND} @ ${s.head.slice(0, 7)}   (range ${s.base.slice(0, 7)}..${s.head.slice(0, 7)})   tier High — STAGE1TOKEN-${name}`);
    s.writeReport(name, text);
  }
  assertDispatched(s, s.run(), 1);
});

// fix2 (opus M3): a failure while writing the round inputs after /clear is attempt n, not acknowledged, with the
// reason in the record and a NOT DONE line (no traceback); nothing is typed after /clear, and the next run is attempt
// n+1 (the partial round folder belongs to a recorded attempt, so it is not "already there").
function assertWriteFailure(s, r, why) {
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
test('i1005 D21 rounds/ unusable after /clear: NOT DONE attempt 1 recorded; the next run is attempt 2', t => {
  const s = scenario(t);
  const rounds = path.join(s.agyDir, 'rounds');
  fs.rmSync(rounds, { recursive: true, force: true });
  fs.writeFileSync(rounds, 'not a folder\n');
  assertWriteFailure(s, s.run(), /round inputs/);
  fs.rmSync(rounds);
  fs.mkdirSync(rounds);
  s.editPane(p => { p.agent.status = 'done'; });
  assertDispatched(s, s.run(), 2);
});
test('i1005 D22 a copy failing after the tree snapshot: NOT DONE attempt 1 recorded; the partial folder does not block attempt 2', t => {
  const s = scenario(t);
  const req = s.requests['opus-auditor'];
  fs.chmodSync(req, 0o000);
  s.cleanup(() => fs.chmodSync(req, 0o644));
  assertWriteFailure(s, s.run(), /round inputs/);
  assert.ok(fs.existsSync(s.attempt(1).tree), 'the scenario should fail after the snapshot');
  fs.chmodSync(req, 0o644);
  s.editPane(p => { p.agent.status = 'done'; });
  assertDispatched(s, s.run(), 2);
});

// fix2 (gpt F2): a permission card's default answer is Yes, so an Enter (or a typed 1/2) that lands on it approves it.
// herdr shows the live file read and write cards as `done` (only the command card as `blocked`), so its status alone
// does not reveal them. A card drawn after a keystroke, before the next one, must stop the next one: the dispatcher
// reads the pane right before each keystroke and sends nothing more when a card shows. The card stays pending, nothing
// is approved. A card at the /clear step is NOT DONE without an attempt (no round file, no record); a card after the
// prompt was typed is NOT DONE attempt 1.
const EVENTS = [
  { after: 'clear-typed', last: ['pane', 'send-text', PANE, '/clear'], attempt: false },
  { after: 'cleared', last: ['pane', 'send-keys', PANE, 'Enter'], attempt: false },
  { after: 'prompt-typed', last: null, attempt: true },
];
for (const ev of EVENTS) {
  for (const kind of ['file', 'write', 'command']) {
    test(`i1005 D23 a ${kind} card drawn right after ${ev.after} stops the next keystroke: NOT DONE, nothing approved`, t => {
      const s = scenario(t, { scenario: { cardOn: { after: ev.after, kind } } });
      const r = s.run();
      assert.equal(r.status, 1, out(r));
      assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', /permission prompt/, out(r));
      assert.match(r.stderr, /nothing more (was )?sent/, out(r));
      const p = s.herdrState().panes[PANE];
      assert.equal(p.approved ?? 0, 0, `the ${kind} card was approved: ${JSON.stringify(s.changing())}`);
      assert.equal(p.denied ?? 0, 0, `the ${kind} card was answered`);
      assert.equal(p.prompt, kind, 'the card is no longer pending');
      const c = s.changing();
      const last = ev.last ?? ['pane', 'send-text', PANE, promptFor(s, 1)];
      assert.deepEqual(c.at(-1), last, `something was sent after ${ev.after}: ${JSON.stringify(c)}`);
      assert.equal(c.filter(a => a.join(' ') === last.join(' ')).length, 1, JSON.stringify(c));
      if (ev.attempt) {
        const at = s.finalRecord().attempts;
        assert.equal(at.length, 1);
        assert.equal(at[0].acked, false);
        assert.match(at[0].reason, /permission prompt/);
      } else {
        assert.equal(fs.existsSync(s.finalPath), false, 'a card at the /clear step was recorded as an attempt');
        assert.equal(fs.existsSync(s.attempt(1).round), false, 'round files were written after a card at the /clear step');
      }
    });
  }
}

// The guard reads herdr's status, then the screen, then sends. A write card (status done) drawn after the status read
// must still stop the keystroke, so the screen read is the last call before each send.
test('i1005 D23b a write card drawn after the status read, before the screen read, still stops the keystroke', t => {
  for (const after of ['clear-typed', 'prompt-typed']) {
    const s = scenario(t, { scenario: { cardOn: { after, kind: 'write', calls: 2 } } });
    const r = s.run();
    assert.equal(r.status, 1, `${after}\n${out(r)}`);
    const p = s.herdrState().panes[PANE];
    assert.equal(p.approved ?? 0, 0, `${after}: the card was approved: ${JSON.stringify(s.calls().slice(-6))}`);
    assert.equal(p.prompt, 'write', after);
  }
});

test('i1005 D24 the slash menu highlighting another command: Enter is not sent, nothing counted', t => {
  const s = scenario(t, { scenario: { menuFirst: '/config' } });
  const r = s.run();
  assertRefused(r, /\/clear/, { label: 'D24' });
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear']], 'Enter was sent on another highlighted command');
  assert.equal(fs.existsSync(s.finalPath), false);
});

test('i1005 D25 the fake pane draws live cards in place of the box, and a typed 1 or Enter approves them', t => {
  // Fixture check the D23 rows rely on (fix2 probe: a typed digit and herdr's Enter answered live cards).
  const s = scenario(t);
  s.editPane(p => { p.prompt = 'write'; p.agent.status = 'done'; });
  const fake = path.join(s.bin, 'herdr');
  const call = (...a) => spawnSync(fake, a, { env: s.env, encoding: 'utf8' });
  const view = call('pane', 'read', PANE, '--source', 'visible').stdout;
  assert.match(view, /Allow creation of this file\?/);
  assert.doesNotMatch(view.split('\n').slice(-3).join('\n'), /^> $/m, 'the card should replace the input box');
  call('pane', 'send-text', PANE, 'i910');
  assert.equal(s.herdrState().panes[PANE].approved, 1, 'a typed 1 did not approve the card');
  s.editPane(p => { p.prompt = 'file'; });
  call('pane', 'send-keys', PANE, 'Enter');
  assert.equal(s.herdrState().panes[PANE].approved, 2, 'Enter did not approve the card');
});

// #1007: on the live pane a typed /clear opens agy's slash menu with /clear highlighted, other command rows (the
// owner's own skills, CJK descriptions cut with `...`), a blank line, then the navigation line. The fake draws that
// layout from live-slash-menu-clear.txt (sanitized probe capture). The /clear Enter goes out on it, and only on it.
const LIVE_MENU = fs.readFileSync(path.join(fakeDir, 'live-slash-menu-clear.txt'), 'utf8').replace(/\n$/, '').split('\n');

test('i1007 M1 the live slash menu (another command row, a blank line, the navigation line) gets the /clear Enter', t => {
  assert.ok(LIVE_MENU.length >= 4 && LIVE_MENU.includes(''), 'the live fixture has a blank line in the menu');
  assert.match(LIVE_MENU[0], /^> \/clear\s/);
  assert.ok(LIVE_MENU.slice(1).some(l => /^\s+\/\S/.test(l)), 'the live fixture has another command row');
  assert.doesNotMatch(LIVE_MENU.join('\n'), /\/Users\/|@/, 'the fixture holds a personal path or address');
  const s = scenario(t);
  const fake = path.join(s.bin, 'herdr');
  spawnSync(fake, ['pane', 'send-text', PANE, '/clear'], { env: s.env });
  const view = spawnSync(fake, ['pane', 'read', PANE, '--source', 'visible'], { env: s.env, encoding: 'utf8' }).stdout.split('\n');
  const at = view.indexOf(LIVE_MENU[0]);
  assert.deepEqual(view.slice(at, at + LIVE_MENU.length), LIVE_MENU, 'the fake does not draw the live menu');
  s.editPane(p => { p.input = ''; });
  s.editState(st => { st.calls.splice(-2); }); // the probe's own send-text and read above are not the dispatcher's
  assertDispatched(s, s.run(), 1);
  assert.deepEqual(s.changing().slice(0, 2), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter']]);
});

const MENU_REFUSALS = [
  { name: 'another command highlighted', scenario: { menuFirst: '/team-calendar' } },
  { name: 'a line that is not a menu row in the menu', scenario: { menuStray: 'agy prints something here' } },
  { name: 'no navigation line under the rows', scenario: { menuNoNav: true } },
  { name: 'the box holds /clear and more text', scenario: { typedExtra: ' now' } },
];
for (const row of MENU_REFUSALS) {
  test(`i1007 M2 the /clear Enter is not sent: ${row.name}; nothing counted`, t => {
    const s = scenario(t, { scenario: row.scenario });
    const r = s.run();
    assertRefused(r, /\/clear/, { label: row.name });
    assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear']], `${row.name}: a key followed the typed /clear`);
    assert.equal(fs.existsSync(s.finalPath), false);
  });
}

test('i1007 M3 a card drawn over the live menu still stops the /clear Enter (nothing approved)', t => {
  for (const kind of ['file', 'write', 'command']) {
    const s = scenario(t, { scenario: { cardOn: { after: 'clear-typed', kind, calls: 2 } } });
    const r = s.run();
    assert.equal(r.status, 1, `${kind}\n${out(r)}`);
    assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', /permission prompt/, kind);
    assert.equal(s.herdrState().panes[PANE].approved ?? 0, 0, kind);
    assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear']], kind);
  }
});

// ---------------------------------------------------------------------------------------------------------------
// #1019 (owner 2026-12-05 「dispatch-audit.sh 还是要修复下」): on a narrow (~40 column) agy-auditor pane the typed prompt
// wraps over many rows of the input box and the guarded Enter was refused although the whole prompt was there
// (i1012-audit1, i910-confirm3). Whitespace was already ignored; the fake models agy drawing its `> ` prompt glyph on
// every wrapped row (a Bubble Tea textarea does; no live narrow capture exists), plain indented rows, and `│ … │`
// frames. The box and the conversation are compared row by row: one leading `>` per row and box-drawing characters
// dropped, whitespace ignored on both sides. A box holding other text still gets no Enter.
const narrow = (t, cols, scenarioValue = {}) => {
  const s = scenario(t);
  s.editPane(p => { p.cols = cols; });
  s.setScenario(scenarioValue);
  return s;
};
const entersAfterPrompt = (s, n = 1) => {
  const c = s.changing();
  const at = c.findIndex(a => a[1] === 'send-text' && a[3] === promptFor(s, n));
  assert.ok(at >= 0, `the prompt was never typed: ${JSON.stringify(c)}`);
  return c.slice(at + 1);
};
const fakeRead = (s, source = 'visible') =>
  spawnSync(path.join(s.bin, 'herdr'), ['pane', 'read', PANE, '--source', source], { env: s.env, encoding: 'utf8' }).stdout.split('\n');

test('#1019 FW the fake wraps the box per style at the pane width; no width keeps today\'s screen', t => {
  const s = scenario(t);
  const text = 'Final audit round i1005-r1 at head 0123456789abcdef: read and follow /some/long/path/to/request.md now';
  const wide = (() => { s.editPane(p => { p.input = text; }); return fakeRead(s); })();
  assert.ok(wide.includes(`> ${text}`), 'without cols the box is one row, as before');
  const boxRows = () => {
    const v = fakeRead(s);
    const rules = v.map((l, i) => (/^\s*─{3,}\s*$/.test(l) ? i : -1)).filter(i => i >= 0);
    return v.slice(rules.at(-2) + 1, rules.at(-1));
  };
  s.editPane(p => { p.cols = 40; });
  for (const [style, check] of [
    ['glyph', rows => rows.every(r => r.startsWith('> '))],
    ['indent', rows => rows[0].startsWith('> ') && rows.slice(1).every(r => r.startsWith('  '))],
    ['border', rows => rows.every(r => r.startsWith('│ ') && r.endsWith(' │'))],
  ]) {
    s.setScenario({ wrapStyle: style });
    const rows = boxRows();
    assert.ok(rows.length >= 3, `${style}: ${JSON.stringify(rows)}`);
    assert.ok(check(rows), `${style}: ${JSON.stringify(rows)}`);
    assert.ok(rows.every(r => r.length <= 40), `${style}: a row is wider than the pane`);
    assert.equal(squash(rows.join('').replace(/^\s*>|[│]/gm, '')).replace(/>/g, ''), squash(text).replace(/>/g, ''), style);
  }
  s.editPane(p => { p.input = ''; });
  s.setScenario({ emptyRows: 3 });
  assert.deepEqual(boxRows(), ['>', '>', '>']);
});

test('#1019 W1 a prompt wrapped at 40 columns with `>` on every row: one Enter, acknowledged, attempt 1', t => {
  const s = narrow(t, 40, { wrapStyle: 'glyph' });
  const r = s.run();
  assertDispatched(s, r, 1);
  const prompt = promptFor(s, 1);
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter'],
    ['pane', 'send-text', PANE, prompt], ['pane', 'send-keys', PANE, 'Enter']]);
  assert.deepEqual(s.herdrState().panes[PANE].conversation, [prompt]);
  const at = s.finalRecord().attempts;
  assert.equal(at.length, 1);
  assert.equal(at[0].acked, true);
  assert.equal(at[0].report_task, `${ROUND}-agy1`);
  // The screen really wrapped: the prompt took several `>` rows in the conversation.
  assert.ok(fakeRead(s, 'recent').filter(l => l.startsWith('> ')).length >= 5);
});

test('#1019 W2/W3 indented and `│`-framed wrapped prompts are acknowledged with one Enter', t => {
  for (const style of ['indent', 'border']) {
    const s = narrow(t, 40, { wrapStyle: style });
    assertDispatched(s, s.run(), 1);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], style);
    assert.equal(s.finalRecord().attempts[0].acked, true, style);
  }
});

test('#1019 W4 a wrapped box holding other text gets no Enter: one word changed, text before, text after, cut short', t => {
  for (const mutate of ['word', 'extraBefore', 'extraAfter', 'truncate']) {
    const s = narrow(t, 40, { wrapStyle: 'glyph', boxMutate: mutate });
    const r = s.run();
    assert.equal(r.status, 1, `${mutate}\n${out(r)}`);
    const reason = NOT_DONE.exec(r.stderr)?.[1] ?? '';
    assert.match(reason, /^the agy input box on w1:pF was not `.*` with only the footer under it within .*; the prompt's Enter not sent$/, mutate);
    assert.deepEqual(entersAfterPrompt(s), [], `${mutate}: a key followed the prompt`);
    assert.deepEqual(s.herdrState().panes[PANE].conversation, [], mutate);
    const at = s.finalRecord().attempts;
    assert.equal(at.length, 1, mutate);
    assert.equal(at[0].acked, false, mutate);
    assert.equal(at[0].reason, reason, mutate);
  }
});

test('#1019 W5 the outcome does not depend on the width or the wrap style (seed 1019)', t => {
  const rand = mulberry32(1019);
  const styles = ['glyph', 'indent', 'border'];
  const mutations = ['word', 'extraBefore', 'extraAfter', 'truncate'];
  const samples = [];
  for (let i = 0; i < 8; i++) {
    const cols = 24 + Math.floor(rand() * 97);
    const style = i < 3 ? styles[i] : styles[Math.floor(rand() * 3)];
    const mutate = i === 3 || i === 4 ? mutations[Math.floor(rand() * 4)] : (rand() < 0.3 ? mutations[Math.floor(rand() * 4)] : 'none');
    samples.push({ cols, style, mutate });
  }
  for (const [i, { cols, style, mutate }] of samples.entries()) {
    const label = `seed 1019 sample ${i} cols=${cols} style=${style} mutate=${mutate}`;
    const s = narrow(t, cols, { wrapStyle: style, ...(mutate === 'none' ? {} : { boxMutate: mutate }) });
    const ok = mutate === 'none';
    const r = s.run();
    assert.equal(r.status, ok ? 0 : 1, `${label}\n${out(r)}`);
    if (ok) assertDispatched(s, r, 1);
    assert.equal(entersAfterPrompt(s).length, ok ? 1 : 0, label);
    const at = s.finalRecord().attempts;
    assert.equal(at.length, 1, label);
    assert.equal(at[0].acked, ok, label);
  }
});

test('#1019 W6 an empty narrow box is still empty; leftover text in a narrow box is still refused', t => {
  for (const emptyRows of [0, 3]) {
    const s = narrow(t, 30, { wrapStyle: 'glyph', ...(emptyRows ? { emptyRows } : {}) });
    assertDispatched(s, s.run(), 1);
  }
  const s = narrow(t, 12, { wrapStyle: 'glyph' });
  s.editPane(p => { p.input = 'half a sentence'; });
  assertConserved(s, () => s.run(), /the agy input box on w1:pF has text/);
});

test('#1029 live narrow capture pins indented continuation and empty marker box', t => {
  const rows = fs.readFileSync(path.join(fakeDir, 'live-narrow-box.txt'), 'utf8').split('\n');
  const rules = rows.map((row, i) => (/^─{10,}$/.test(row) ? i : -1)).filter(i => i >= 0);
  assert.deepEqual(rows.slice(rules.at(-2) + 1, rules.at(-1)), ['>']);
  assert.match(rows.slice(rules[0] + 1, rules.at(-2)).join('\n'), /^> Final audit round TASK at head\n  HASH/m);
  assert.ok(rows.slice(rules[0] + 1, rules.at(-2)).some(row => /^  with exactly one line Report-Task:/.test(row)));
  const s = narrow(t, 40, { wrapStyle: 'indent' });
  assertDispatched(s, s.run(), 1);
});

test('#1029 fix1 live narrow fixture drives the production Screen parser', () => {
  const fixture = path.join(fakeDir, 'live-narrow-box.txt');
  const probe = String.raw`
import ast, json, os, sys
source = open(sys.argv[1], encoding='utf-8').read().split("<<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
tree = ast.parse(source)
stop = next(i for i, node in enumerate(tree.body) if isinstance(node, ast.Assign) and
            any(isinstance(t, ast.Name) and t.id == 'START' for t in node.targets))
scope = {}
exec(compile(ast.Module(body=tree.body[:stop], type_ignores=[]), sys.argv[1], 'exec'), scope)
raw = open(sys.argv[2], encoding='utf-8').read()
want = ('Final audit round TASK at head HASH : read and follow /SANITIZED/request.md '
        'with the file read tool (no shell commands). Write your report only to '
        '/SANITIZED/report.md, with exactly one line Report-Task: TASK-agy1.')
Screen = scope['Screen']
base = Screen(raw)
prefix = Screen(raw.replace('> Final audit', '> extra prefix\n> Final audit', 1))
broken = Screen(raw.replace('\n>\n────────────────', '\nx\n────────────────', 1))
print(json.dumps({'shown': base.shows(want), 'empty': base.has_box and base.readable and base.input == '',
                  'prefixShown': prefix.shows(want), 'brokenReadable': broken.readable}))
`;
  const r = spawnSync('python3', ['-c', probe, helper, fixture], {
    env: { ...env0, MADO_DISPATCH_DIR: here }, encoding: 'utf8', timeout: 10000,
  });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(JSON.parse(r.stdout), { shown: true, empty: true, prefixShown: false, brokenReadable: false });
});

test('#1029 fix1 a preceding complete prompt row is part of the same maximal block', t => {
  for (const wrapStyle of ['glyph', 'indent']) {
    const s = narrow(t, 40, { wrapStyle, convMutate: 'prefixRow' });
    const r = s.run();
    assert.equal(r.status, 1, `${wrapStyle}\n${out(r)}`);
    assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', CONV_RE, wrapStyle);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], wrapStyle);
    assert.equal(s.finalRecord().attempts[0].acked, false, wrapStyle);
  }
});

test('#1029 fix1 slow herdr in the /clear Enter guard cannot pass its deadline', t => {
  const s = scenario(t, { scenario: { slowClearGuardGet: 2 } });
  s.env.MADO_DISPATCH_CLEAR_SECS = '0.4';
  const r = s.run();
  assert.equal(r.status, 2, out(r));
  assert.match(r.stderr, /cannot clear the agy-auditor conversation/);
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear']]);
  assert.equal(fs.existsSync(s.finalPath), false);
});

test('#1029 empty agy box without a marker can be cleared and dispatched', t => {
  const s = scenario(t, { scenario: { emptyNoMarker: true } });
  assertDispatched(s, s.run(), 1);
});

test('#1029 pre-wait pane read stays inside the acknowledgment deadline', t => {
  const s = scenario(t, { scenario: { slowSubmittedRead: 2 } });
  s.env.MADO_DISPATCH_START_SECS = '0.8';
  const start = performance.now();
  const r = s.run();
  const ms = performance.now() - start;
  assert.equal(r.status, 1, out(r));
  assert.ok(ms < 3500, `the 0.8s wait took ${Math.round(ms)}ms including setup`);
  assert.equal(s.finalRecord().attempts[0].acked, false);
});

test('#1019 W8 a `>` inside the prompt survives: only a row\'s leading glyph is dropped', t => {
  const s = scenario(t, { agyParent: 'a>b' });
  s.editPane(p => { p.cols = 40; });
  s.setScenario({ wrapStyle: 'glyph' });
  const prompt = promptFor(s, 1);
  assert.ok(prompt.includes('a>b'));
  assertDispatched(s, s.run(), 1);
  assert.ok(s.changing().some(a => a[1] === 'send-text' && a[3].includes('a>b')));
});

// ---------------------------------------------------------------------------------------------------------------
// #1019 fix round 1 (i1019-audit1-agy1 M2): the box and the conversation were compared after dropping U+2500-U+257F
// anywhere and a leading `>` on every row, so different text could compare equal and a content `>` at an
// indent-wrapped continuation was lost. Now only verified framing is removed: the outer `│` columns of a framed box
// (all rows or none), the one prompt marker of the first row, and the same column on the continuation rows, which
// must all be glyph rows or all indent rows. Anything else is ambiguous: never empty, never equal. Box-drawing
// characters and `>` in the payload are compared as they are (whitespace aside).
const W4RE = /^the agy input box on w1:pF was not `.*` with only the footer under it within 0\.8s; the prompt's Enter not sent$/;
const CONV_RE = /^the conversation on w1:pF does not show the prompt within 0\.8s \(status working\)$/;
const recentRows = s => fakeRead(s, 'recent');
const assertBoxRefused = (s, r, label) => {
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
const drawnBox = (s, text) => {
  s.editPane(p => { p.input = text; });
  const v = fakeRead(s);
  s.editPane(p => { p.input = ''; });
  const rules = v.map((l, i) => (/^\s*─{3,}\s*$/.test(l) ? i : -1)).filter(i => i >= 0);
  return v.slice(rules.at(-2) + 1, rules.at(-1));
};
const agyNarrow = (t, agyParent, cols, scenarioValue) => {
  const s = scenario(t, { agyParent });
  s.editPane(p => { p.cols = cols; });
  s.setScenario(scenarioValue);
  return s;
};

test('#1019 fix1 A1 a box-drawing character inside the prompt is kept on both sides: acknowledged (glyph, border; `─` and `│`)', t => {
  for (const [parent, style] of [['p─q', 'glyph'], ['p─q', 'border'], ['p│q', 'border'], ['p│q', 'glyph']]) {
    const label = `${parent} ${style}`;
    const s = agyNarrow(t, parent, 40, { wrapStyle: style });
    assert.ok(promptFor(s, 1).includes(parent), label);
    assertDispatched(s, s.run(), 1);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], label);
    assert.ok(recentRows(s).some(l => l.includes(parent) && !/^\s*─{3,}\s*$/.test(l)), label);
  }
});

test('#1019 fix1 A2 a box showing an extra box-drawing character in a word gets no Enter (`─` and `│`)', t => {
  for (const boxMutate of ['boxChar', 'barChar']) {
    const s = narrow(t, 40, { wrapStyle: boxMutate === 'barChar' ? 'border' : 'glyph', boxMutate });
    assertBoxRefused(s, s.run(), boxMutate);
  }
});

test('#1019 fix1 A3 an extra `>`-only row in a box holding the prompt gets no Enter', t => {
  const s = narrow(t, 40, { wrapStyle: 'glyph', boxMutate: 'glyphRow' });
  assertBoxRefused(s, s.run(), 'glyphRow');
});

test('#1019 fix1 G5 a frame missing on one row is ambiguous: no Enter', t => {
  const s = narrow(t, 40, { wrapStyle: 'border', boxMutate: 'frameBroken' });
  assertBoxRefused(s, s.run(), 'frameBroken');
});

test('#1019 fix1 A4/G6 a content `>` at the start of a continuation row is kept: acknowledged (indent and glyph)', t => {
  for (const [style, start] of [['indent', '  >b'], ['glyph', '> >b']]) {
    const s = agyNarrow(t, 'a >b', 40, { wrapStyle: style });
    const rows = drawnBox(s, promptFor(s, 1));
    assert.ok(rows.slice(1).some(r => r.startsWith(start)), `${style}: no continuation row starts with ${start}: ${JSON.stringify(rows)}`);
    assertDispatched(s, s.run(), 1);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], style);
  }
});

test('#1019 fix1 A5/G7 a conversation that does not draw exactly the prompt is not an acknowledgment', t => {
  for (const convMutate of ['glyphRow', 'boxChar', 'extraBefore', 'extraAfter']) {
    const s = narrow(t, 40, { wrapStyle: 'glyph', convMutate });
    const r = s.run();
    assert.equal(r.status, 1, `${convMutate}\n${out(r)}`);
    const reason = NOT_DONE.exec(r.stderr)?.[1] ?? '';
    assert.match(reason, CONV_RE, convMutate);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], convMutate);
    const at = s.finalRecord().attempts;
    assert.equal(at.length, 1, convMutate);
    assert.equal(at[0].acked, false, convMutate);
  }
});

test('#1019 fix1 A7/G7 an ambiguous box is never empty: blank or glyph rows inside, no marker, text at column 0', t => {
  for (const boxRaw of [['>', '  ', '>'], ['>', '>', '  x'], ['x y'], ['> a', 'b'], ['> a', '> b', '  c']]) {
    const s = scenario(t);
    s.setScenario({ boxRaw });
    assertConserved(s, () => s.run(), /the agy input box on w1:pF has text/, { label: JSON.stringify(boxRaw) });
  }
});

test('#1019 fix1 A6 round trip: any prompt, width and style reads back; any change gets no Enter (seed 10192)', t => {
  const rand = mulberry32(10192);
  const letters = 'abcdefghijklmnopqrstuvwxyz';
  const alphabet = `${letters}  >─│`;
  const parent = () => {
    const n = 3 + Math.floor(rand() * 10);
    let v = letters[Math.floor(rand() * 26)];
    while (v.length < n - 1) {
      const c = alphabet[Math.floor(rand() * alphabet.length)];
      if ((c === ' ' || c === '─') && v.endsWith(c)) continue;
      v += c;
    }
    return v + letters[Math.floor(rand() * 26)];
  };
  const styles = ['glyph', 'indent', 'border'];
  const mutations = ['word', 'extraBefore', 'extraAfter', 'truncate', 'boxChar', 'glyphRow'];
  for (let i = 0; i < 10; i++) {
    const agyParent = i === 0 ? 'a >b─c│d' : parent();
    const style = i < 3 ? styles[i] : styles[Math.floor(rand() * 3)];
    const cols = 24 + Math.floor(rand() * 97);
    const mutate = i < 3 ? 'none' : i === 3 ? 'boxChar' : i === 4 ? 'glyphRow' : (rand() < 0.5 ? 'none' : mutations[Math.floor(rand() * mutations.length)]);
    const label = `seed 10192 sample ${i} parent=${JSON.stringify(agyParent)} cols=${cols} style=${style} mutate=${mutate}`;
    const s = agyNarrow(t, agyParent, cols, { wrapStyle: style, ...(mutate === 'none' ? {} : { boxMutate: mutate }) });
    const ok = mutate === 'none';
    const r = s.run();
    assert.equal(r.status, ok ? 0 : 1, `${label}\n${out(r)}`);
    if (ok) assertDispatched(s, r, 1);
    else assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', W4RE, label);
    assert.equal(entersAfterPrompt(s).length, ok ? 1 : 0, label);
    assert.equal(s.finalRecord().attempts[0].acked, ok, label);
  }
});

// #1020: a stage-1 record written by `dispatch-audit.sh adopt` (the delegator sent the audit prompt by hand) is judged
// like any other: stage 2 accepts it only when each report is valid and not older than its dispatched_at, which adopt
// sets to the moment it saw the agent working. G1-G4 run the real adopt on this file's fake panes (an independent
// herdr fake from the one dispatch-audit.test.mjs uses), then the real stage 2 on the record adopt wrote.
const adoptScript = path.join(here, 'dispatch-audit.sh');
const ADOPT_REASON = 'prompt sent by hand after dispatch-audit.sh failed';
function adoptedScenario(t, { only } = {}) {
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

test('i1020 G1 an adopted record with fresh valid reports goes to stage 2 like a dispatched one', t => {
  const { s, rec, D } = adoptedScenario(t);
  assert.equal(rec.done, true);
  for (const name of AUDITORS) {
    assert.equal(rec.auditors[name].manual, true, name);
    assert.equal(rec.auditors[name].manual_reason, ADOPT_REASON, name);
    assert.equal(rec.auditors[name].report, s.reports[name], name);
    s.writeReport(name, s.stage1Text(name), D + 5);
  }
  const r = s.run();
  assertDispatched(s, r, 1);
  noLeak(r, 'G1');
  const at = s.finalRecord().attempts[0];
  assert.equal(at.acked, true);
  assert.equal(at.head, s.head);
  assert.deepEqual(at.stage1, { gpt: s.reports['gpt-auditor'], opus: s.reports['opus-auditor'] });
});

test('i1020 G2 an adopted record with a report older than its dispatched_at is refused, per auditor, nothing written', t => {
  for (const [stale, fresh] of [['gpt-auditor', 'opus-auditor'], ['opus-auditor', 'gpt-auditor']]) {
    const { s, D } = adoptedScenario(t);
    s.writeReport(stale, s.stage1Text(stale), D - 1);
    s.writeReport(fresh, s.stage1Text(fresh), D + 5);
    assertConserved(s, () => s.run(), new RegExp(`${stale} report .* is older than its dispatched_at`), { label: `G2 ${stale}` });
    assert.equal(fs.existsSync(s.finalPath), false);
  }
});

test('i1020 G3 a report written in the adopt second is fresh', t => {
  const { s, D } = adoptedScenario(t);
  for (const name of AUDITORS) s.writeReport(name, s.stage1Text(name), D);
  assertDispatched(s, s.run(), 1);
});

test('i1020 G4 an adopted record that is not done, or whose report is not written yet, is refused', t => {
  const a = adoptedScenario(t, { only: 'gpt' });
  assert.equal(a.rec.done, false);
  a.s.writeReport('gpt-auditor', a.s.stage1Text('gpt-auditor'), a.D + 5);
  assertConserved(a.s, () => a.s.run(), /is not done \(done=False\)/, { label: 'G4a' });
  const b = adoptedScenario(t);
  b.s.writeReport('opus-auditor', b.s.stage1Text('opus-auditor'), b.D + 5);
  assertConserved(b.s, () => b.s.run(), /gpt-auditor report .* is not a file/, { label: 'G4b' });
});

test('i1020 G5 manual keys never change the stage-2 verdict; only the report ages do (seed 1020)', t => {
  const rand = mulberry32(1020);
  const chars = ['"', "'", '$', 'é', '「', ' ', 'x', ';'];
  const manual = rec => {
    const reason = Array.from({ length: 12 }, () => chars[Math.floor(rand() * chars.length)]).join('');
    for (const e of Object.values(rec.auditors)) Object.assign(e, { manual: true, manual_reason: reason, acked_at: e.dispatched_at });
    return rec;
  };
  const verdict = r => r.status === 0 ? r.stdout.split('\n')[0] : (/^dispatch-agy-audit: refused: (.*)$/m.exec(r.stderr)?.[1] ?? out(r));
  for (const [g, o] of [[0, 0], [5, 5], [-1, 5], [5, -1], [-1, -1]]) {
    const accept = g >= 0 && o >= 0;
    const results = [];
    const one = s0 => s0 ?? scenario(t);
    let s = null;
    for (const variant of [false, true]) {
      if (accept || s === null) s = one(null);
      const rec = s.stage1Record();
      s.writeStage1(variant ? manual(rec) : rec);
      s.writeReport('gpt-auditor', s.stage1Text('gpt-auditor'), s.T + g);
      s.writeReport('opus-auditor', s.stage1Text('opus-auditor'), s.T + o);
      const r = s.run();
      assert.equal(r.status, accept ? 0 : 2, `offsets ${g},${o} manual=${variant}: ${out(r)}`);
      results.push(verdict(r).split(s.dir).join('<dir>').split(s.head).join('<head>'));
    }
    assert.equal(results[1], results[0], `offsets ${g},${o}`);
  }
});
