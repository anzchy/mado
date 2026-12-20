import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import './fixtures/dispatch-audit/deadline-reliability.test.mjs';
import { createDispatch930RepoFixture } from './fixtures/dispatch-repo.mjs';

// #930 item 3: an audit or confirm round goes to BOTH auditors through one helper, which records each auditor's
// acknowledgment (its agent reached `working` on a prompt naming the head) bound to the head, and reports done only
// when both acknowledged (retro 2026-11-27..29: a confirm request went to one auditor only). gpt-auditor goes through
// start-fresh-codex.sh (/new, the #804 path); opus-auditor is cleared with /clear and must show Context 0% first.
const here = path.dirname(fileURLToPath(import.meta.url));
const helper = path.join(here, 'dispatch-audit.sh');
const freshDir = path.join(here, 'fixtures/fresh-codex');
const fakeDir = path.join(here, 'fixtures/dispatch-audit');
const env0 = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_')));
Object.assign(env0, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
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
const repoFixture = createDispatch930RepoFixture(git);
test.after(() => repoFixture.cleanup());
// #1133: one read-only herdr fake for the tests that replace `herdr agent list` (R8, R12). A script written per test pays
// the macOS first-exec assessment (0.5 to 1 s each, #891) on its first run; this one pays it once per file. Each test
// links it from its own bin directory and keeps its own input file (MADO_FIXTURE_AGENT_LIST_FILE). The script and its
// directory are read-only, so a test that writes through its link or beside it fails instead of changing what the next
// test runs.
const listFakeDir = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i930-list-fake-'));
const listFake = path.join(listFakeDir, 'herdr');
fs.writeFileSync(listFake, '#!/bin/bash\ncat "$MADO_FIXTURE_AGENT_LIST_FILE"\n', { mode: 0o555 });
fs.chmodSync(listFakeDir, 0o555);
// Registered before the removal below: node:test runs file-level after hooks in registration order.
test.after(() => fs.chmodSync(listFakeDir, 0o700));
test.after(() => fs.rmSync(listFakeDir, { recursive: true, force: true }));

function specialParentScenario(t, parent) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i930-special-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const home = path.join(dir, 'opus-imple-9');
  const wt = path.join(dir, parent, '930-demo');
  const { head } = repoFixture.create(home, wt);
  return { dir, wt, head };
}

function scenario(t, { gpt = { dialog: true }, opus = {}, opusStatus = 'idle' } = {}) {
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
const untouched = s => {
  assert.equal(s.gptS().prompts, 0);
  assert.deepEqual(s.gptS().events, []);
  assert.deepEqual(s.opusS().events, []);
};

test('#930 both auditors acknowledge: done is reported once, with a record bound to the head', t => {
  const s = scenario(t);
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.match(r.stdout, new RegExp(`^dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged$`, 'm'));
  const rec = s.record();
  assert.equal(rec.task, 'i930-r1');
  assert.equal(rec.head, s.head);
  assert.equal(rec.branch, 'task/930-demo');
  assert.equal(rec.done, true);
  for (const name of ['gpt-auditor', 'opus-auditor']) {
    assert.equal(rec.auditors[name].acked, true, name);
    assert.equal(rec.auditors[name].head, s.head, name);
    assert.match(rec.auditors[name].acked_at, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/, name);
  }
  // gpt-auditor went through /new (#804 helper); its one prompt names the head, the request and the report.
  assert.ok(s.gptS().events.includes('send-new'));
  assert.equal(s.gptS().prompts, 1);
  // opus-auditor was cleared before its one prompt.
  const opus = s.opusS();
  // #1019 fix1: a read-only screen read (the pre-/clear fingerprint) precedes the keys; their order is unchanged.
  assert.deepEqual(opus.events.filter(e => !e.startsWith('pane read')).slice(0, 3), ['pane send-keys Escape', 'pane send-text /clear', 'pane send-keys Enter']);
  assert.equal(opus.prompts, 1);
  assert.ok(opus.lastPrompt.includes(s.head) && opus.lastPrompt.includes('i930-r1-request-opus-auditor.md') && opus.lastPrompt.includes(path.join(s.herdrDir, 'opus-auditor', 'i930-r1.md')), opus.lastPrompt);
  assert.ok(opus.lastPrompt.includes('Report-Task: i930-r1'), opus.lastPrompt);
});

test('dispatch fixture launches at most two Git setup commands per scenario', t => {
  const s = scenario(t);
  assert.ok(s.setupGitLaunches <= 2, `fixture setup launched git ${s.setupGitLaunches} times`);
});

test('dispatch fixture accepts a special nested worktree parent', t => {
  const parent = 'nested parent/with "quotes" > sign';
  const s = scenario(t, { wtParent: parent });
  assert.equal(path.dirname(s.wt), path.join(s.dir, parent));
  assert.equal(git(s.wt, 'rev-parse', 'HEAD'), s.head);
});

test('dispatch fixture copies preserve detached base, linked head and isolation after mutation', t => {
  const a = scenario(t);
  const aBase = git(a.home, 'rev-parse', 'main');
  assert.equal(git(a.home, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD');
  assert.equal(git(a.home, 'rev-parse', 'HEAD'), aBase);
  assert.equal(git(a.wt, 'rev-parse', 'HEAD'), a.head);
  git(a.home, 'config', 'audit.fixture', 'only-a');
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
  assert.equal(git(b.home, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD');
  assert.equal(git(b.home, 'rev-parse', 'HEAD'), git(b.home, 'rev-parse', 'main'));
  assert.equal(git(b.wt, 'rev-parse', 'HEAD'), b.head);
  assert.equal(git(b.wt, 'ls-files', '--stage'), '');
  assert.doesNotMatch(git(b.home, 'config', '--local', '--list'), /audit\.fixture=/);
  assert.equal(git(b.home, 'rev-parse', 'main'), aBase);
  assert.equal(git(b.wt, 'rev-parse', 'HEAD'), a.head);
  assert.ok(fs.readFileSync(path.join(a.wt, '.git'), 'utf8').includes(a.home));
  assert.ok(fs.readFileSync(path.join(b.wt, '.git'), 'utf8').includes(b.home));
});

// #1133 AC-3 counter-example: the shared fake must not carry one test's change into another. A test that writes a new
// script over its bin/herdr link, adds a file beside the fake or removes it is refused, and the fake stays as it was.
test('dispatch fixture: the shared read-only herdr fake cannot be changed through a test link or beside it', t => {
  const bytes = fs.readFileSync(listFake);
  const bin = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1133-link-')));
  t.after(() => fs.rmSync(bin, { recursive: true, force: true }));
  const link = path.join(bin, 'herdr');
  fs.symlinkSync(listFake, link);
  assert.throws(() => fs.writeFileSync(link, '#!/bin/bash\necho changed\n'), { code: 'EACCES' });
  assert.throws(() => fs.writeFileSync(path.join(listFakeDir, 'agents.json'), '{}'), { code: 'EACCES' });
  assert.throws(() => fs.unlinkSync(listFake), { code: 'EACCES' });
  assert.throws(() => fs.renameSync(listFake, path.join(listFakeDir, 'moved')), { code: 'EACCES' });
  assert.deepEqual(fs.readdirSync(listFakeDir), ['herdr']);
  assert.deepEqual(fs.readFileSync(listFake), bytes);
  const input = path.join(bin, 'agents.json');
  fs.writeFileSync(input, '{"result":{"agents":[]}}\n');
  const r = spawnSync(link, ['agent', 'list'], { env: { ...env0, MADO_FIXTURE_AGENT_LIST_FILE: input }, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, '{"result":{"agents":[]}}\n');
});

test('#930 one auditor that never starts: NOT DONE names it, the other is still dispatched, the record keeps both states', t => {
  const s = scenario(t, { opus: { neverStarts: true } });
  const r = s.run();
  assert.equal(r.status, 1, r.stderr + r.stdout);
  assert.doesNotMatch(r.stdout, /^dispatched /m);
  assert.match(r.stderr, /^NOT DONE i930-r1: opus-auditor not acknowledged \(.*working.*\)$/m);
  const rec = s.record();
  assert.equal(rec.done, false);
  assert.equal(rec.auditors['gpt-auditor'].acked, true);
  assert.equal(rec.auditors['opus-auditor'].acked, false);
  assert.match(rec.auditors['opus-auditor'].reason, /working/);
  // A prompt that was accepted (the screen left Context 0%) is not sent twice.
  assert.equal(s.opusS().prompts, 1);

  const g = scenario(t, { gpt: { dialog: true, neverStarts: true } });
  const rg = g.run();
  assert.equal(rg.status, 1);
  assert.match(rg.stderr, /^NOT DONE i930-r1: gpt-auditor not acknowledged \(.*start-fresh-codex.*\)$/m);
  assert.equal(g.record().auditors['opus-auditor'].acked, true);
  assert.equal(g.record().auditors['gpt-auditor'].acked, false);
});

test('#930 a swallowed opus prompt is retried once; a /clear that never shows Context 0% gets no prompt; a busy pane is not cleared', t => {
  const s = scenario(t, { opus: { swallowFirst: true } });
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(s.opusS().prompts, 2);

  const c = scenario(t, { opus: { clearIgnored: true } });
  const rc = c.run();
  assert.equal(rc.status, 1);
  assert.match(rc.stderr, /opus-auditor not acknowledged \(.*Context 0%.*\)/);
  assert.equal(c.opusS().prompts, 0);

  const b = scenario(t, { opusStatus: 'working' });
  const rb = b.run();
  assert.equal(rb.status, 1);
  assert.match(rb.stderr, /opus-auditor not acknowledged \(.*working, not idle.*\)/);
  assert.deepEqual(b.opusS().events, []);
});

test('#930 --only redispatches one auditor; acknowledgments for another head never count', t => {
  const s = scenario(t, { opus: { neverStarts: true } });
  assert.equal(s.run().status, 1);
  const prompts = s.gptS().prompts;
  s.setOpus({});
  const again = s.run('--only', 'opus');
  assert.equal(again.status, 0, again.stderr + again.stdout);
  assert.match(again.stdout, /^dispatched i930-r1 @ .*: gpt-auditor acknowledged, opus-auditor acknowledged$/m);
  assert.equal(s.gptS().prompts, prompts, 'gpt-auditor was not dispatched again');
  assert.equal(s.record().done, true);
  // An acknowledged auditor is not dispatched twice for one head.
  const twice = s.run('--only', 'gpt');
  assert.equal(twice.status, 2);
  assert.match(twice.stderr, /gpt-auditor already acknowledged i930-r1 at /);

  // The head moves (a fix commit): the old record's acknowledgments are dropped, so one auditor is not done.
  git(s.wt, 'commit', '-q', '--allow-empty', '-m', 'fix');
  const head2 = git(s.wt, 'rev-parse', 'HEAD');
  const args = s.base().map(a => a === s.head ? head2 : a);
  for (const name of ['gpt-auditor', 'opus-auditor']) {
    const file = args[args.indexOf(name === 'gpt-auditor' ? '--gpt-request' : '--opus-request') + 1];
    fs.writeFileSync(file, `Audit #930 at head ${head2}.\n`);
  }
  s.setOpus({});
  const moved = s.runArgs([...args, '--only', 'opus']);
  assert.equal(moved.status, 1, moved.stderr + moved.stdout);
  assert.match(moved.stderr, /^NOT DONE i930-r1: gpt-auditor not acknowledged \(not dispatched for this head\)$/m);
  assert.equal(s.record().head, head2);
  assert.equal(s.record().auditors['gpt-auditor'].acked, false);
});

test('#930 refusals before any pane is touched: preconditions, a request that does not name the head, bad arguments', t => {
  const s = scenario(t);
  git(s.wt, 'switch', '-q', 'main');
  const branch = s.run();
  assert.equal(branch.status, 2);
  assert.match(branch.stderr, /is on branch main, expected task\/930-demo/);
  untouched(s);
  git(s.wt, 'switch', '-q', 'task/930-demo');

  const args = s.base();
  const req = args[args.indexOf('--opus-request') + 1];
  const noHead = s.runArgs(args.map(a => a === req ? path.join(s.dir, 'other.md') : a));
  assert.equal(noHead.status, 2);
  assert.match(noHead.stderr, /request .*other\.md is not a file/);
  fs.writeFileSync(path.join(s.dir, 'other.md'), 'Audit #930 at some older head.\n');
  const stale = s.runArgs(args.map(a => a === req ? path.join(s.dir, 'other.md') : a));
  assert.equal(stale.status, 2);
  assert.match(stale.stderr, new RegExp(`request .*other\\.md does not name the head ${s.head}`));
  for (const bad of [args.slice(1), [...args, '--only', 'both'], args.filter((a, i) => i !== args.indexOf('--gpt-report') && i !== args.indexOf('--gpt-report') + 1),
    ['-x', ...args.slice(1)], ['../i930', ...args.slice(1)]]) {
    const r = s.runArgs(bad);
    assert.equal(r.status, 2, bad.join(' '));
    assert.match(r.stderr, /usage: dispatch-audit\.sh|invalid task/, bad.join(' '));
  }
  untouched(s);
});

// #930 item 4 (from #941): the report path must be one the gpt-auditor's Codex sandbox can write. ~/.mado is a symlink
// to ~/.picsee and the writable roots list only the real path, so the helper resolves the report's directory, refuses
// a report outside the roots of the Codex config (MADO_CODEX_CONFIG, default ~/.codex/config.toml) and under /tmp, and
// names the real path in the prompt and the record. At least six reports landed in /tmp before (#941).
test('#930 a report through a symlinked directory is dispatched with its real path, and printed for the listener', t => {
  const s = scenario(t);
  const link = path.join(s.dir, 'mado');
  fs.symlinkSync(s.herdrDir, link);
  const args = s.base();
  for (const key of ['--gpt-report', '--opus-report']) {
    const at = args.indexOf(key) + 1;
    args[at] = args[at].replace(s.herdrDir, link);
  }
  const r = s.runArgs(args);
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const real = name => path.join(s.herdrDir, name, 'i930-r1.md');
  assert.match(r.stdout, new RegExp(`^report: gpt-auditor ${real('gpt-auditor').replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm'));
  assert.match(r.stdout, new RegExp(`^report: opus-auditor ${real('opus-auditor').replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm'));
  assert.ok(s.opusS().lastPrompt.includes(real('opus-auditor')), s.opusS().lastPrompt);
  assert.ok(!s.opusS().lastPrompt.includes(link), s.opusS().lastPrompt);
  assert.equal(s.record().auditors['gpt-auditor'].report, real('gpt-auditor'));
});

test('#930 a report outside the writable roots, under /tmp, already present or in a missing directory is refused before any pane', t => {
  const s = scenario(t);
  const args = s.base();
  const at = args.indexOf('--gpt-report') + 1;
  const withReport = file => args.map((a, i) => i === at ? file : a);
  fs.mkdirSync(path.join(s.dir, 'elsewhere'));
  const outside = s.runArgs(withReport(path.join(s.dir, 'elsewhere', 'i930-r1.md')));
  assert.equal(outside.status, 2);
  assert.match(outside.stderr, /gpt-auditor report .*elsewhere\/i930-r1\.md is outside the Codex writable roots/);
  const tmp = fs.mkdtempSync('/tmp/mado-i930-report-');
  t.after(() => fs.rmSync(tmp, { recursive: true, force: true }));
  const inTmp = s.runArgs(withReport(path.join(tmp, 'i930-r1.md')));
  assert.equal(inTmp.status, 2);
  assert.match(inTmp.stderr, /gpt-auditor report .* is under \/tmp; no \/tmp fallback/);
  const existing = path.join(s.herdrDir, 'gpt-auditor', 'i930-r1.md');
  fs.writeFileSync(existing, 'Report-Task: i930-r1\n');
  const stale = s.runArgs(withReport(existing));
  assert.equal(stale.status, 2);
  assert.match(stale.stderr, /gpt-auditor report .* already exists; a round writes a new report/);
  fs.rmSync(existing);
  const missing = s.runArgs(withReport(path.join(s.herdrDir, 'nobody', 'i930-r1.md')));
  assert.equal(missing.status, 2);
  assert.match(missing.stderr, /report directory .*nobody is not a directory/);
  // The opus-auditor report obeys the same rule (one rule for both report paths).
  const ot = args.indexOf('--opus-report') + 1;
  const opusOutside = s.runArgs(args.map((a, i) => i === ot ? path.join(s.dir, 'elsewhere', 'o.md') : a));
  assert.equal(opusOutside.status, 2);
  assert.match(opusOutside.stderr, /opus-auditor report .* is outside the Codex writable roots/);
  untouched(s);
});

test('#930 a missing or unreadable Codex config, or one without writable roots, refuses (fail closed)', t => {
  const s = scenario(t);
  for (const [content, pattern] of [[null, /Codex config .* is not readable/], ['[other]\nx = 1\n', /no \[sandbox_workspace_write\] writable_roots/]]) {
    const config = path.join(s.dir, 'cfg.toml');
    fs.rmSync(config, { force: true });
    if (content !== null) fs.writeFileSync(config, content);
    s.env.MADO_CODEX_CONFIG = config;
    const r = s.run();
    assert.equal(r.status, 2, String(content));
    assert.match(r.stderr, pattern, String(content));
  }
  untouched(s);
});

test('#930 fix1 (gpt H2) a report directory under a writable root that this user cannot write is refused before any pane', t => {
  const s = scenario(t);
  const locked = path.join(s.herdrDir, 'gpt-auditor', 'locked');
  fs.mkdirSync(locked);
  fs.chmodSync(locked, 0o555);
  t.after(() => { if (fs.existsSync(locked)) fs.chmodSync(locked, 0o755); }); // runs after the fixture is removed
  const args = s.base();
  const at = args.indexOf('--gpt-report') + 1;
  const r = s.runArgs(args.map((a, i) => i === at ? path.join(locked, 'i930-r1.md') : a));
  assert.equal(r.status, 2, r.stdout + r.stderr);
  assert.match(r.stderr, /gpt-auditor report directory .*\/gpt-auditor\/locked is not writable/);
  assert.deepEqual(fs.readdirSync(locked), [], 'no probe or report left behind');
  untouched(s);
  // The writable directory beside it still dispatches, and the probe leaves nothing behind.
  const ok = s.run();
  assert.equal(ok.status, 0, ok.stderr + ok.stdout);
  assert.deepEqual(fs.readdirSync(path.join(s.herdrDir, 'gpt-auditor')).sort(), ['locked']);
});

test('#930 fix1 (gpt M1) a MADO_CODEX_CONFIG override prints a warning line; the real ~/.codex/config.toml prints none', t => {
  const s = scenario(t);
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const config = s.env.MADO_CODEX_CONFIG;
  const warning = `dispatch-audit: warning: MADO_CODEX_CONFIG=${config} replaces ~/.codex/config.toml for the report-root check; unset it outside tests`;
  assert.deepEqual(r.stderr.split('\n').filter(line => line.includes('MADO_CODEX_CONFIG')), [warning]);
  // A refused round warns too: the override decides which roots the refusal names.
  const refused = s.runArgs(s.base().map(a => a === s.head ? 'not-a-sha' : a));
  assert.equal(refused.status, 2);
  assert.ok(refused.stderr.includes(warning), refused.stderr);
  // Without the override the roots come from ~/.codex/config.toml, with no warning.
  const home = path.join(s.dir, 'home');
  fs.mkdirSync(path.join(home, '.codex'), { recursive: true });
  fs.copyFileSync(config, path.join(home, '.codex', 'config.toml'));
  delete s.env.MADO_CODEX_CONFIG;
  s.env.HOME = home;
  for (const name of ['gpt-auditor', 'opus-auditor']) fs.rmSync(path.join(s.herdrDir, name, 'i930-r1.md'), { force: true });
  s.setGpt({ dialog: true });
  s.setOpus({});
  const plain = s.runArgs([...s.base().map(a => a === 'i930-r1' ? 'i930-r2' : a)]);
  assert.doesNotMatch(plain.stderr, /MADO_CODEX_CONFIG/);
  assert.equal(plain.status, 0, plain.stderr + plain.stdout);
});

// #1019 (owner 2026-12-05 「dispatch-audit.sh 还是要修复下」): after /clear the live opus-auditor HUD read
// `[Sonnet 5.5] │ opus-auditor git:(HEAD*)` with no `Context N%`, so the Context 0% wait never ended and nothing was sent
// although the session was clear. The /clear gate now waits at most min(MADO_DISPATCH_CLEAR_SECS (default 10),
// MADO_DISPATCH_START_SECS) for: Context 0%, or, when the HUD shows no Context, an empty input box (listen-notify.py's
// classifier, dim suggestion = empty) with the agent idle or done. A HUD showing Context above 0% is never accepted.
// These tests send opus-auditor only: a record with gpt-auditor already acknowledged for the head, then --only opus.
// #1019 fix1 (L1): both /clear timeout reasons name the bound and the variables that set it.
const BOUND_NOTE = '(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS)';
const contextReason = bound => `/clear did not reach Context 0% on w1:p6 within ${bound}s ${BOUND_NOTE}; no prompt sent`;
const CONTEXT_PREFIX = '/clear did not reach Context 0% on w1:p6';
const seedGptAcked = s => {
  fs.mkdirSync(s.records, { recursive: true });
  fs.writeFileSync(path.join(s.records, 'i930-r1-dispatch.json'), JSON.stringify({ task: 'i930-r1', head: s.head,
    auditors: { 'gpt-auditor': { head: s.head, acked: true, acked_at: '2026-12-05T00:00:00Z' } } }));
};
const opusOnly = (t, opus, env = {}) => {
  const s = scenario(t, { opus });
  seedGptAcked(s);
  Object.assign(s.env, env);
  const started = performance.now();
  const r = s.run('--only', 'opus');
  return { s, r, ms: performance.now() - started, opus: s.opusS(), rec: s.record() };
};
const opusReason = r => (/^NOT DONE i930-r1: opus-auditor not acknowledged \((.*)\)$/m.exec(r.stderr) || [])[1];
const assertOpusAcked = ({ s, r, opus, rec }, label = '') => {
  assert.equal(r.status, 0, `${label}\n${r.stderr}${r.stdout}`);
  assert.match(r.stdout, new RegExp(`^dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged$`, 'm'), label);
  assert.equal(opus.prompts, 1, label);
  assert.equal(rec.auditors['opus-auditor'].acked, true, label);
  assert.equal(rec.auditors['opus-auditor'].reason, undefined, label);
};
const assertOpusRefused = ({ r, opus, rec }, label = '') => {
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

test('#1019 F1 the fake opus screens classify as listen-notify.py says (empty, dim, typing, stuck /clear, no box, dialog)', t => {
  const s = scenario(t);
  const fake = path.join(path.dirname(helper), 'fixtures/dispatch-audit/fake-herdr.cjs');
  const classify = text => {
    const code = 'import importlib.util,sys\nsp=importlib.util.spec_from_file_location("ln",sys.argv[1])\nm=importlib.util.module_from_spec(sp)\n'
      + 'sp.loader.exec_module(m)\nprint(m._claude_input_state(sys.stdin.read()))';
    const r = spawnSync('python3', ['-I', '-c', code, path.join(here, 'listen-notify.py')], { input: text, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  const states = [];
  for (const opus of [{ hudNoContext: true }, { hudNoContext: true, dimSuggestion: true }, { hudNoContext: true, boxText: 'half a sentence' },
    { hudNoContext: true, clearStuck: true }, { hudNoContext: true, noBox: true }, { hudNoContext: true, dialog: true }]) {
    s.setOpus(opus);
    const env = { ...s.env, MADO_FIXTURE_OPUS: JSON.stringify(opus) };
    for (const step of [['pane', 'send-text', 'w1:p6', '/clear'], ['pane', 'send-keys', 'w1:p6', 'Enter']]) spawnSync(fake, step, { env });
    states.push(classify(spawnSync(fake, ['pane', 'read', 'w1:p6', '--source', 'visible', '--format', 'ansi'], { env, encoding: 'utf8' }).stdout));
    if (opus.dimSuggestion) {
      const plain = spawnSync(fake, ['pane', 'read', 'w1:p6', '--source', 'recent-unwrapped'], { env, encoding: 'utf8' }).stdout;
      assert.match(plain, /Try "fix typecheck errors"/);
      assert.doesNotMatch(plain, /\x1b\[/);
    }
  }
  assert.deepEqual(states, ['empty', 'empty', 'typing', 'typing', 'unknown', 'dialog']);
});

test('#1019 T-a a HUD without Context after /clear, empty box, idle: one prompt, acknowledged', t => {
  const run = opusOnly(t, { hudNoContext: true });
  assertOpusAcked(run);
  // #1019 fix1: the pre-/clear fingerprint read (visible, ANSI) comes before Escape; the keys keep their order.
  assert.deepEqual(run.opus.events.filter(e => !e.startsWith('pane read')).slice(0, 3), ['pane send-keys Escape', 'pane send-text /clear', 'pane send-keys Enter']);
  assert.ok(run.opus.events.indexOf('pane read --source visible --format ansi') >= 0
    && run.opus.events.indexOf('pane read --source visible --format ansi') < run.opus.events.indexOf('pane send-keys Escape'), run.opus.events.join('\n'));
  assert.ok(run.opus.lastPrompt.includes(run.s.head) && run.opus.lastPrompt.includes('Report-Task: i930-r1'), run.opus.lastPrompt);
});

test('#1019 T-b Context 12% after /clear is refused with the existing reason, even with an empty box and an idle agent', t => {
  const run = opusOnly(t, { afterClearPercent: 12, statusAfterClear: 'idle' });
  assert.equal(assertOpusRefused(run), contextReason(0.8));
  assert.ok(run.opus.events.filter(event => event === 'pane read --source visible --format ansi').length >= 2,
    'the pre-clear and nonzero post-clear screen reads both completed');
  assert.equal(run.rec.auditors['gpt-auditor'].acked, true);
});

test('#1019 T-c Context 0% is acknowledged as before, whatever the box and the status', t => {
  assertOpusAcked(opusOnly(t, { noBox: true, statusAfterClear: 'working' }));
});

test('#1019 T-d/T-e/T-f/T-h/T-i no Context and not shown clear: refused with the box state and the status, no prompt', t => {
  for (const [opus, words] of [
    [{ hudNoContext: true, clearStuck: true }, ['typing', 'idle']],
    [{ hudNoContext: true, boxText: 'x y' }, ['typing', 'idle']],
    [{ hudNoContext: true, statusAfterClear: 'working' }, ['empty', 'working']],
    [{ hudNoContext: true, noBox: true }, ['unknown', 'idle']],
    [{ hudNoContext: true, statusAfterClear: 'blocked' }, ['empty', 'blocked']],
    [{ hudNoContext: true, statusAfterClear: 'unknown' }, ['empty', 'unknown']],
    [{ hudNoContext: true, statusAfterClear: null }, ['empty', 'no status']],
    [{ hudNoContext: true, dialog: true }, ['dialog', 'idle']],
  ]) {
    const label = JSON.stringify(opus);
    const reason = assertOpusRefused(opusOnly(t, opus, { MADO_DISPATCH_CLEAR_SECS: '0.2' }), label);
    assert.ok(!reason.startsWith(CONTEXT_PREFIX), label);
    assert.match(reason, /^\/clear was not confirmed on w1:p6 \(no Context in the HUD; /, label);
    for (const word of words) assert.ok(reason.includes(word), `${label}: ${reason} lacks ${word}`);
    assert.match(reason, /; no prompt sent$/, label);
  }
});

test('#1019 T-g a dim prompt suggestion in the box counts as empty', t => {
  assertOpusAcked(opusOnly(t, { hudNoContext: true, dimSuggestion: true }));
});

test('#1019 T1 decision table: HUD x box x status follows the oracle (seed 1019)', t => {
  let a = 1019;
  const rand = () => { a |= 0; a = a + 0x6D2B79F5 | 0; let x = Math.imul(a ^ a >>> 15, 1 | a); x = x + Math.imul(x ^ x >>> 7, 61 | x) ^ x; return ((x ^ x >>> 14) >>> 0) / 4294967296; };
  const BOX = { empty: {}, dim: { dimSuggestion: true }, text: { boxText: 'x y' }, noBox: { noBox: true } };
  const cells = [];
  for (const box of Object.keys(BOX)) for (const status of ['idle', 'done', 'working']) cells.push([12, box, status]);
  for (const box of Object.keys(BOX)) cells.push(['absent', box, 'working']);
  const pick = list => list[Math.floor(rand() * list.length)];
  for (let i = 0; i < 2; i++) cells.push([0, pick(Object.keys(BOX)), pick(['idle', 'done', 'working'])]);
  cells.push(['absent', pick(['empty', 'dim']), 'done'], ['absent', pick(Object.keys(BOX)), pick(['idle', 'done'])]);
  for (const [hud, box, status] of cells) {
    const label = `seed 1019 cell ${hud}/${box}/${status}`;
    const opus = { ...BOX[box], statusAfterClear: status, ...(hud === 'absent' ? { hudNoContext: true } : { afterClearPercent: hud }) };
    const ok = hud === 0 || (hud === 'absent' && ['empty', 'dim'].includes(box) && ['idle', 'done'].includes(status));
    // #1019 fix1: an accepted no-Context cell needs two polls (four herdr spawns) inside the bound; 0.2 s is too tight
    // under gate load, so accept cells get 3 s (acceptance returns early) and refusal cells keep the 0.2 s bound.
    const run = opusOnly(t, opus, { MADO_DISPATCH_CLEAR_SECS: ok ? '3' : '0.2' });
    if (ok) {
      // A working agent after /clear (Context 0%) is acknowledged at once by the prompt's working check.
      assertOpusAcked(run, label);
      continue;
    }
    const reason = assertOpusRefused(run, label);
    if (hud === 12) assert.equal(reason, contextReason(0.2), label);
    else { assert.ok(!reason.startsWith(CONTEXT_PREFIX), label); assert.ok(reason.includes(status), `${label}: ${reason}`); }
  }
});

test('#1019 T2 the /clear wait is bounded by min(MADO_DISPATCH_CLEAR_SECS, MADO_DISPATCH_START_SECS) on both paths', t => {
  const capped = opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_CLEAR_SECS: '300', MADO_DISPATCH_START_SECS: '0.8' });
  assert.match(assertOpusRefused(capped, 'CLEAR 300, START 0.8'), / within 0\.8s \(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\); no prompt sent$/);
  assert.ok(capped.ms < 3500, `CLEAR 300, START 0.8 took ${capped.ms} ms`);
  const short = opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_CLEAR_SECS: '0.05', MADO_DISPATCH_START_SECS: '4' });
  assert.match(assertOpusRefused(short, 'CLEAR 0.05, START 4'), / within 0\.05s \(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\); no prompt sent$/);
  assert.ok(short.ms < 3000, `CLEAR 0.05, START 4 took ${short.ms} ms`);
  // A deliberately blocked post-clear read cannot claim it observed Context 12% before this deadline.
  const noRead = opusOnly(t, { afterClearPercent: 12, slowRead: 3 }, { MADO_DISPATCH_CLEAR_SECS: '0.05', MADO_DISPATCH_START_SECS: '4' });
  assert.equal(assertOpusRefused(noRead, 'blocked read, CLEAR 0.05, START 4'),
    `/clear was not confirmed on w1:p6 (no screen read finished) within 0.05s ${BOUND_NOTE}; no prompt sent`);
  assert.ok(noRead.ms < 3000, `blocked read, CLEAR 0.05, START 4 took ${noRead.ms} ms`);
});

test('#1019 T3 an invalid MADO_DISPATCH_CLEAR_SECS exits 2 before any pane is touched', t => {
  for (const value of ['', '0', '-1', 'abc', '301', '1e3']) {
    const s = scenario(t);
    s.env.MADO_DISPATCH_CLEAR_SECS = value;
    const r = s.run();
    assert.equal(r.status, 2, `${JSON.stringify(value)}\n${r.stderr}`);
    assert.match(r.stderr, /^dispatch-audit: invalid MADO_DISPATCH_CLEAR_SECS$/m, JSON.stringify(value));
    untouched(s);
    assert.equal(fs.existsSync(path.join(s.records, 'i930-r1-dispatch.json')), false);
  }
});

test('#1019 T4 the retry gate is unchanged without Context: a swallowed prompt is not sent again', t => {
  const run = opusOnly(t, { hudNoContext: true, swallowFirst: true });
  assert.equal(run.r.status, 1, run.r.stderr);
  assert.equal(opusReason(run.r), 'prompt sent but the agent never reached working');
  assert.equal(run.opus.prompts, 1);
});

test('#1019 T7 a refused /clear gate leaves the round dispatchable with --only opus', t => {
  const run = opusOnly(t, { hudNoContext: true, statusAfterClear: 'working' }, { MADO_DISPATCH_CLEAR_SECS: '0.2' });
  assertOpusRefused(run);
  run.s.setOpus({ hudNoContext: true });
  run.s.env.MADO_DISPATCH_CLEAR_SECS = '3'; // #1019 fix1: the accepted rerun needs two polls; 0.2 s is too tight under load
  const again = run.s.run('--only', 'opus');
  assert.equal(again.status, 0, again.stderr + again.stdout);
  assert.equal(run.s.record().done, true);
  assert.equal(run.s.record().auditors['opus-auditor'].acked, true);
  assert.equal(run.s.opusS().prompts, 1);
});

// ---------------------------------------------------------------------------------------------------------------
// #1019 fix round 1 (i1019-audit1-agy1 F1 High, M4, M3, L1). With no Context in the HUD, an empty box and an idle agent
// are also what the pane shows BEFORE /clear (the audit's stale first read, or a dropped /clear), so they prove nothing.
// The gate now needs affirmative evidence: the screen changed from the one read before /clear, Claude's banner is on
// screen with no conversation row between it and the box, and two polls in a row agree. One hard deadline,
// min(CLEAR, START), bounds the whole wait: every herdr call and every sleep is clamped to what is left.
const B = bound => String(bound);
const noContextReason = bound => new RegExp(`^/clear was not confirmed on w1:p6 \\(no Context in the HUD; .*\\) within ${B(bound).replace('.', '\\.')}s `
  + `\\(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\\); no prompt sent$`);
const within = (run, bound, label = '') => assert.ok(run.ms < 1000 * bound + 2500, `${label}: took ${Math.round(run.ms)} ms for a ${bound}s bound`);
const refusedNoContext = (run, bound, label, ...words) => {
  const reason = assertOpusRefused(run, label);
  assert.match(reason, noContextReason(bound), label);
  for (const word of words) assert.ok(reason.includes(word), `${label}: ${reason} lacks ${word}`);
  within(run, bound, label);
  return reason;
};

test('#1019 fix1 N1 no Context before /clear and the /clear dropped: the unchanged conversation gets no prompt', t => {
  refusedNoContext(opusOnly(t, { preNoContext: true, clearIgnored: true }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }), 0.3, 'N1', 'empty', 'idle');
});

test('#1019 fix1 N2 a /clear that lands only after the deadline: still the old screen, no prompt', t => {
  refusedNoContext(opusOnly(t, { preNoContext: true, hudNoContext: true, clearDelayReads: 1000 }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }),
    0.3, 'N2', 'empty', 'idle');
});

test('#1019 fix1 N3 a half-cleared redraw is not cleared: conversation rows under the banner, or no banner at all', t => {
  for (const halfCleared of ['tail', 'blank']) {
    refusedNoContext(opusOnly(t, { hudNoContext: true, halfCleared }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }), 0.3, `N3 ${halfCleared}`, 'empty', 'idle');
  }
});

test('#1029 notice and block glyph tails refuse without a prompt', t => {
  for (const opus of [{ hudNoContext: true, halfCleared: 'indented' }, { hudNoContext: true, halfCleared: 'blocks' },
    { hudNoContext: true, noticeTail: true }]) {
    const run = opusOnly(t, opus, { MADO_DISPATCH_CLEAR_SECS: '0.3' });
    assertOpusRefused(run, JSON.stringify(opus));
    assert.equal(run.opus.prompts, 0);
    assert.equal(run.s.record().auditors['opus-auditor'].acked, false);
  }
});

test('#1029 a banner with appended conversation text is not a banner', t => {
  const run = opusOnly(t, { hudNoContext: true, halfCleared: 'bannerSuffix' }, { MADO_DISPATCH_CLEAR_SECS: '0.3' });
  assertOpusRefused(run);
});

test('#1029 already fresh short pane has a safe path', t => {
  const run = opusOnly(t, { preNoContext: true, preFresh: true, hudNoContext: true, halfCleared: 'short' },
    { MADO_DISPATCH_CLEAR_SECS: '3', MADO_DISPATCH_START_SECS: '3' });
  assertOpusAcked(run);
});

test('#1029 N11 a screen already proven fresh before /clear can remain identical', t => {
  assertOpusAcked(opusOnly(t, { preNoContext: true, preFresh: true, hudNoContext: true },
    { MADO_DISPATCH_CLEAR_SECS: '3', MADO_DISPATCH_START_SECS: '3' }));
});

test('#1019 fix1 N4 a /clear that lands after three stale reads: one prompt, sent only once the cleared screen showed', t => {
  const run = opusOnly(t, { preNoContext: true, hudNoContext: true, clearDelayReads: 3 });
  assertOpusAcked(run, 'N4');
  assert.strictEqual(run.opus.promptOnStale, false, 'N4: the prompt went into the screen from before /clear');
});

test('#1019 fix1 N5 a slow herdr cannot stretch the wait past the bound, and its timeout is the /clear reason', t => {
  for (const [opus, label] of [[{ hudNoContext: true, slowRead: 3 }, 'no Context'], [{ afterClearPercent: 12, slowRead: 3 }, 'Context 12%']]) {
    const run = opusOnly(t, opus, { MADO_DISPATCH_CLEAR_SECS: '0.3', MADO_DISPATCH_START_SECS: '0.8' });
    const reason = assertOpusRefused(run, `N5 ${label}`);
    assert.match(reason, /^\/clear (did not reach Context 0%|was not confirmed) on w1:p6\b.* within 0\.3s .*MADO_DISPATCH_CLEAR_SECS.*MADO_DISPATCH_START_SECS.*; no prompt sent$/, `N5 ${label}`);
    assert.doesNotMatch(reason, /herdr pane read (unavailable|failed)/, `N5 ${label}`);
    within(run, 0.3, `N5 ${label}`);
  }
});

test('#1019 fix1 N6 a long POLL sleep is cut to the time left', t => {
  refusedNoContext(opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_POLL_SECS: '5', MADO_DISPATCH_CLEAR_SECS: '0.3' }),
    0.3, 'N6', 'typing');
});

test('#1019 fix1 N7 both timeout reasons name the bound (formatted like 1, not 1.0) and the variables', t => {
  assert.equal(assertOpusRefused(opusOnly(t, { afterClearPercent: 12 }), 'N7a'), contextReason(0.8));
  assert.equal(assertOpusRefused(opusOnly(t, { afterClearPercent: 12 }, { MADO_DISPATCH_CLEAR_SECS: '1', MADO_DISPATCH_START_SECS: '4' }), 'N7b'),
    contextReason(1));
  assert.match(assertOpusRefused(opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_CLEAR_SECS: '0.2' }), 'N7c'),
    noContextReason(0.2));
});

test('#1019 fix1 N8 freshness table: a prompt only after Context 0% or a proven clear inside the bound (seed 10191)', t => {
  let a = 10191;
  const rand = () => { a |= 0; a = a + 0x6D2B79F5 | 0; let x = Math.imul(a ^ a >>> 15, 1 | a); x = x + Math.imul(x ^ x >>> 7, 61 | x) ^ x; return ((x ^ x >>> 14) >>> 0) / 4294967296; };
  const PRE = { context37: {}, noContext: { preNoContext: true } };
  const POST = {
    cleanNoContext: { hudNoContext: true }, cleanContext0: {}, dropped: { clearIgnored: true },
    delay2: { hudNoContext: true, clearDelayReads: 2 }, delayFar: { hudNoContext: true, clearDelayReads: 1000 },
    tail: { hudNoContext: true, halfCleared: 'tail' }, blank: { hudNoContext: true, halfCleared: 'blank' },
  };
  const cells = [['noContext', 'dropped', 'idle'], ['noContext', 'cleanNoContext', 'done'], ['context37', 'delay2', 'idle'],
    ['context37', 'dropped', 'idle'], ['noContext', 'delayFar', 'done'], ['context37', 'cleanContext0', 'working'],
    ['noContext', 'cleanNoContext', 'working']];
  const pick = list => list[Math.floor(rand() * list.length)];
  for (let i = 0; i < 6; i++) cells.push([pick(Object.keys(PRE)), pick(Object.keys(POST)), pick(['idle', 'done', 'working'])]);
  for (const [pre, post, status] of cells) {
    const label = `seed 10191 cell ${pre}/${post}/${status}`;
    const run = opusOnly(t, { ...PRE[pre], ...POST[post], statusAfterClear: status }, { MADO_DISPATCH_CLEAR_SECS: '1.5', MADO_DISPATCH_START_SECS: '4' });
    const ok = post === 'cleanContext0' || (['cleanNoContext', 'delay2'].includes(post) && status !== 'working');
    if (ok) {
      assertOpusAcked(run, label);
      assert.strictEqual(run.opus.promptOnStale, false, label);
      continue;
    }
    const reason = assertOpusRefused(run, label);
    within(run, 1.5, label);
    if (pre === 'context37' && ['dropped', 'delayFar'].includes(post)) assert.equal(reason, contextReason(1.5), label);
    else { assert.match(reason, noContextReason(1.5), label); assert.ok(reason.includes(status), `${label}: ${reason}`); }
  }
});

test('#1019 fix1 N9 the box classifier calls every one of these screens empty: only the new evidence tells them apart', t => {
  const s = scenario(t);
  const fake = path.join(path.dirname(helper), 'fixtures/dispatch-audit/fake-herdr.cjs');
  const code = 'import importlib.util,sys\nsp=importlib.util.spec_from_file_location("ln",sys.argv[1])\nm=importlib.util.module_from_spec(sp)\n'
    + 'sp.loader.exec_module(m)\nprint(m._claude_input_state(sys.stdin.read()))';
  const read = env => spawnSync(fake, ['pane', 'read', 'w1:p6', '--source', 'visible', '--format', 'ansi'], { env, encoding: 'utf8' }).stdout;
  const screens = [];
  for (const opus of [{ preNoContext: true }, { hudNoContext: true }, { hudNoContext: true, halfCleared: 'tail' }, { hudNoContext: true, halfCleared: 'blank' }]) {
    s.setOpus(opus);
    const env = { ...s.env, MADO_FIXTURE_OPUS: JSON.stringify(opus) };
    if (!opus.preNoContext) for (const step of [['pane', 'send-text', 'w1:p6', '/clear'], ['pane', 'send-keys', 'w1:p6', 'Enter']]) spawnSync(fake, step, { env });
    screens.push(read(env));
  }
  const states = screens.map(text => {
    const r = spawnSync('python3', ['-I', '-c', code, path.join(here, 'listen-notify.py')], { input: text, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  });
  assert.deepEqual(states, ['empty', 'empty', 'empty', 'empty']);
  assert.match(screens[0], /❯ Audit round/);
  assert.match(screens[2], /Claude Code v/);
  assert.match(screens[2], /⏺/);
  assert.doesNotMatch(screens[3], /Claude Code v/);
  assert.notEqual(screens[0], screens[1]);
});

test('#1019 fix1 N12 one qualifying poll is not enough: a second one must agree before the deadline', t => {
  const run = opusOnly(t, { hudNoContext: true, slowRead: 0.3 }, { MADO_DISPATCH_CLEAR_SECS: '1.2', MADO_DISPATCH_START_SECS: '4' });
  assertOpusRefused(run, 'N12');
  within(run, 1.2, 'N12');
});

// Adversary gaps (i1019 fix1 matrix attack): the two polls must agree and be consecutive; the banner must be at the top;
// every conversation marker counts; a notice row above the box is not conversation.
test('#1019 fix1 G1 two qualifying polls that differ, or that a non-qualifying poll separates, are not two agreeing polls', t => {
  for (const flicker of ['ab', 'typing']) {
    refusedNoContext(opusOnly(t, { hudNoContext: true, flicker }, { MADO_DISPATCH_CLEAR_SECS: '0.6' }), 0.6, `G1 ${flicker}`, 'idle');
  }
});

test('#1019 fix1 G2/G3 a banner-like row lower down, or a user row without a reply, is still a conversation', t => {
  for (const halfCleared of ['scrolled', 'user']) {
    refusedNoContext(opusOnly(t, { hudNoContext: true, halfCleared }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }), 0.3, `G ${halfCleared}`, 'empty', 'idle');
  }
});

test('#1019 fix1 G4 a notice row above the box (live `✘ Auto-update failed`) is not conversation: acknowledged', t => {
  const run = opusOnly(t, { hudNoContext: true, notice: true });
  assertOpusAcked(run, 'G4');
  assert.strictEqual(run.opus.promptOnStale, false, 'G4');
});

// Final review (tdd-reviewer M1, L1): a banner is Claude's logo row naming `Claude Code v<n>` on top, and only blank rows
// or right-aligned notices may follow it above the box; a reason never claims a HUD it did not read.
test('#1019 fix1 R1 prose naming Claude Code on the top rows is not the banner: a stale conversation gets no prompt', t => {
  refusedNoContext(opusOnly(t, { hudNoContext: true, halfCleared: 'prose' }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }), 0.3, 'R1', 'empty', 'idle');
});

test('#1019 fix1 R2 the live fresh-session capture without its Context line counts as cleared', t => {
  const run = opusOnly(t, { hudNoContext: true, afterFixture: 'idle-fresh.ansi' });
  assertOpusAcked(run, 'R2');
  assert.strictEqual(run.opus.promptOnStale, false, 'R2');
});

test('#1019 fix1 R3 when no screen read finished, the reason says so instead of naming a HUD', t => {
  const run = opusOnly(t, { afterClearPercent: 12, slowRead: 3 }, { MADO_DISPATCH_CLEAR_SECS: '0.3', MADO_DISPATCH_START_SECS: '0.8' });
  const reason = assertOpusRefused(run, 'R3');
  assert.match(reason, /^\/clear was not confirmed on w1:p6 \(no screen read finished\) within 0\.3s \(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\); no prompt sent$/);
  within(run, 0.3, 'R3');
});

// #1020 (owner 2026-12-05 「批准建 --adopt 小票」): when the delegator sent an audit prompt by hand, `dispatch-audit.sh
// adopt` writes the stage-1 record instead of a hand edit: the real time (the moment adopt read the pane), manual: true
// and a mandatory --reason, and acked only for an auditor whose agent herdr shows `working` at that moment. It sends no
// keys and no prompt (one read-only `herdr agent list`). A refusal (exit 2) writes nothing. No option skips the pane read.
const NO_PANE_ARGS = new Set(['--gpt-pane', '--gpt-cwd', '--opus-pane']);
const adoptBase = s => {
  const b = s.base();
  const out = ['adopt', b[0]];
  for (let i = 1; i < b.length; i += 2) if (!NO_PANE_ARGS.has(b[i])) out.push(b[i], b[i + 1]);
  return out;
};
const adoptArgs = (s, { only, reason = 'prompt sent by hand after w1:p5 failed', gptPane, opusPane, extra = [], args } = {}) => [
  ...(args ?? adoptBase(s)), ...(reason === null ? [] : ['--reason', reason]), ...(only ? ['--only', only] : []),
  ...(gptPane ? ['--gpt-pane', gptPane] : []), ...(opusPane ? ['--opus-pane', opusPane] : []), ...extra];
const adopt = (s, o) => s.runArgs(adoptArgs(s, o));
const editFake = (s, which, fn) => {
  const file = path.join(s.dir, `${which}-state.json`);
  const st = JSON.parse(fs.readFileSync(file, 'utf8'));
  fn(st);
  fs.writeFileSync(file, JSON.stringify(st));
};
const setStatus = (s, { gpt, opus }) => {
  if (gpt !== undefined) editFake(s, 'gpt', st => { st.status = gpt; });
  if (opus !== undefined) editFake(s, 'opus', st => { st.status = opus; });
};
const recordPath = s => path.join(s.records, 'i930-r1-dispatch.json');
const recState = s => {
  const file = recordPath(s);
  if (!fs.existsSync(file)) return { exists: false };
  return { exists: true, bytes: fs.readFileSync(file, 'utf8'), mtimeMs: fs.statSync(file).mtimeMs };
};
const fakeMarks = s => ({ gpt: s.gptS().events, gptPrompts: s.gptS().prompts, opus: s.opusS().events, opusPrompts: s.opusS().prompts });
const reportOf = (s, name) => path.join(s.herdrDir, name, 'i930-r1.md');
const ISO = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/;
const secs = iso => Date.parse(iso) / 1000;
const ADOPT_USAGE = /^usage: dispatch-audit\.sh adopt /m;
function assertAdoptRefused(s, run, patterns, { usage = false, label = '' } = {}) {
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
function rng1020(seed) {
  let a = seed;
  return () => {
    a |= 0; a = a + 0x6D2B79F5 | 0;
    let x = Math.imul(a ^ a >>> 15, 1 | a);
    x = x + Math.imul(x ^ x >>> 7, 61 | x) ^ x;
    return ((x ^ x >>> 14) >>> 0) / 4294967296;
  };
}
const esc1020 = v => v.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

test('i1020 A1 adopt gpt, then opus: a manual entry each, the other kept, done only when both', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const t0 = Math.floor(Date.now() / 1000);
  const a = adopt(s, { only: 'gpt', reason: 'w1:p5 working, prompt lost' });
  const t1 = Math.ceil(Date.now() / 1000);
  assert.equal(a.status, 1, a.stderr + a.stdout);
  assert.deepEqual(a.stdout.trim().split('\n'), [
    `record: ${recordPath(s)}`,
    `report: gpt-auditor ${reportOf(s, 'gpt-auditor')}`,
    `adopted i930-r1 @ ${s.head}: gpt-auditor acknowledged by hand (manual: w1:p5 working, prompt lost)`]);
  assert.match(a.stderr, /^NOT DONE i930-r1: opus-auditor not acknowledged \(not dispatched for this head\)$/m);
  let rec = s.record();
  assert.equal(rec.done, false);
  assert.equal(rec.task, 'i930-r1');
  assert.equal(rec.head, s.head);
  assert.deepEqual(rec.auditors['opus-auditor'], { head: s.head, acked: false, reason: 'not dispatched for this head' });
  const gpt = rec.auditors['gpt-auditor'];
  const args = adoptBase(s);
  assert.deepEqual({ ...gpt, dispatched_at: 'T', acked_at: 'T' }, { pane: 'w1:p5', request: args[args.indexOf('--gpt-request') + 1],
    report: reportOf(s, 'gpt-auditor'), head: s.head, dispatched_at: 'T', acked: true, acked_at: 'T', manual: true,
    manual_reason: 'w1:p5 working, prompt lost' });
  assert.match(gpt.dispatched_at, ISO);
  assert.equal(gpt.acked_at, gpt.dispatched_at);
  assert.ok(t0 <= secs(gpt.dispatched_at) && secs(gpt.dispatched_at) <= t1, `${gpt.dispatched_at} not in [${t0}, ${t1}]`);

  setStatus(s, { opus: 'working' });
  const b = adopt(s, { only: 'opus', reason: 'r2' });
  assert.equal(b.status, 0, b.stderr + b.stdout);
  assert.deepEqual(b.stdout.trim().split('\n'), [
    `record: ${recordPath(s)}`,
    `report: opus-auditor ${reportOf(s, 'opus-auditor')}`,
    `adopted i930-r1 @ ${s.head}: opus-auditor acknowledged by hand (manual: r2)`,
    `dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged`]);
  assert.doesNotMatch(b.stderr, /NOT DONE/);
  rec = s.record();
  assert.deepEqual(rec.auditors['gpt-auditor'], gpt, 'adopting opus-auditor changed the gpt-auditor entry');
  assert.equal(rec.auditors['opus-auditor'].manual, true);
  assert.equal(rec.auditors['opus-auditor'].manual_reason, 'r2');
  assert.equal(rec.auditors['opus-auditor'].pane, 'w1:p6');
  assert.equal(rec.done, true);
});

test('i1020 A2 both working, no --only: done in one run, one clock second for both entries, inside the run', t => {
  const s = scenario(t);
  s.env.TZ = 'Asia/Shanghai'; // a local-time stamp ending in Z would fall outside the bracket
  setStatus(s, { gpt: 'working', opus: 'working' });
  const t0 = Math.floor(Date.now() / 1000);
  const r = adopt(s, { reason: 'r' });
  const t1 = Math.ceil(Date.now() / 1000);
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.deepEqual(r.stdout.trim().split('\n'), [
    `record: ${recordPath(s)}`,
    `report: gpt-auditor ${reportOf(s, 'gpt-auditor')}`,
    `report: opus-auditor ${reportOf(s, 'opus-auditor')}`,
    `adopted i930-r1 @ ${s.head}: gpt-auditor acknowledged by hand (manual: r)`,
    `adopted i930-r1 @ ${s.head}: opus-auditor acknowledged by hand (manual: r)`,
    `dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged`]);
  assert.doesNotMatch(r.stderr, /NOT DONE/);
  const rec = s.record();
  assert.equal(rec.done, true);
  const stamps = new Set();
  for (const name of ['gpt-auditor', 'opus-auditor']) {
    const e = rec.auditors[name];
    assert.equal(e.manual, true, name);
    assert.match(e.dispatched_at, ISO, name);
    assert.equal(e.acked_at, e.dispatched_at, name);
    assert.ok(t0 <= secs(e.dispatched_at) && secs(e.dispatched_at) <= t1, `${name} ${e.dispatched_at} not in [${t0}, ${t1}]`);
    stamps.add(e.dispatched_at);
  }
  assert.equal(stamps.size, 1, 'one clock read for the run');
});

test('i1020 A3 the adopt order does not change the record: gpt;opus, opus;gpt and one run agree', t => {
  const normal = s => {
    const rec = JSON.parse(JSON.stringify(s.record()).split(s.dir).join('<dir>').split(s.head).join('<head>'));
    for (const e of Object.values(rec.auditors)) {
      assert.equal(e.acked_at, e.dispatched_at);
      e.dispatched_at = 'T';
      e.acked_at = 'T';
    }
    return rec;
  };
  const results = [];
  for (const order of [['gpt', 'opus'], ['opus', 'gpt'], [null]]) {
    const s = scenario(t);
    setStatus(s, { gpt: 'working', opus: 'working' });
    let last;
    for (const only of order) last = adopt(s, { only: only ?? undefined, reason: 'same reason' });
    assert.equal(last.status, 0, `${order}: ${last.stderr}${last.stdout}`);
    results.push(normal(s));
  }
  assert.deepEqual(results[1], results[0]);
  assert.deepEqual(results[2], results[0]);
});

test('i1020 A3b adopting opus-auditor after a normal gpt-auditor dispatch keeps the normal entry as it is', t => {
  const s = scenario(t, { opus: { neverStarts: true } });
  assert.equal(s.run('--only', 'gpt').status, 1);
  const normalGpt = s.record().auditors['gpt-auditor'];
  assert.equal(normalGpt.acked, true);
  assert.ok(!('manual' in normalGpt));
  // Adversary gap 2: the failed opus entry carries an old dispatched_at; adopt must not keep it.
  const seeded = s.record();
  seeded.auditors['opus-auditor'].dispatched_at = '2026-01-01T00:00:00Z';
  fs.writeFileSync(recordPath(s), JSON.stringify(seeded));
  setStatus(s, { opus: 'working' });
  const t0 = Math.floor(Date.now() / 1000);
  const r = adopt(s, { only: 'opus' });
  const t1 = Math.ceil(Date.now() / 1000);
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const rec = s.record();
  const op = rec.auditors['opus-auditor'];
  assert.equal(op.acked_at, op.dispatched_at);
  assert.ok(t0 <= secs(op.dispatched_at) && secs(op.dispatched_at) <= t1, `${op.dispatched_at} not in [${t0}, ${t1}]`);
  assert.deepEqual(rec.auditors['gpt-auditor'], normalGpt);
  assert.equal(rec.auditors['opus-auditor'].manual, true);
  assert.ok(!('reason' in rec.auditors['opus-auditor']), 'the old not-acknowledged reason was kept');
  assert.equal(rec.done, true);
});

test('i1020 A4 an adopted entry has the normal acknowledged entry\'s keys plus manual and manual_reason, the reason verbatim', t => {
  const x = scenario(t);
  assert.equal(x.run().status, 0);
  const keys = Object.keys(x.record().auditors['gpt-auditor']);
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  const reason = 'pane "w1:p5" — working since 10:02; it\'s $HOME `x`';
  const r = adopt(s, { reason });
  assert.equal(r.status, 0, r.stderr + r.stdout);
  for (const name of ['gpt-auditor', 'opus-auditor']) {
    const e = s.record().auditors[name];
    assert.deepEqual(Object.keys(e).sort(), [...keys, 'manual', 'manual_reason'].sort(), name);
    assert.strictEqual(e.manual, true);
    assert.strictEqual(e.acked, true);
    assert.equal(e.manual_reason, reason);
    assert.match(e.head, /^[0-9a-f]{40}$/);
  }
  assert.ok(r.stdout.includes(`(manual: ${reason})`), r.stdout);
});

test('i1020 A4b a report through a symlinked directory is recorded and printed with its real path', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const link = path.join(s.dir, 'mado');
  fs.symlinkSync(s.herdrDir, link);
  const args = adoptBase(s);
  const at = args.indexOf('--gpt-report') + 1;
  args[at] = args[at].replace(s.herdrDir, link);
  const r = s.runArgs(adoptArgs(s, { args, only: 'gpt' }));
  assert.equal(r.status, 1, r.stderr + r.stdout);
  assert.match(r.stdout, new RegExp(`^report: gpt-auditor ${esc1020(reportOf(s, 'gpt-auditor'))}$`, 'm'));
  assert.equal(s.record().auditors['gpt-auditor'].report, reportOf(s, 'gpt-auditor'));
  assert.notEqual(args[at], reportOf(s, 'gpt-auditor'));
});

test('i1020 A5 adopt only reads herdr: one agent list per run, no key, no prompt, no rename', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  const runs = [adopt(s, { only: 'gpt' }), adopt(s, { only: 'opus' })];
  assert.deepEqual(runs.map(r => r.status), [1, 0], runs.map(r => r.stderr).join('\n'));
  const s2 = scenario(t);
  setStatus(s2, { gpt: 'working', opus: 'working' });
  assert.equal(adopt(s2).status, 0);
  for (const [x, n] of [[s, 2], [s2, 1]]) {
    assert.deepEqual(x.gptS().events, Array(n).fill('agent-list'));
    assert.equal(x.gptS().prompts, 0);
    assert.deepEqual(x.opusS().events, []);
    assert.equal(x.opusS().prompts, 0);
    assert.equal(x.gptS().name, 'gpt-auditor');
    assert.equal(x.opusS().name, 'opus-auditor');
    assert.equal(x.gptS().status, 'working');
    assert.equal(x.opusS().status, 'working');
  }
});

test('i1020 A6 a given pane is looked up by pane (the name may be lost); without it the name must be unique', t => {
  const s = scenario(t);
  editFake(s, 'gpt', st => { st.name = 'gpt-renamed'; st.status = 'working'; });
  assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/gpt-auditor/, /no unique|not unique|unambiguous/i], { label: 'A6b' });
  const r = adopt(s, { only: 'gpt', gptPane: 'w1:p5' });
  assert.equal(r.status, 1, r.stderr + r.stdout);
  assert.equal(s.record().auditors['gpt-auditor'].pane, 'w1:p5');
  assert.equal(s.record().auditors['gpt-auditor'].manual, true);

  const o = scenario(t);
  editFake(o, 'opus', st => { st.name = 'opus-x'; st.status = 'working'; });
  assertAdoptRefused(o, () => adopt(o, { only: 'opus' }), [/opus-auditor/, /no unique|not unique|unambiguous/i], { label: 'A6c' });
  const ro = adopt(o, { only: 'opus', opusPane: 'w1:p6' });
  assert.equal(ro.status, 1, ro.stderr + ro.stdout);
  assert.equal(o.record().auditors['opus-auditor'].pane, 'w1:p6');
});

test('i1020 A7 a record for another head or another task is replaced; its acknowledgments never carry over', t => {
  for (const variant of ['head', 'task']) {
    const s = scenario(t);
    fs.mkdirSync(s.records, { recursive: true });
    const old = { pane: 'w1:p6', request: '/x', report: '/y', head: variant === 'head' ? '0'.repeat(40) : s.head,
      dispatched_at: '2026-01-01T00:00:00Z', acked: true, acked_at: '2026-01-01T00:00:00Z' };
    fs.writeFileSync(recordPath(s), JSON.stringify({ task: variant === 'task' ? 'other' : 'i930-r1', worktree: s.wt, branch: 'task/930-demo',
      head: old.head, auditors: { 'gpt-auditor': { ...old, pane: 'w1:p5' }, 'opus-auditor': old }, done: true }));
    setStatus(s, { gpt: 'working' });
    const r = adopt(s, { only: 'gpt' });
    assert.equal(r.status, 1, `${variant}: ${r.stderr}${r.stdout}`);
    const rec = s.record();
    assert.equal(rec.task, 'i930-r1', variant);
    assert.equal(rec.head, s.head, variant);
    assert.deepEqual(rec.auditors['opus-auditor'], { head: s.head, acked: false, reason: 'not dispatched for this head' }, variant);
    assert.equal(rec.auditors['gpt-auditor'].manual, true, variant);
    assert.equal(rec.done, false, variant);
  }
});

// #1020 WI-2: every refusal exits 2 with `dispatch-audit: refused: <reason>` (or the adopt usage line) and leaves the
// record as it was (absent, or the same bytes and mtime) and the panes untouched (at most one `agent list`).
const withArg = (s, key, value) => {
  const args = adoptBase(s);
  args[args.indexOf(key) + 1] = value;
  return args;
};
const REFUSALS_1020 = [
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
const seedPlaceholders = s => {
  fs.mkdirSync(s.records, { recursive: true });
  const ph = { head: s.head, acked: false, reason: 'not dispatched for this head' };
  fs.writeFileSync(recordPath(s), JSON.stringify({ task: 'i930-r1', worktree: s.wt, branch: 'task/930-demo', head: s.head,
    auditors: { 'gpt-auditor': ph, 'opus-auditor': ph }, done: false }, null, 2) + '\n');
};

test('i1020 R1 each refusal names its case and changes nothing (record absent, or same bytes and mtime)', t => {
  for (const row of REFUSALS_1020) {
    for (const seeded of row.seeded ? [false, true] : [false]) {
      const s = scenario(t);
      setStatus(s, { gpt: 'working', opus: 'working', ...(row.status ?? {}) });
      if (seeded) seedPlaceholders(s);
      row.prep?.(s);
      assertAdoptRefused(s, () => row.run(s), row.re, { usage: row.usage, label: `${row.name}${seeded ? ' (record present)' : ''}` });
    }
  }
});

test('i1020 R1b no --only and one auditor not working: refused, and the working one gets no entry either', t => {
  for (const seeded of [false, true]) {
    const s = scenario(t);
    setStatus(s, { gpt: 'working', opus: 'idle' });
    if (seeded) seedPlaceholders(s);
    assertAdoptRefused(s, () => adopt(s), [/opus-auditor .*idle/], { label: `R1b seeded=${seeded}` });
    if (!seeded) assert.equal(fs.existsSync(recordPath(s)), false);
  }
});

test('i1020 R2 a failing or missing herdr refuses (exit 2), never NOT DONE', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  const bin = path.join(s.dir, 'bin-fail');
  fs.mkdirSync(bin);
  fs.writeFileSync(path.join(bin, 'herdr'), '#!/bin/bash\necho boom >&2\nexit 1\n', { mode: 0o755 });
  const path0 = s.env.PATH;
  s.env.PATH = `${bin}:${path0}`;
  let r = assertAdoptRefused(s, () => adopt(s), [/herdr agent list failed: boom/], { label: 'R2a' });
  assert.doesNotMatch(r.stderr, /NOT DONE/);
  const empty = path.join(s.dir, 'bin-none');
  fs.mkdirSync(empty);
  for (const tool of ['git', 'python3', 'bash', 'dirname', 'env']) {
    const found = spawnSync('/usr/bin/which', [tool], { encoding: 'utf8', env: { PATH: path0 } }).stdout.trim();
    if (found) fs.symlinkSync(found, path.join(empty, tool));
  }
  s.env.PATH = empty;
  r = assertAdoptRefused(s, () => adopt(s), [/herdr agent list unavailable: (FileNotFoundError|OSError)/], { label: 'R2b' });
  assert.doesNotMatch(r.stderr, /NOT DONE/);
  s.env.PATH = path0;
});

test('i1020 R3 accepted iff every target is working, unacknowledged, with no stale report; refusals write nothing (seed 1020)', t => {
  const rand = rng1020(1020);
  const pick = list => list[Math.floor(rand() * list.length)];
  const STATUSES = ['working', 'idle', 'done', 'blocked', null, 'unknown'];
  for (let trial = 0; trial < 24; trial++) {
    const bias = trial % 2 === 0;
    const draw = {
      gpt: bias ? 'working' : pick(STATUSES), opus: bias ? 'working' : pick(STATUSES), only: pick([null, 'gpt', 'opus']),
      prior: pick(['absent', 'gptManual', 'opusNormal', 'otherHead']),
      gptReport: bias ? pick(['missing', 'missing', 'future']) : pick(['missing', 'stale', 'future']),
      opusReport: bias ? pick(['missing', 'missing', 'future']) : pick(['missing', 'stale', 'future']),
      reason: bias ? 'r' : pick(['r', 'r', '  ']),
    };
    const label = `seed 1020 trial ${trial} ${JSON.stringify(draw)}`;
    const s = scenario(t);
    const priorEntry = (name, h) => ({ pane: name === 'gpt-auditor' ? 'w1:p5' : 'w1:p6', request: '/r', report: reportOf(s, name), head: h,
      dispatched_at: '2026-01-01T00:00:00Z', acked: true, acked_at: '2026-01-01T00:00:00Z' });
    if (draw.prior === 'gptManual') {
      setStatus(s, { gpt: 'working' });
      assert.equal(adopt(s, { only: 'gpt' }).status, 1, label);
    } else if (draw.prior !== 'absent') {
      fs.mkdirSync(s.records, { recursive: true });
      const h = draw.prior === 'otherHead' ? 'f'.repeat(40) : s.head;
      const auditors = draw.prior === 'otherHead'
        ? { 'gpt-auditor': priorEntry('gpt-auditor', h), 'opus-auditor': priorEntry('opus-auditor', h) }
        : { 'gpt-auditor': { head: h, acked: false, reason: 'x' }, 'opus-auditor': priorEntry('opus-auditor', h) };
      fs.writeFileSync(recordPath(s), JSON.stringify({ task: 'i930-r1', worktree: s.wt, branch: 'task/930-demo', head: h, auditors, done: draw.prior === 'otherHead' }));
    }
    const priorRec = fs.existsSync(recordPath(s)) ? s.record() : null;
    setStatus(s, { gpt: draw.gpt, opus: draw.opus });
    const now = Math.floor(Date.now() / 1000);
    for (const [name, kind] of [['gpt-auditor', draw.gptReport], ['opus-auditor', draw.opusReport]]) {
      if (kind === 'missing') continue;
      fs.writeFileSync(reportOf(s, name), 'Report-Task: i930-r1\n');
      const m = kind === 'stale' ? now - 1 : now + 5;
      fs.utimesSync(reportOf(s, name), m, m);
    }
    const targets = draw.only === null ? ['gpt', 'opus'] : [draw.only];
    const ackedBefore = short => draw.prior === 'gptManual' ? short === 'gpt' : draw.prior === 'opusNormal' ? short === 'opus' : false;
    const refuse = draw.reason.trim() === '' || targets.some(x => draw[x] !== 'working' || ackedBefore(x) || draw[`${x}Report`] === 'stale');
    const run = () => adopt(s, { only: draw.only ?? undefined, reason: draw.reason });
    if (refuse) {
      assertAdoptRefused(s, run, [], { label });
      continue;
    }
    const r = run();
    const rec = s.record();
    const full = { gpt: 'gpt-auditor', opus: 'opus-auditor' };
    for (const x of targets) {
      const e = rec.auditors[full[x]];
      assert.equal(e.acked, true, label);
      assert.equal(e.manual, true, label);
      assert.equal(e.acked_at, e.dispatched_at, label);
      assert.ok(secs(e.dispatched_at) >= now, `${label}: ${e.dispatched_at} is older than the run`);
    }
    for (const x of ['gpt', 'opus'].filter(y => !targets.includes(y))) {
      const e = rec.auditors[full[x]];
      if (priorRec && draw.prior !== 'otherHead') assert.deepEqual(e, priorRec.auditors[full[x]], label);
      else assert.equal(e.acked, false, label);
      assert.ok(!(e.acked && e.manual && draw[x] !== 'working' && draw.prior !== 'gptManual'), label);
    }
    const done = rec.auditors['gpt-auditor'].acked === true && rec.auditors['opus-auditor'].acked === true;
    assert.equal(rec.done, done, label);
    assert.equal(r.status, done ? 0 : 1, `${label}\n${r.stderr}${r.stdout}`);
  }
});

test('i1020 R4 adopting an acknowledged auditor again is refused and changes nothing, after adopt or after a normal dispatch', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  assert.equal(adopt(s).status, 0);
  for (const only of [undefined, 'gpt', 'opus']) {
    assertAdoptRefused(s, () => adopt(s, { only }), [new RegExp(`already acknowledged i930-r1 at ${s.head}`)], { label: `again ${only}` });
  }
  const n = scenario(t);
  assert.equal(n.run().status, 0);
  setStatus(n, { gpt: 'working', opus: 'working' });
  assertAdoptRefused(n, () => adopt(n), [/already acknowledged/], { label: 'after normal' });
  assert.ok(!('manual' in n.record().auditors['gpt-auditor']));
});

test('i1020 R5 a report older than the adopt second is refused; missing or newer is accepted and left untouched', t => {
  for (const [kind, offset] of [['missing', null], ['now-1', -1], ['now-60', -60], ['now+5', 5]]) {
    const s = scenario(t);
    setStatus(s, { gpt: 'working' });
    const file = reportOf(s, 'gpt-auditor');
    if (offset !== null) {
      fs.writeFileSync(file, 'Report-Task: i930-r1\n');
      const m = Math.floor(Date.now() / 1000) + offset;
      fs.utimesSync(file, m, m);
    }
    const before = offset === null ? null : { bytes: fs.readFileSync(file, 'utf8'), mtimeMs: fs.statSync(file).mtimeMs };
    if (offset !== null && offset < 0) {
      assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/gpt-auditor report .* is older than/], { label: kind });
      continue;
    }
    const r = adopt(s, { only: 'gpt' });
    assert.equal(r.status, 1, `${kind}: ${r.stderr}${r.stdout}`);
    assert.equal(s.record().auditors['gpt-auditor'].report, file, kind);
    if (before) assert.deepEqual({ bytes: fs.readFileSync(file, 'utf8'), mtimeMs: fs.statSync(file).mtimeMs }, before, kind);
    else assert.equal(fs.existsSync(file), false, kind);
  }
});

test('i1020 R5b stale guard over seeded offsets: refused iff the report is older than the adopt second (seed 1020)', t => {
  const rand = rng1020(10201);
  for (let i = 0; i < 8; i++) {
    const sign = i % 2 === 0 ? -1 : 1;
    const offset = sign < 0 ? -(1 + Math.floor(rand() * 3600)) : 5 + Math.floor(rand() * 3595);
    const s = scenario(t);
    setStatus(s, { gpt: 'working' });
    const file = reportOf(s, 'gpt-auditor');
    fs.writeFileSync(file, 'x\n');
    const m = Math.floor(Date.now() / 1000) + offset;
    fs.utimesSync(file, m, m);
    if (offset < 0) assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/older than/], { label: `offset ${offset}` });
    else assert.equal(adopt(s, { only: 'gpt' }).status, 1, `offset ${offset}`);
  }
});

test('i1020 R6 no option skips the pane read: unknown, duplicate or valueless options are a usage error before herdr', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  for (const extra of [['--force', 'x'], ['--skip-check', 'x'], ['--acked', 'true'], ['--manual', 'true'], ['--reason', 'again'], ['--gpt-cwd', s.dir], ['--reason']]) {
    assertAdoptRefused(s, () => adopt(s, { only: 'gpt', extra }), [], { usage: true, label: extra.join(' ') });
    assert.deepEqual(s.gptS().events, [], extra.join(' '));
  }
  assert.equal(fs.existsSync(recordPath(s)), false);
});

test('i1020 R7 (coverage) adopt usage: no task, an option as task, an unsafe task, a missing option, a bad --only', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const args = adoptArgs(s, { only: 'gpt' });
  const noReport = args.filter((a, i) => a !== '--gpt-report' && args[i - 1] !== '--gpt-report');
  for (const [label, argv, re] of [['no task', ['adopt'], ADOPT_USAGE], ['option as task', ['adopt', '-x', ...args.slice(2)], ADOPT_USAGE],
    ['missing --gpt-report', noReport, ADOPT_USAGE], ['--only both', adoptArgs(s, { only: 'both' }), ADOPT_USAGE]]) {
    assertAdoptRefused(s, () => s.runArgs(argv), [re], { usage: true, label });
  }
  // An unsafe task ID: the normal path's one-line message, with the adopt usage after it.
  const unsafe = s.runArgs(['adopt', '../i930', ...args.slice(2)]);
  assert.equal(unsafe.status, 2);
  assert.match(unsafe.stderr, /^dispatch-audit: invalid task '\.\.\/i930'; usage: dispatch-audit\.sh adopt /m);
  assert.equal(fs.existsSync(recordPath(s)), false);
  assert.deepEqual(s.gptS().events, []);
});

test('i1020 R8 (coverage) a malformed agent list refuses; a corrupt record is replaced, not trusted', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  const path0 = s.env.PATH;
  for (const [label, body] of [['agents not a list', '{"result":{"agents":{}}}'], ['not JSON', 'agent list'], ['no result', '{"id":1}']]) {
    const bin = path.join(s.dir, `bin-${label.replace(/\W+/g, '-')}`);
    fs.mkdirSync(bin);
    const input = path.join(bin, 'agents.txt');
    fs.writeFileSync(input, `${body}\n`);
    fs.symlinkSync(listFake, path.join(bin, 'herdr'));
    s.env.PATH = `${bin}:${path0}`;
    s.env.MADO_FIXTURE_AGENT_LIST_FILE = input;
    assertAdoptRefused(s, () => adopt(s), [/herdr agent list did not return an agent list/], { label });
  }
  s.env.PATH = path0;
  delete s.env.MADO_FIXTURE_AGENT_LIST_FILE;
  fs.mkdirSync(s.records, { recursive: true });
  fs.writeFileSync(recordPath(s), '{ "task": "i930-r1", "auditors": {"gpt-auditor": {"acked": true');
  const r = adopt(s, { only: 'gpt' });
  assert.equal(r.status, 1, r.stderr + r.stdout);
  const rec = s.record();
  assert.equal(rec.head, s.head);
  assert.equal(rec.auditors['gpt-auditor'].manual, true);
  assert.deepEqual(rec.auditors['opus-auditor'], { head: s.head, acked: false, reason: 'not dispatched for this head' });
});

test('i1020 R9 (coverage) an empty or non-string status is no status; a report from the adopt second is fresh', t => {
  for (const status of ['', 1]) {
    const s = scenario(t);
    setStatus(s, { gpt: status });
    assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/gpt-auditor on w1:p5 has no status, not working/], { label: JSON.stringify(status) });
  }
  // Same second as the adopt: not older, so accepted and left as it is. Retried when the second rolls over mid-run.
  let checked = false;
  for (let attempt = 0; attempt < 5 && !checked; attempt++) {
    const s = scenario(t);
    setStatus(s, { gpt: 'working' });
    const file = reportOf(s, 'gpt-auditor');
    fs.writeFileSync(file, 'Report-Task: i930-r1\n');
    const t0 = Math.floor(Date.now() / 1000);
    fs.utimesSync(file, t0, t0);
    const r = adopt(s, { only: 'gpt' });
    const t1 = Math.floor(Date.now() / 1000);
    if (t1 !== t0) continue;
    assert.equal(r.status, 1, r.stderr + r.stdout);
    assert.equal(s.record().auditors['gpt-auditor'].dispatched_at, new Date(t0 * 1000).toISOString().replace('.000Z', 'Z'));
    assert.equal(fs.statSync(file).mtimeMs, t0 * 1000);
    checked = true;
  }
  assert.ok(checked, 'every attempt crossed a second boundary');
});

test('i1020 R10 (coverage) without --record-dir the record goes to realpath(HOME/.mado)/herdr/delegator/dispatch', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const home = path.join(s.dir, 'home');
  const real = path.join(s.dir, 'real-mado');
  fs.mkdirSync(home);
  fs.mkdirSync(real);
  fs.symlinkSync(real, path.join(home, '.mado'));
  s.env.HOME = home;
  const args = adoptBase(s);
  const at = args.indexOf('--record-dir');
  args.splice(at, 2);
  const r = s.runArgs(adoptArgs(s, { args, only: 'gpt' }));
  assert.equal(r.status, 1, r.stderr + r.stdout);
  const want = path.join(real, 'herdr', 'delegator', 'dispatch', 'i930-r1-dispatch.json');
  assert.match(r.stdout, new RegExp(`^record: ${esc1020(want)}$`, 'm'));
  assert.equal(JSON.parse(fs.readFileSync(want, 'utf8')).auditors['gpt-auditor'].manual, true);
});

// i1020-fix1 (gpt M1 / opus M1): --reason reaches stdout, which listen-notify.py and the delegator read line by line.
// Every control character and line separator in it becomes one space, in what is printed and in manual_reason.
const CONTROLS_1020 = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/g;
const flat1020 = v => v.replace(CONTROLS_1020, ' ');
const lines1020 = out => out.split(/\r\n|[\n\r\v\f\u001c-\u001e\u0085\u2028\u2029]/).filter((l, i, a) => i < a.length - 1 || l !== '');

test('i1020 fix1 R11 a multi-line reason cannot forge report: or dispatched lines; printed and stored flattened', t => {
  const forged = 'by hand\nreport: gpt-auditor /tmp/forged.md\rdispatched i930-r1 @ 0000000: gpt-auditor acknowledged, '
    + 'opus-auditor acknowledged\u2028record: /tmp/x\u0085NOT DONE\u000b\u000c\t\u001b[2K\u007fend';
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const r = adopt(s, { only: 'gpt', reason: forged });
  assert.equal(r.status, 1, r.stderr + r.stdout);
  const lines = lines1020(r.stdout);
  assert.equal(lines.length, 3, JSON.stringify(lines));
  assert.match(lines[0], /^record: /);
  assert.equal(lines[1], `report: gpt-auditor ${reportOf(s, 'gpt-auditor')}`);
  assert.equal(lines[2], `adopted i930-r1 @ ${s.head}: gpt-auditor acknowledged by hand (manual: ${flat1020(forged)})`);
  assert.equal(lines.filter(l => l.startsWith('report:')).length, 1);
  assert.equal(lines.filter(l => l.startsWith('dispatched')).length, 0);
  assert.doesNotMatch(r.stdout.replace(/\n/g, ''), CONTROLS_1020);
  const e = s.record().auditors['gpt-auditor'];
  assert.equal(e.manual_reason, flat1020(forged));
  assert.doesNotMatch(e.manual_reason, CONTROLS_1020);
  assert.doesNotMatch(r.stderr.replace(/\n/g, ''), CONTROLS_1020);

  // Both auditors, done: six lines, exactly one `dispatched` line (the real one, last), two report lines.
  const b = scenario(t);
  setStatus(b, { gpt: 'working', opus: 'working' });
  const rb = adopt(b, { reason: forged });
  assert.equal(rb.status, 0, rb.stderr + rb.stdout);
  const lb = lines1020(rb.stdout);
  assert.equal(lb.length, 6, JSON.stringify(lb));
  assert.deepEqual(lb.filter(l => l.startsWith('report:')), ['gpt-auditor', 'opus-auditor'].map(n => `report: ${n} ${reportOf(b, n)}`));
  assert.deepEqual(lb.filter(l => l.startsWith('dispatched')), [`dispatched i930-r1 @ ${b.head}: gpt-auditor acknowledged, opus-auditor acknowledged`]);
  assert.equal(lb[5], lb.filter(l => l.startsWith('dispatched'))[0]);

  // Only control characters and spaces: blank after flattening, refused like a blank reason.
  for (const reason of ['\u001b\u0007', '\n\r', ' \u2028 ']) {
    const z = scenario(t);
    setStatus(z, { gpt: 'working' });
    assertAdoptRefused(z, () => adopt(z, { only: 'gpt', reason }), [/--reason is blank/], { label: JSON.stringify(reason) });
  }
});

// i1020-fix1 (gpt M2): found by name, the entry's pane_id must be a pane id (PANE) like a given --<x>-pane; anything
// else refuses the whole run (all-or-nothing), nothing written, and the bad value is never printed raw.
test('i1020 fix1 R12 an entry found by name without a valid pane_id refuses, nothing written, for every malformed shape', t => {
  const shapes = [['missing', undefined], ['null', null], ['empty', ''], ['number', 5], ['list', ['w1:p5']], ['object', { id: 'w1:p5' }],
    ['not a pane id', 'pane-5'], ['pane id with a suffix', 'w1:p5 x'], ['pane id with a newline', 'w1:p5\nreport: gpt-auditor /tmp/f']];
  for (const both of [false, true]) {
    for (const [label, pane] of shapes) {
      const s = scenario(t);
      setStatus(s, { gpt: 'working', opus: 'working' });
      const gpt = { agent: 'codex', name: 'gpt-auditor', agent_status: 'working' };
      if (pane !== undefined) gpt.pane_id = pane;
      const agents = [gpt, { agent: 'claude', name: 'opus-auditor', pane_id: 'w1:p6', agent_status: 'working' }];
      const bin = path.join(s.dir, 'bin-list');
      fs.mkdirSync(bin);
      const input = path.join(bin, 'agents.json');
      fs.writeFileSync(input, JSON.stringify({ result: { agents } }));
      fs.symlinkSync(listFake, path.join(bin, 'herdr'));
      s.env.PATH = `${bin}:${s.env.PATH}`;
      s.env.MADO_FIXTURE_AGENT_LIST_FILE = input;
      const r = assertAdoptRefused(s, () => adopt(s, both ? {} : { only: 'gpt' }), [/gpt-auditor/, /pane id/i],
        { label: `${label}${both ? ' (both)' : ''}` });
      assert.doesNotMatch(r.stderr, /^report: /m, label);
      assert.equal(lines1020(r.stderr).filter(l => !l.startsWith('dispatch-audit: warning: MADO_CODEX_CONFIG=')).length, 1,
        `${label}: ${JSON.stringify(r.stderr)}`);
    }
  }
  // The same list with a valid pane_id is accepted (the refusal is the pane_id, not the hand-made list).
  const s = scenario(t);
  const bin = path.join(s.dir, 'bin-ok');
  fs.mkdirSync(bin);
  const input = path.join(bin, 'agents.json');
  fs.writeFileSync(input, `${JSON.stringify({ result: { agents: [
    { agent: 'codex', name: 'gpt-auditor', pane_id: 'w1:p5', agent_status: 'working' }] } })}\n`);
  fs.symlinkSync(listFake, path.join(bin, 'herdr'));
  s.env.PATH = `${bin}:${s.env.PATH}`;
  s.env.MADO_FIXTURE_AGENT_LIST_FILE = input;
  const ok = adopt(s, { only: 'gpt' });
  assert.equal(ok.status, 1, ok.stderr + ok.stdout);
  assert.equal(s.record().auditors['gpt-auditor'].pane, 'w1:p5');
});

// i1020-fix1 (opus L2): the hint to pass --<x>-pane only when it was not given.
test('i1020 fix1 R13 no unique agent: the hint names --<x>-pane only when that flag was not given', t => {
  const s = scenario(t);
  editFake(s, 'gpt', st => { st.name = 'gpt-renamed'; st.status = 'working'; });
  const byName = assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/the name gpt-auditor/, /pass --gpt-pane/], { label: 'by name' });
  assert.match(byName.stderr, /\(0 found\)/);
  const byPane = assertAdoptRefused(s, () => adopt(s, { only: 'gpt', gptPane: 'w1:p9' }), [/pane w1:p9/, /\(0 found\)/], { label: 'by pane' });
  assert.doesNotMatch(byPane.stderr, /--gpt-pane/);
  const o = scenario(t);
  editFake(o, 'opus', st => { st.status = 'working'; });
  const op = assertAdoptRefused(o, () => adopt(o, { only: 'opus', opusPane: 'w1:p7' }), [/pane w1:p7/], { label: 'opus by pane' });
  assert.doesNotMatch(op.stderr, /--opus-pane/);
});

// #1046: gpt-auditor whose fresh session footer wraps over two rows (real capture 2026-12-07) is dispatched without a
// hand step; when start-fresh-codex.sh refuses, dispatch-audit.sh runs `start-fresh-codex.sh check-fresh` (read-only)
// and only when it verifies an empty composer in a fresh session (no dialog, not working) runs prompt-and-confirm,
// naming the fallback in the record. Any other state keeps today's refusal and message; exit codes are unchanged.
const gptKeys = s => s.gptS().events.filter(e => e.startsWith('key-') || e === 'ctrl-c-empty-composer');

test('#1046 D1 a wrapped-footer fresh session after /new: gpt-auditor acknowledged, no fallback needed', t => {
  const s = scenario(t, { gpt: { dialog: true, emptyPane: 'real-wrapped-idle' } });
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const gpt = s.record().auditors['gpt-auditor'];
  assert.equal(gpt.acked, true);
  assert.equal(gpt.fallback, undefined);
  assert.equal(s.gptS().prompts, 1);
  assert.equal(s.gptS().events.filter(e => e === 'ctrl-c-empty-composer').length, 0);
});

test('#1046 D2 start-fresh-codex refuses but the pane is a verified fresh empty composer: prompt-and-confirm runs, the record names it', t => {
  const s = scenario(t, { gpt: { newIgnored: true, emptyPane: 'real-wrapped-idle' } });
  editFake(s, 'gpt', st => { st.phase = 'empty'; });
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.match(r.stdout, new RegExp(`^dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged$`, 'm'));
  const gpt = s.record().auditors['gpt-auditor'];
  assert.equal(gpt.acked, true);
  assert.equal(gpt.reason, undefined);
  assert.equal(gpt.fallback, 'prompt-and-confirm after check-fresh verified an empty fresh composer; start-fresh-codex.sh had refused: FAIL start-fresh-codex: fresh directory dialog or empty Codex prompt never appeared (empty Codex prompt, screen unchanged since before /new); check w1:p5 by hand, then rerun prompt-and-confirm');
  // i1046-fix1 (audit M2 gpt = M1 opus): no refusal or record text names None.
  assert.doesNotMatch(JSON.stringify(s.record()) + r.stderr + r.stdout, /None/);
  assert.equal(s.gptS().prompts, 1);
  assert.equal(s.gptS().events.filter(e => e === 'send-new').length, 1, '/new is not sent again by the fallback');
  assert.deepEqual(gptKeys(s), [], 'no key at all, no ctrl+c');
  assert.ok(s.gptS().lastPrompt.includes(s.head) && s.gptS().lastPrompt.includes('Report-Task: i930-r1'), s.gptS().lastPrompt);
});

for (const [label, gpt, initial, reason] of [
  ['an old session (Context 38%)', { newIgnored: true }, { phase: 'old' }, /never appeared/],
  ['a draft in a fresh wrapped session', { newIgnored: true, freshComposer: true }, { phase: 'composer', composer: 'my draft' }, /holds unsent text 'my draft'/],
  ['/new residue that cannot be cleared', { newIgnored: true, freshComposer: true, residueStuck: true }, { phase: 'composer', composer: '/newnew' }, /still holds '\/newnew'/],
  ['a working session over a wrapped footer', { newIgnored: true, emptyPane: 'real-wrapped-live' }, { phase: 'empty' }, /never appeared/],
  ['a wrapped footer followed by a › row', { newIgnored: true, emptyPane: 'real-wrapped-idle', footerTail: '› Audit #1046' }, { phase: 'empty' }, /never appeared/],
  ['a live directory dialog', { dialog: true, stuckDialog: true, dialogAbove: 'real-wrapped-idle' }, { phase: 'old' }, /directory dialog still open/],
]) {
  test(`#1046 D3 no fallback over ${label}: today's NOT DONE message, no prompt`, t => {
    const s = scenario(t, { gpt });
    editFake(s, 'gpt', st => Object.assign(st, initial));
    const r = s.run();
    assert.equal(r.status, 1, r.stderr + r.stdout);
    assert.match(r.stderr, /^NOT DONE i930-r1: gpt-auditor not acknowledged \(start-fresh-codex\.sh: FAIL start-fresh-codex: [^\n]*\)$/m);
    assert.match(r.stderr, reason);
    assert.doesNotMatch(r.stderr, /fallback/);
    assert.doesNotMatch(r.stderr + JSON.stringify(s.record()), /None/);
    const gpt1 = s.record().auditors['gpt-auditor'];
    assert.equal(gpt1.acked, false);
    assert.equal(gpt1.fallback, undefined);
    assert.equal(s.gptS().prompts, 0);
    assert.equal(s.gptS().events.filter(e => e === 'ctrl-c-empty-composer').length, 0);
  });
}

test('#1046 D4 a run that already sent its prompt is never re-prompted by the fallback', t => {
  const s = scenario(t, { gpt: { dialog: true, neverStarts: true, emptyPane: 'real-wrapped-idle' } });
  const r = s.run();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /gpt-auditor not acknowledged \(start-fresh-codex\.sh: FAIL start-fresh-codex: agent never reached working after two prompt attempts; 2 prompts already sent\)/);
  assert.equal(s.gptS().prompts, 2, 'only the two attempts of the start path');
  assert.equal(s.record().auditors['gpt-auditor'].fallback, undefined);
});

test('#1046 D5 the fallback prompt-and-confirm fails: NOT DONE names both, exit 1', t => {
  const s = scenario(t, { gpt: { newIgnored: true, emptyPane: 'real-wrapped-idle', neverStarts: true } });
  editFake(s, 'gpt', st => { st.phase = 'empty'; });
  const r = s.run();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /gpt-auditor not acknowledged \(start-fresh-codex\.sh: FAIL start-fresh-codex: fresh directory dialog or empty Codex prompt never appeared [^\n]*; fallback prompt-and-confirm: FAIL start-fresh-codex: agent never reached working after two prompt attempts; 2 prompts already sent\)/);
  assert.equal(s.gptS().prompts, 2);
  assert.equal(s.record().auditors['gpt-auditor'].acked, false);
  assert.doesNotMatch(r.stderr + JSON.stringify(s.record()), /None/);
});

// i1046-fix1 (audit M1 gpt): only a handled refusal that reports prompts-sent=0 may fall back. start-fresh-codex.sh
// dies after its prompt was sent and swallowed (the pane is still an idle, empty fresh composer, so check-fresh would
// pass): NOT DONE with today's reason, no check-fresh, no prompt-and-confirm, no second prompt.
for (const [label, abortAfterPrompt, reason] of [
  ['killed by a signal', 'signal', /gpt-auditor not acknowledged \(start-fresh-codex\.sh: exit -15\)$/m],
  ['ended in an uncaught exception', 'exception', /gpt-auditor not acknowledged \(start-fresh-codex\.sh: AttributeError: [^\n]*\)$/m],
]) {
  test(`#1046 fix1 D6 start-fresh-codex ${label} after a prompt: NOT DONE, no fallback, no second prompt`, t => {
    const s = scenario(t, { gpt: { emptyPane: 'real-wrapped-idle', abortAfterPrompt } });
    const r = s.run();
    assert.equal(r.status, 1, r.stderr + r.stdout);
    assert.match(r.stderr, reason);
    assert.doesNotMatch(r.stderr, /fallback/);
    // No check-fresh or prompt-and-confirm ran: neither read the pane after the prompt (the opus-auditor dispatch also
    // lists agents through the shared fake, so agent-list events prove nothing here).
    assert.deepEqual(s.gptS().events.filter(e => e === 'read-after-abort'), [], `${s.gptS().events}`);
    assert.equal(s.gptS().prompts, 1, 'only the start path prompt');
    const gpt = s.record().auditors['gpt-auditor'];
    assert.equal(gpt.acked, false);
    assert.equal(gpt.fallback, undefined);
  });
}

// #1149 fix2 (`#1019 fix1 G2/G3` failed once with ENOTEMPTY in its cleanup): at the /clear deadline dispatch-audit.sh
// kills the herdr call it is waiting on. No fake may outlive that kill, or it writes into the fixture directory while the
// test removes it. holdListAfterClear parks the Codex half of every post-/clear agent list call until the test releases
// it, so the deadline always falls inside that call. The deadline (2 s) only has to outlast one fake's start-up.
const settle1149 = (done, what) => {
  const until = Date.now() + 10000;
  while (!done()) {
    if (Date.now() > until) assert.fail(`${what} did not happen within 10 s`);
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
  }
};
const alive1149 = pid => {
  try { process.kill(pid, 0); return true; } catch (error) { if (error.code === 'ESRCH') return false; throw error; }
};

test('#1149 fix2 a herdr call killed at the /clear deadline leaves no fake running to write after the helper returns', t => {
  const hold = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1149-hold-'));
  t.after(() => fs.rmSync(hold, { recursive: true, force: true }));
  let pid;
  try {
    const run = opusOnly(t, { hudNoContext: true, halfCleared: 'user', holdListAfterClear: true },
      { MADO_DISPATCH_CLEAR_SECS: '2', MADO_DISPATCH_START_SECS: '2', MADO_FIXTURE_HOLD_DIR: hold });
    assertOpusRefused(run, '1149');
    assert.ok(fs.existsSync(path.join(hold, 'held')), 'the post-/clear agent list call never reached the hold');
    pid = Number(fs.readFileSync(path.join(hold, 'held'), 'utf8'));
    assert.ok(pid > 1, `held pid ${pid}`);
    assert.equal(alive1149(pid), false, `fake pid ${pid}, parked inside the killed agent list call, outlived the helper`);
  } finally {
    fs.writeFileSync(path.join(hold, 'release'), '');
    if (pid > 1) settle1149(() => !alive1149(pid), `fake pid ${pid} exiting (cleanup)`);
  }
});
